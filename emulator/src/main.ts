/**
 * NextMT Explorer UI: NEX picker, canvas, 50 Hz pacing with a throttle LED,
 * reset + DRIVE (button and F2 hotkey), browser keyboard mapping and the
 * on-screen virtual Spectrum keyboard (phase E1).
 *
 * Browser mapping (R3, the single documented table):
 *   bare letter/digit  -> K/L-mode matrix key
 *   Shift + letter     -> Caps Shift + key   (upper case)
 *   Ctrl  + key        -> Caps Shift + key   (K/C-mode keywords)
 *   Alt   + key        -> Symbol Shift + key (E-mode tokens and symbols)
 *   Enter -> ENTER, Space -> SPACE, Backspace -> CS+0 (DELETE),
 *   arrows -> CS+5..8 (the classic cursor keys), and the ASCII punctuation
 *   layer maps to the 48K E-mode combos (see PUNCT below).
 * Browser/OS shortcut conflicts (Alt menus, Ctrl+T) are what the on-screen
 * keyboard is the fallback for.
 */

import { Machine } from "./vm/machine.ts";
import { renderScreen, SCREEN_W, SCREEN_H, scrDump } from "./vm/screen.ts";
import { Keyboard } from "./vm/keyboard.ts";
import { SdCard } from "./vm/sd.ts";
import { Sync5Endpoint } from "./vm/sync5.ts";
import { FatVolume } from "./vm/fat.ts";
import {
  startKeymapSession,
  KEYMAP_KEYS,
  type KeymapResult,
  type KeymapSession,
  type MeasuredMode,
} from "./vm/keymap.ts";
import { saveCard, loadCard, clearCard, saveRom, loadRom } from "./persist.ts";

const canvas = document.getElementById("screen") as HTMLCanvasElement;
const ctx = canvas.getContext("2d")!;
const imgData = ctx.createImageData(SCREEN_W, SCREEN_H);
const px = new Uint32Array(imgData.data.buffer);
const statusEl = document.getElementById("status")!;
const ledEl = document.getElementById("led") as HTMLElement;
const resetBtn = document.getElementById("reset") as HTMLButtonElement;
const driveBtn = document.getElementById("drive") as HTMLButtonElement;
const breakBtn = document.getElementById("break") as HTMLButtonElement;
const fileEl = document.getElementById("nexfile") as HTMLInputElement;
const turboEl = document.getElementById("turbo") as HTMLInputElement;
const verEl = document.getElementById("ver")!;
const vkbEl = document.getElementById("vkb")!;
const sync5Btn = document.getElementById("sync5") as HTMLButtonElement;
const sync5Stat = document.getElementById("sync5stat")!;
const shotBtn = document.getElementById("shot") as HTMLButtonElement;

// zoom (native 320x256 scaled 2x/3x/4x; 3x is the default)
for (const [id, cls] of [["z2", ""], ["z3", "z3"], ["z4", "z4"]] as const) {
  document.getElementById(id)!.addEventListener("click", () => {
    canvas.className = cls;
    document.querySelectorAll<HTMLButtonElement>("#z2,#z3,#z4").forEach((b) => {
      b.disabled = b.id === id;
    });
  });
}
(document.getElementById("z3") as HTMLButtonElement).click(); // default: 3x

let machine: Machine | null = null;
// the loaded ROM bytes, kept for the keymap measurement (roadmap 21)
let romBytes: Uint8Array | null = null;
// keymap-measurement state: declared early because startMachine (below)
// resets it -- the mode buttons themselves are built further down
let curMode = "ABC";
let keymap: KeymapResult | null = null;
const modeBtns = new Map<string, HTMLButtonElement>();

/** boot `data` as the machine: shared by the file picker and the
 *  session-restore path.  Returns false when the .nex is rejected. */
function startMachine(data: Uint8Array, name: string): boolean {
  try {
    machine = new Machine(false);
    machine.loadNex(data);
  } catch (err) {
    machine = null;
    statusEl.textContent = `load failed: ${err}`;
    ledEl.className = "led warn";
    return false;
  }
  romBytes = data;
  resetModeButtons(); // fresh ROM: labels revert to ABC, map remeasured lazily
  resetBtn.disabled = false;
  driveBtn.disabled = false;
  breakBtn.disabled = false;
  shotBtn.disabled = false;
  verEl.textContent = "-- " + name;
  void restoreCards(); // E4: the persisted cards come back with the machine
  acc = 0;
  lastTime = performance.now();
  statusEl.textContent = "running";
  return true;
}

fileEl.addEventListener("change", async () => {
  const f = fileEl.files?.[0];
  if (!f) return;
  const data = new Uint8Array(await f.arrayBuffer());
  // remember the ROM: the next page load auto-boots it (session restore)
  if (startMachine(data, f.name)) void saveRom(f.name, data);
});

// ---- session restore: on page load, the last-used ROM and both card ----
// ---- images come back from IndexedDB without touching the pickers -----
(async () => {
  const rom = await loadRom();
  if (!rom) return;
  if (startMachine(rom.bytes, rom.name)) {
    statusEl.textContent = `running (restored ${rom.name})`;
  }
})();

resetBtn.addEventListener("click", () => {
  machine?.hardReset();
  acc = 0;
});

// ---- SD card images (E4, R4): raw images through the SPI model, ------
// ---- persisted across sessions (IndexedDB), revert + save to disk ----
// The page owns the images (one writer): ROM SAVEs mark the SdCard
// dirty, sync5 mutations mark it via onDriveWrite below, and the
// persist loop stores the live bytes; the as-picked bytes stay put as
// the "revert" base.
const cardName: (string | null)[] = [null, null];

function updateCardUi(): void {
  for (const slot of [0, 1] as const) {
    const card = machine?.cards[slot];
    for (const act of ["eject", "revert", "save"] as const) {
      (document.getElementById(`card${slot}${act}`) as HTMLButtonElement).disabled = !card;
    }
    document.getElementById(`card${slot}stat`)!.textContent = card
      ? `${cardName[slot]} (${card.image.length >> 10} KiB)`
      : "";
  }
}

function setCard(
  slot: number,
  name: string | null,
  data: Uint8Array | null,
  keepBase: boolean,
): void {
  if (!machine) return;
  if (data && name) {
    machine.cards[slot] = new SdCard(data);
    cardName[slot] = name;
    if (keepBase) void saveCard(slot, "base", name, data);
    void saveCard(slot, "live", name, data);
  } else {
    machine.cards[slot] = undefined;
    cardName[slot] = null;
    void clearCard(slot);
  }
  updateCardUi();
}

/** E4: bring the persisted cards back after a (re)load of the machine */
async function restoreCards(): Promise<void> {
  for (const slot of [0, 1] as const) {
    const rec = await loadCard(slot, "live");
    if (rec && machine) {
      machine.cards[slot] = new SdCard(rec.bytes);
      cardName[slot] = rec.name;
    }
  }
  updateCardUi();
}

for (const [id, slot] of [["card0", 0], ["card1", 1]] as const) {
  const el = document.getElementById(id) as HTMLInputElement;
  el.addEventListener("change", async () => {
    const f = el.files?.[0];
    if (!f || !machine) return;
    setCard(slot, f.name, new Uint8Array(await f.arrayBuffer()), true);
  });
  document.getElementById(`card${slot}eject`)!.addEventListener("click", () => {
    setCard(slot, null, null, false);
  });
  document.getElementById(`card${slot}revert`)!.addEventListener("click", async () => {
    const base = await loadCard(slot, "base");
    if (base) setCard(slot, base.name, base.bytes, false);
  });
  document.getElementById(`card${slot}save`)!.addEventListener("click", () => {
    const card = machine?.cards[slot];
    if (card) void saveImgFile(cardName[slot] ?? `card${slot}.img`, card.image);
  });
}
updateCardUi();

/** write the mutated image to a real file: File System Access where the
 *  browser has it, a plain download as the fallback */
async function saveImgFile(name: string, bytes: Uint8Array): Promise<void> {
  const buf = bytes.buffer as ArrayBuffer; // TS5.7 BufferSource pickiness
  const w = window as unknown as {
    showSaveFilePicker?: (o: unknown) => Promise<{
      createWritable: () => Promise<{ write(b: BufferSource): Promise<void>; close(): Promise<void> }>;
    }>;
  };
  if (w.showSaveFilePicker) {
    try {
      const h = await w.showSaveFilePicker({
        suggestedName: name,
        types: [{ description: "raw card image", accept: { "application/octet-stream": [".img"] } }],
      });
      const fw = await h.createWritable();
      await fw.write(buf);
      await fw.close();
      return;
    } catch { /* cancelled: fall through to the download */ }
  }
  const a = document.createElement("a");
  a.href = URL.createObjectURL(new Blob([buf]));
  a.download = name;
  a.click();
  URL.revokeObjectURL(a.href);
}

// the persist loop: store live bytes when a card was written (ROM SAVE
// sets SdCard.dirty on the CMD24 commit; sync5 sets it via onDriveWrite)
setInterval(() => {
  for (const slot of [0, 1] as const) {
    const card = machine?.cards[slot];
    if (card?.dirty) {
      card.dirty = false;
      void saveCard(slot, "live", cardName[slot] ?? `card${slot}.img`, card.image);
    }
  }
}, 1500);

// the close-flush: when the tab/window goes away, store BOTH cards'
// current bytes unconditionally -- the 1.5 s loop can be beaten by a
// quick close, and IndexedDB writes that start during pagehide are
// still committed by the browser.  pagehide covers close + navigate +
// reload; visibilitychange covers mobile/task-switcher suspension.
function flushCards(): void {
  for (const slot of [0, 1] as const) {
    const card = machine?.cards[slot];
    if (card) {
      card.dirty = false;
      void saveCard(slot, "live", cardName[slot] ?? `card${slot}.img`, card.image);
    }
  }
}
window.addEventListener("pagehide", flushCards);
document.addEventListener("visibilitychange", () => {
  if (document.visibilityState === "hidden") flushCards();
});

// Screenshot (R2): the visible screen incl. border as a PNG, plus the
// raw screen memory as a .SCR (6912 bytes: 6144 bitmap + 768 attrs,
// the same format the hardware screenshots and all the tools use) --
// both under one nextmt-YYYYMMDD-HHMMSS stem
function downloadBlob(name: string, blob: Blob): void {
  const a = document.createElement("a");
  a.href = URL.createObjectURL(blob);
  a.download = name;
  a.click();
  setTimeout(() => URL.revokeObjectURL(a.href), 5000);
}

shotBtn.addEventListener("click", () => {
  const d = new Date();
  const hh = (n: number) => String(n).padStart(2, "0");
  const stem =
    `nextmt-${d.getFullYear()}${hh(d.getMonth() + 1)}${hh(d.getDate())}` +
    `-${hh(d.getHours())}${hh(d.getMinutes())}${hh(d.getSeconds())}`;
  // the .SCR: the raw dump of the fixed ULA display page (scrDump)
  const scr = machine ? scrDump(machine) : null;
  if (scr) {
    downloadBlob(`${stem}.scr`, new Blob([scr.buffer as ArrayBuffer]));
  }
  canvas.toBlob((blob) => {
    if (blob) downloadBlob(`${stem}.png`, blob);
  }, "image/png");
});

// ---- sync5 (E3): the endpoint plays `.sync5 -listen` through the local --
// ---- bridge (auto-started by `npm run dev`, see vite.config.ts) ----------
// Drive letters follow the sync5 drive mapping: c = card 0, d = card 1.
// The volumes are re-opened per command, so (re)loading a card image while
// connected just works.  The page picks the sync5d TARGET (the host field,
// default the Next at 192.168.1.180, remembered in localStorage) and passes
// it in the WS query string; the bridge dials it per connection.
const sync5Host = document.getElementById("sync5host") as HTMLInputElement;
const SYNC5_HOST_KEY = "nextmt.sync5host";
{
  const saved = localStorage.getItem(SYNC5_HOST_KEY);
  if (saved) sync5Host.value = saved;
}
sync5Host.addEventListener("change", () => {
  localStorage.setItem(SYNC5_HOST_KEY, sync5Host.value.trim());
});

let sync5Ws: WebSocket | null = null;
let sync5Err = false; // the last session ended in a reported error

function sync5Connect(): void {
  if (sync5Ws) {
    sync5Ws.close();
    return;
  }
  sync5Err = false;
  const host = sync5Host.value.trim() || "127.0.0.1";
  localStorage.setItem(SYNC5_HOST_KEY, host);
  const ws = new WebSocket(
    `ws://${location.hostname}:8790/?host=${encodeURIComponent(host)}&port=2048`,
  );
  ws.binaryType = "arraybuffer";
  const endpoint = new Sync5Endpoint(
    { send: (b) => ws.send(b), close: () => ws.close() },
    (letter) => {
      const card = machine?.cards[letter === "c" ? 0 : 1];
      return card ? FatVolume.open(card.image) : null;
    },
    {
      onStatus: (t) => { sync5Stat.textContent = `bridge: ${t}`; },
      onDriveWrite: (letter) => {
        const card = machine?.cards[letter === "c" ? 0 : 1];
        if (card) card.dirty = true; // the persist loop stores it
      },
    },
  );
  ws.onmessage = (ev) => endpoint.feed(new Uint8Array(ev.data));
  ws.onopen = () => {
    sync5Stat.textContent = `bridge: up (dialing ${host}:2048...)`;
    sync5Btn.textContent = "sync5: disconnect";
    endpoint.start().catch((e) => {
      sync5Err = true;
      sync5Stat.textContent =
        e.message === "sync5: frame timeout"
          ? `bridge: no answer from ${host}:2048 (is sync5d running on the Next?)`
          : `bridge: ${e.message}`;
      ws.close(); // the session is dead: drop the link, reset the button
    });
  };
  ws.onclose = (ev) => {
    sync5Ws = null;
    sync5Btn.textContent = "sync5: connect";
    // a bridge-supplied close reason ("no route to <host>:2048",
    // "sync5d ... closed the link") explains the failure; otherwise
    // the error path above already reported what went wrong
    if (ev.reason) sync5Stat.textContent = `bridge: ${ev.reason}`;
    else if (!sync5Err) sync5Stat.textContent = "bridge: off";
  };
  ws.onerror = () => {
    sync5Err = true;
    sync5Stat.textContent =
      "bridge: unreachable (restart npm run dev -- it starts the bridge)";
  };
  sync5Ws = ws;
}
sync5Btn.addEventListener("click", sync5Connect);

// DRIVE button: holds NEXTREG $10 bit 1 while pressed (the kernel polls the
// level with a 2-tick confirm, so press AND release are both real events).
// F2 is the hotkey twin.
const driveDown = () => { if (machine) machine.buttons |= 2; };
const driveUp = () => { if (machine) machine.buttons &= ~2; };
driveBtn.addEventListener("pointerdown", driveDown);
driveBtn.addEventListener("pointerup", driveUp);
driveBtn.addEventListener("pointerleave", driveUp);

// BREAK button: the 48K Break = CAPS SHIFT + SPACE, held -- the statement
// loop tests the pair while it runs (the raise site is the task's own
// STMT-RET band, never the tick), so hold the button (or the physical
// Shift+Space combo) as long as you would hold the real keys.
const breakDown = () => {
  if (!machine) return;
  machine.keys.press("CS");
  machine.keys.press("SPACE");
};
const breakUp = () => {
  if (!machine) return;
  machine.keys.release("CS");
  machine.keys.release("SPACE");
};
breakBtn.addEventListener("pointerdown", breakDown);
breakBtn.addEventListener("pointerup", breakUp);
breakBtn.addEventListener("pointerleave", breakUp);

// ---- browser keyboard -> matrix (the documented mapping table) -----------

/** ASCII punctuation -> the 48K E-mode (Symbol Shift) combo that makes it */
const PUNCT: Record<string, string[]> = {
  '"': ["SS", "P"], "'": ["SS", "7"], ",": ["SS", "N"], ".": ["SS", "M"],
  ";": ["SS", "O"], ":": ["SS", "Z"], "/": ["SS", "V"], "-": ["SS", "J"],
  "=": ["SS", "L"], "+": ["SS", "K"], "<": ["SS", "R"], ">": ["SS", "T"],
  "(": ["SS", "8"], ")": ["SS", "9"], "!": ["SS", "1"], "@": ["SS", "2"],
  "#": ["SS", "3"], "$": ["SS", "4"], "%": ["SS", "5"], "&": ["SS", "6"],
  "_": ["SS", "0"],
};

/** map a keydown event to matrix keys, or null when unhandled */
export function mapKey(e: KeyboardEvent): string[] | null {
  if (e.key === "F2") return null; // DRIVE hotkey, handled separately
  if (e.key === "Escape") return null; // E-mode entry, handled separately
  if (e.key.length === 1) {
    const ch = e.key;
    // Shift+Space = the 48K BREAK combo (CS+SPACE); bare Space = SPACE
    if (ch === " ") return e.shiftKey ? ["CS", "SPACE"] : ["SPACE"];
    if (ch >= "a" && ch <= "z") {
      const up = ch.toUpperCase();
      return e.altKey ? ["SS", up] : (e.shiftKey || e.ctrlKey) ? ["CS", up] : [up];
    }
    if (ch >= "A" && ch <= "Z") {
      return e.altKey ? ["SS", ch] : ["CS", ch]; // shift or ctrl: Caps Shift
    }
    if (ch >= "0" && ch <= "9") {
      return e.altKey ? ["SS", ch] : e.ctrlKey ? ["CS", ch] : [ch];
    }
    return PUNCT[ch] ?? null;
  }
  switch (e.key) {
    case "Enter": return ["ENTER"];
    case " ": return ["SPACE"];
    case "Backspace": return ["CS", "0"]; // DELETE
    case "ArrowUp": return ["CS", "5"];
    case "ArrowDown": return ["CS", "6"];
    case "ArrowLeft": return ["CS", "7"];
    case "ArrowRight": return ["CS", "8"];
  }
  return null;
}

const heldKeys = new Map<string, string[]>(); // e.code -> matrix keys

// Escape = E-mode entry: strike CS+SS together (the 48K EXTEND mode).
// Hold both for at least ~3 frames even on the fastest tap, so the
// ROM's once-a-frame K-SCAN never misses the pair; releasing latches
// the one-shot E cursor, after which Alt+digits type the E-layer
// tokens (Alt+4 = TASK_N etc., same table as the TUI's Esc+digit)
const EMODE_HOLD_MS = 60;
let emodeDownAt = 0;
let emodeTimer: ReturnType<typeof setTimeout> | null = null;

function emodeRelease(): void {
  if (!machine) return;
  machine.keys.release("CS");
  machine.keys.release("SS");
}

window.addEventListener("keydown", (e) => {
  if (e.key === "F2") {
    e.preventDefault();
    driveDown();
    return;
  }
  if (e.key === "Escape" && !e.repeat) {
    e.preventDefault();
    if (emodeTimer !== null) return; // already down
    emodeDownAt = Date.now();
    machine?.keys.press("CS");
    machine?.keys.press("SS");
    return;
  }
  const specs = mapKey(e);
  if (specs === null) return; // let the browser have its shortcuts
  e.preventDefault();
  if (heldKeys.has(e.code)) return;
  heldKeys.set(e.code, specs);
  machine?.keys.pressCombo(specs);
});

window.addEventListener("keyup", (e) => {
  if (e.key === "F2") { driveUp(); return; }
  if (e.key === "Escape") {
    const left = EMODE_HOLD_MS - (Date.now() - emodeDownAt);
    if (left > 0) {
      emodeTimer = setTimeout(() => { emodeTimer = null; emodeRelease(); }, left);
    } else {
      emodeRelease();
    }
    return;
  }
  const specs = heldKeys.get(e.code);
  if (specs) {
    heldKeys.delete(e.code);
    machine?.keys.releaseCombo(specs);
  }
});

window.addEventListener("blur", () => {
  // never leave keys stuck when the window loses focus mid-press
  for (const specs of heldKeys.values()) machine?.keys.releaseCombo(specs);
  heldKeys.clear();
  driveUp();
  if (emodeTimer !== null) { clearTimeout(emodeTimer); emodeTimer = null; }
  emodeRelease();
});

// ---- virtual on-screen keyboard -------------------------------------------

const VKB_ROWS = [
  ["1", "2", "3", "4", "5", "6", "7", "8", "9", "0"],
  ["Q", "W", "E", "R", "T", "Y", "U", "I", "O", "P"],
  ["A", "S", "D", "F", "G", "H", "J", "K", "L", "ENTER"],
  ["CS", "Z", "X", "C", "V", "B", "N", "M", "SS", "SPACE"],
];
const VKB_LABEL: Record<string, string> = {
  CS: "CAPS\nSHIFT", SS: "SYMBOL\nSHIFT", ENTER: "ENTER", SPACE: "SPACE",
};

const vkbButtons = new Map<string, HTMLButtonElement>();
for (const row of VKB_ROWS) {
  const rowEl = document.createElement("div");
  rowEl.className = "vkb-row";
  for (const name of row) {
    const b = document.createElement("button");
    b.className = "vkb-key" + (name.length > 1 ? " wide" : "");
    b.textContent = VKB_LABEL[name] ?? name;
    b.dataset.key = name;
    b.addEventListener("pointerdown", (ev) => {
      ev.preventDefault();
      machine?.keys.press(name);
    });
    const up = () => machine?.keys.release(name);
    b.addEventListener("pointerup", up);
    b.addEventListener("pointerleave", up);
    vkbButtons.set(name, b);
    rowEl.appendChild(b);
  }
  vkbEl.appendChild(rowEl);
}

// the key-hint paragraph reads best at the keyboard's own width, not the
// browser window's: cap it to the widest vkb row (measured, so any future
// key-size change keeps it right)
(document.querySelector("p.hint") as HTMLElement).style.maxWidth =
  `${vkbEl.offsetWidth}px`;

function updateVkb(): void {
  if (!machine) return;
  for (const [name, b] of vkbButtons) {
    b.classList.toggle("down", machine.keys.down.has(name));
  }
}

// ---- keyboard mode mnemonics (roadmap 21) ---------------------------------
// Display only: clicking a mode button relabels the on-screen keys with
// what each key types in that editor mode; clicking a key still sends
// the raw matrix key.  The labels are MEASURED from the loaded ROM on a
// private throwaway machine (vm/keymap.ts), so every custom keyword
// layer (TASK_N, RECV, TASK_L, K_INFO, ...) labels itself automatically,
// whatever build is loaded.

// [button title, mode key] -- the mode key is what the measured map and
// curMode use ("ESS", not the display "E+SS")
const MODE_BTNS = [
  ["ABC", "ABC"],
  ["K", "K"],
  ["SS", "SS"],
  ["E", "E"],
  ["E+SS", "ESS"],
] as const;
const modesEl = document.getElementById("vkb-modes")!;

for (const [title, mode] of MODE_BTNS) {
  const b = document.createElement("button");
  b.className = "modebtn" + (mode === "ABC" ? " active" : "");
  b.textContent = title;
  b.disabled = true;
  b.addEventListener("click", () => setMode(mode));
  modeBtns.set(mode, b);
  modesEl.appendChild(b);
}

function applyModeLabels(): void {
  for (const [name, b] of vkbButtons) {
    const raw = curMode === "ABC" || !keymap ? null : keymap[curMode as "K"][name];
    // keywords measure with a trailing space the ROM inserts; the
    // button shows the trimmed text; nothing typed -> the default label
    const label = raw == null ? "" : raw.trim();
    b.textContent = label || VKB_LABEL[name] || name;
    b.classList.toggle("tok", label.length > 1);
  }
}

function setActiveButtons(mode: string): void {
  for (const [id, b] of modeBtns) b.classList.toggle("active", id === mode);
}

// the measurement runs in chunks -- one boot walk, then one chunk per
// mode (~1 s each) -- yielding to the browser between chunks so the
// progress counter and the pulsing button actually paint; the clicked
// mode is measured first, so its labels appear after the first chunk
const MEASURE_TITLES: Record<string, string> = {
  K: "K", L: "ABC", SS: "SS", E: "E", ESS: "E+SS",
};
let measuring = false;
let modeGen = 0; // bumped by every startMachine; aborts stale runs

function setMode(mode: string): void {
  if (mode !== "ABC" && !keymap && romBytes && !measuring) {
    measuring = true;
    const gen = modeGen;
    const bytes = romBytes;
    for (const b of modeBtns.values()) b.disabled = true;
    const btn = modeBtns.get(mode)!;
    btn.classList.add("busy");
    keymap = { L: {}, K: {}, SS: {}, E: {}, ESS: {} };
    curMode = mode;
    setActiveButtons(mode);

    // boot first, then the clicked mode, then the rest
    let session: KeymapSession | null = null;
    const steps: { title: string; run: () => void }[] = [
      {
        title: "boot",
        run: () => {
          session = startKeymapSession(bytes, KEYMAP_KEYS);
        },
      },
    ];
    const rest: MeasuredMode[] =
      (["K", "L", "SS", "E", "ESS"] as MeasuredMode[]).filter((x) => x !== mode);
    for (const mn of [mode as MeasuredMode, ...rest]) {
      steps.push({
        title: MEASURE_TITLES[mn] ?? mn,
        run: () => {
          keymap![mn as "K"] = session!.measure(mn);
          applyModeLabels(); // labels appear chunk by chunk
        },
      });
    }

    const step = (i: number): void => {
      if (gen !== modeGen) {
        // a new ROM was loaded mid-measurement: drop this stale run
        measuring = false;
        btn.classList.remove("busy");
        return;
      }
      if (i >= steps.length) {
        measuring = false;
        btn.classList.remove("busy");
        for (const b of modeBtns.values()) b.disabled = !machine;
        statusEl.textContent = "running";
        return;
      }
      statusEl.textContent =
        `measuring keyboard map (${i + 1}/${steps.length}: ${steps[i]!.title}) ...`;
      // let the status paint before this chunk's synchronous run
      setTimeout(() => {
        steps[i]!.run();
        step(i + 1);
      }, 30);
    };
    step(0);
    return;
  }
  if (measuring) return;
  curMode = mode;
  setActiveButtons(mode);
  applyModeLabels();
}

function resetModeButtons(): void {
  keymap = null;
  curMode = "ABC";
  measuring = false;
  modeGen++; // abort a measurement still running for the previous ROM
  for (const [id, b] of modeBtns) {
    b.disabled = !machine;
    b.classList.remove("busy");
    b.classList.toggle("active", id === "ABC");
  }
  applyModeLabels();
}

// ---- 50 Hz pacing -----------------------------------------------------------

let acc = 0;
let lastTime = 0;
let behind = 0;

function tick(now: number): void {
  requestAnimationFrame(tick);
  if (!machine) return;
  const dt = Math.min(now - lastTime, 250); // ignore huge gaps (tab sleep)
  lastTime = now;
  acc += turboEl.checked ? dt : 20;
  let ran = 0;
  const budgetCycles = machine.cyclesPerFrame();
  void budgetCycles;
  while (acc >= 20) {
    acc -= 20;
    machine.frame();
    ran++;
    if (ran >= 5) { acc = 0; break; } // cap catch-up
  }
  renderScreen(machine, px);
  ctx.putImageData(imgData, 0, 0);
  updateVkb();
  // throttle LED: red when we could not keep up with the 50 Hz budget
  if (ran >= 5) behind++;
  else behind = 0;
  if (machine.faults.length > 0) {
    ledEl.className = "led warn";
    statusEl.textContent = `frame ${machine.frameCount} | ${machine.faults.length} faults | last: ${machine.faults[machine.faults.length - 1]}`;
  } else if (behind > 10) {
    ledEl.className = "led warn";
    statusEl.textContent = `frame ${machine.frameCount} | THROTTLED (cannot keep up at ${machine.speedReg === 3 ? "28" : "3.5/7/14"} MHz pacing)`;
  } else {
    ledEl.className = "led ok";
    statusEl.textContent = `frame ${machine.frameCount}`;
  }
}
requestAnimationFrame(tick);
