/**
 * The NextMT TUI: run the machine in a plain terminal, text-only.
 *
 *   npm run tui -- out/nextmt_m4.nex                       # interactive
 *   npm run tui -- out/nextmt_m4.nex c0.img c1.img         # with cards
 *   npm run tui -- out/nextmt_m4.nex c0.img c1.img --script demo.txt
 *
 * The screen renders as the 24x32 character grid decoded by
 * decodeGrid(); cells that are not standard characters (UDGs, token
 * graphics, pixel art) are simply left blank -- text in, text out.
 * No colors, no border: FLASH/BRIGHT/INK are ignored by design.
 *
 * Keys (terminals send no keyup, so every strike is a short pulse;
 * A+B means held together, "A B" typed in sequence):
 *   bare key        K/L-mode matrix key (letters lowercase, digits)
 *   Shift+letter    CS+letter (same as Ctrl+letter)
 *   Ctrl+letter     CS+letter  (K/C-mode keywords)
 *   Esc Esc         E-mode entry (CS+SS together, the 48K EXTEND mode)
 *   Esc+key         SS+key
 *   punctuation     the 48K Symbol-Shift combo that makes it
 *   F2 or Esc+d     DRIVE pulse
 *   F3 or Esc+Space screenshot: write the raw screen as a
 *                   nextmt-YYYYMMDD-HHMMSS.scr (6912 bytes, the same
 *                   dump the hardware and the browser build make)
 *   Ctrl+C          quit
 *
 * The E-mode SS digit layer (after Esc Esc): 1=DEF FN 2=FN 3=LINE
 * 4=TASK_N 5=TASK_C 6=SEND 7=ERASE 8=POINT 9=CAT 0=REBOOT.
 * So TASK_N is typed as: Esc Esc, then Esc+4.
 */

import { readFileSync, existsSync, writeFileSync } from "node:fs";
import { Machine } from "./vm/machine.ts";
import { SdCard } from "./vm/sd.ts";
import { decodeGrid, scrDump } from "./vm/screen.ts";
import {
  typeText, bootToPrompt, drivePulse, parseScript, runScript,
} from "./tui-input.ts";

// ---- args ----------------------------------------------------------------

const argv = process.argv.slice(2);
const scriptArg = argv.indexOf("--script");
let scriptFile: string | null = null;
if (scriptArg >= 0) {
  scriptFile = argv[scriptArg + 1] ?? null;
  argv.splice(scriptArg, 2);
}
const [nexPath, card0Path, card1Path] = argv;

if (!nexPath || !existsSync(nexPath)) {
  console.error("usage: npm run tui -- <rom.nex> [card0.img] [card1.img] [--script file]");
  console.error("  card 0 = drive 0 (c:), card 1 = drive 1 (d:)");
  process.exit(1);
}

// ---- machine -------------------------------------------------------------

const machine = new Machine(false);
machine.loadNex(new Uint8Array(readFileSync(nexPath)));
if (card0Path && existsSync(card0Path)) {
  machine.cards[0] = new SdCard(new Uint8Array(readFileSync(card0Path)));
}
if (card1Path && existsSync(card1Path)) {
  machine.cards[1] = new SdCard(new Uint8Array(readFileSync(card1Path)));
}
// boot: with a script, fast-forward to the prompt (the script expects
// it); interactively, park at the welcome banner like on hardware --
// the user reads it and presses Enter (the kernel's ENTER walk lands
// on the K prompt, the same sequence bootToPrompt performs)
if (scriptFile) {
  bootToPrompt(machine);
} else {
  for (let i = 0; i < 320; i++) machine.frame();
}

// ---- the interactive front-end --------------------------------------------

const isTTY = process.stdout.isTTY === true;
const ESC = "\x1b";

/** paint the decoded grid with a per-line diff; blank = non-standard */
function repaint(prev: (string | null)[][] | null): (string | null)[][] {
  const grid = decodeGrid(machine);
  if (!isTTY) return grid;
  if (prev === null) process.stdout.write(`${ESC}[2J`);
  for (let row = 0; row < grid.length; row++) {
    if (prev !== null) {
      let same = prev[row]?.length === grid[row]!.length;
      if (same) {
        for (let col = 0; col < grid[row]!.length; col++) {
          if (prev[row]![col] !== grid[row]![col]) { same = false; break; }
        }
      }
      if (same) continue;
    }
    const text = grid[row]!.map((c) => c ?? " ").join("").trimEnd();
    process.stdout.write(`${ESC}[${row + 1};1H${ESC}[K${text}`);
  }
  // the status line below the 24 screen rows
  process.stdout.write(
    `${ESC}[25;1H${ESC}[K${ESC}[2m${nexPath}` +
    ` | f=${machine.frameCount} faults=${machine.faults.length}` +
    ` | DRIVE=F2/Esc+d | E-mode=Esc Esc | SS=Esc+x | CS=Ctrl+x` +
    ` | shot=F3/Esc+Space | quit=Ctrl+C` +
    (lastShot ? ` | wrote ${lastShot}` : "") + `${ESC}[0m`,
  );
  return grid;
}

/** write the raw screen as a .SCR in the cwd, browser-stem naming;
 * the filename sticks in the status line as the feedback */
let lastShot = "";
function screenshot(): void {
  const scr = scrDump(machine);
  if (!scr) { lastShot = "shot: no display page"; return; }
  const d = new Date();
  const hh = (n: number) => String(n).padStart(2, "0");
  const stem =
    `nextmt-${d.getFullYear()}${hh(d.getMonth() + 1)}${hh(d.getDate())}` +
    `-${hh(d.getHours())}${hh(d.getMinutes())}${hh(d.getSeconds())}`;
  lastShot = `${stem}.scr`;
  writeFileSync(lastShot, scr);
}

/** queued key pulses: [specs, holdFrames] then a debounce gap */
const queue: string[][] = [];
let held: string[] | null = null;
let holdLeft = 0;
let gapLeft = 0;

function step(): void {
  if (gapLeft > 0) { gapLeft--; return; }
  if (held !== null) {
    holdLeft--;
    if (holdLeft <= 0) {
      for (const s of held) machine.keys.release(s);
      held = null;
      gapLeft = 3;
    }
    return;
  }
  const next = queue.shift();
  if (next) {
    for (const s of next) machine.keys.press(s);
    held = next;
    holdLeft = 2;
  }
}

// ---- keyboard: raw stdin bytes -> matrix pulses ---------------------------

let ssPrefix = false; // a lone Esc arms SS for the next key

function strike(specs: string[]): void {
  queue.push(specs);
}

function onByte(b: number): void {
  if (b === 0x03) { quit(0); return; }            // Ctrl+C
  if (b === 0x0d || b === 0x0a) { strike(["ENTER"]); return; }
  // Backspace = DELETE (CS+0); 0x08 is what Ctrl+Backspace sends,
  // most terminals send 0x7f for the bare key -- map both
  if (b === 0x08 || b === 0x7f) { strike(["CS", "0"]); return; }
  if (b === 0x09) return;                          // Tab: no matrix twin
  if (b >= 0x01 && b <= 0x1a) {                    // Ctrl+letter = CS+key
    strike(["CS", String.fromCharCode(b + 64)]);
    return;
  }
  if (b === 0x1b) {                                // Esc
    if (ssPrefix) {                                // Esc Esc: E-mode entry
      ssPrefix = false;
      strike(["CS", "SS"]);                        // CS+SS struck together
    } else {
      ssPrefix = true;                            // lone Esc: SS prefix
    }
    return;
  }
  const ch = String.fromCharCode(b);
  if (ch === " " && !ssPrefix) { strike(["SPACE"]); return; }
  const up = ch.toUpperCase();
  if (ssPrefix) {
    ssPrefix = false;
    if (ch === "d" || ch === "D") { drivePulse(machine); return; }
    if (ch === "q" || ch === "Q") { quit(0); return; }
    if (ch === " ") { screenshot(); return; }   // Esc+Space: no SS+space twin
    if (up >= "A" && up <= "Z" || ch >= "0" && ch <= "9") {
      strike(["SS", up]);
      return;
    }
    // SS+punctuation falls through to the punctuation layer below
  }
  if (ch >= "a" && ch <= "z") { strike([up]); return; }
  if (ch >= "A" && ch <= "Z") { strike(["CS", ch]); return; }
  if (ch >= "0" && ch <= "9") { strike([ch]); return; }
  // punctuation layer: same table the browser front-end uses
  const punct: Record<string, string[]> = {
    '"': ["SS", "P"], "'": ["SS", "7"], ",": ["SS", "N"], ".": ["SS", "M"],
    ";": ["SS", "O"], ":": ["SS", "Z"], "/": ["SS", "V"], "-": ["SS", "J"],
    "=": ["SS", "L"], "+": ["SS", "K"], "<": ["SS", "R"], ">": ["SS", "T"],
    "(": ["SS", "8"], ")": ["SS", "9"], "!": ["SS", "1"], "@": ["SS", "2"],
    "#": ["SS", "3"], "$": ["SS", "4"], "%": ["SS", "5"], "&": ["SS", "6"],
    "_": ["SS", "0"],
  };
  const specs = punct[ch];
  if (specs) strike(specs);
}

/** ESC sequences arrive as one chunk: arrows and the common F2 forms */
function onChunk(buf: Buffer): void {
  if (buf[0] === 0x1b && (buf[1] === 0x5b || buf[1] === 0x4f)) { // ESC [ / ESC O
    const s = buf.toString("latin1");
    if (s === "\x1b[A") strike(["CS", "5"]);        // up
    else if (s === "\x1b[B") strike(["CS", "6"]);   // down
    else if (s === "\x1b[C") strike(["CS", "8"]);   // right
    else if (s === "\x1b[D") strike(["CS", "7"]);   // left
    else if (s === "\x1bOP" || s === "\x1b[12~" || s === "\x1b[1;2Q" ||
             s === "\x1bOQ") {
      drivePulse(machine);                          // F2 = DRIVE
    }
    else if (s === "\x1bOR" || s === "\x1b[13~" || s === "\x1b[1;2R" ||
             s === "\x1b[[C") {
      screenshot();                                  // F3 = .SCR screenshot
    }
    return;
  }
  for (const b of buf) onByte(b);
}

// ---- the 50 Hz loop --------------------------------------------------------

let painted: (string | null)[][] | null = null;
let lastPaint = 0;
let running = true;

function quit(code: number): void {
  running = false;
  if (isTTY) process.stdout.write(`${ESC}[?25h${ESC}[25;1H${ESC}[K\n`);
  if (process.stdin.isTTY) process.stdin.setRawMode(false);
  process.exit(code);
}

const start = Date.now();

// the frame tick: one 50 Hz frame per 20 ms of wall clock, with catch-up
let acc = 0;
let last = start;
setInterval(() => {
  if (!running) return;
  const now = Date.now();
  acc += now - last;
  last = now;
  if (acc > 200) acc = 200; // don't spiral after a stall
  while (acc >= 20) {
    acc -= 20;
    step();
    machine.frame();
  }
  if (now - lastPaint >= 100) {   // ~10 Hz repaint is plenty for text
    lastPaint = now;
    painted = repaint(painted);
  }
}, 5);

if (process.stdin.isTTY) {
  process.stdin.setRawMode(true);
  process.stdin.resume();
  process.stdin.on("data", (buf: Buffer) => onChunk(buf));
  process.stdin.on("end", () => quit(0));
  if (isTTY) process.stdout.write(`${ESC}[?25l`); // hide the cursor
} else if (!scriptFile) {
  // piped stdin without a script: nothing to type, run for inspection
  process.stdin.on("end", () => quit(0));
}

// ---- script mode -----------------------------------------------------------

if (scriptFile) {
  if (!existsSync(scriptFile)) {
    console.error(`script not found: ${scriptFile}`);
    quit(1);
  }
  const steps = parseScript(readFileSync(scriptFile, "utf8"));
  // run the script frames as fast as the machine takes them, then hand
  // over to the interactive loop (or exit when stdin is not a TTY)
  Promise.resolve().then(() => {
    for (const s of steps) {
      if (s.kind === "text") typeText(machine, s.arg + "\n");
      else if (s.kind === "drive") drivePulse(machine);
      else for (let i = 0; i < s.frames; i++) machine.frame();
    }
    painted = null; // force a full repaint with the post-script screen
    if (!process.stdin.isTTY) {
      // headless: print the final screen as plain text, then go
      for (const row of decodeGrid(machine)) {
        console.log(row.map((c) => c ?? " ").join("").trimEnd());
      }
      quit(0);
    }
  });
}

// keep the process alive under the interval
process.on("SIGINT", () => quit(0));
