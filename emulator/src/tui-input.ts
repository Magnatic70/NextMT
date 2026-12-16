/**
 * TUI input: the shared typing layer for the terminal front-end, the
 * script runner and the headless tests -- no side effects, no DOM, no
 * TTY.  The mapping mirrors the browser table in main.ts: a bare
 * printable char becomes its K/L-mode matrix key, ASCII punctuation
 * becomes the 48K Symbol-Shift combo that makes it.
 *
 * Terminal input is press-only (terminals send no keyup), so every
 * strike is a timed pulse: hold ~2 frames for the 50 Hz K-SCAN to
 * sample it, then release with a gap that clears the ROM's KSTATE
 * debounce (identical consecutive keys need the longer gap or the
 * repeat suppression swallows the second strike -- same discipline as
 * test/helpers.ts type()).
 */

import type { Machine } from "./vm/machine.ts";

/** ASCII punctuation -> the 48K E-mode (Symbol Shift) combo (main.ts twin) */
const PUNCT: Record<string, string[]> = {
  '"': ["SS", "P"], "'": ["SS", "7"], ",": ["SS", "N"], ".": ["SS", "M"],
  ";": ["SS", "O"], ":": ["SS", "Z"], "/": ["SS", "V"], "-": ["SS", "J"],
  "=": ["SS", "L"], "+": ["SS", "K"], "<": ["SS", "R"], ">": ["SS", "T"],
  "(": ["SS", "8"], ")": ["SS", "9"], "!": ["SS", "1"], "@": ["SS", "2"],
  "#": ["SS", "3"], "$": ["SS", "4"], "%": ["SS", "5"], "&": ["SS", "6"],
  "_": ["SS", "0"],
};

/** one printable character -> the matrix combo that types it, or null */
export function charSpecs(ch: string): string[] | null {
  if (ch === " ") return ["SPACE"];
  if (ch >= "a" && ch <= "z") return [ch.toUpperCase()];
  if (ch >= "A" && ch <= "Z") return ["CS", ch];
  if (ch >= "0" && ch <= "9") return [ch];
  return PUNCT[ch] ?? null;
}

/**
 * K-mode keyword keys, verified against the real ROM in the golden
 * tests: at a fresh prompt the FIRST key press produces the keyword,
 * not the letter ("L" would give LET), so textual command lines must
 * be translated to their keyword key when they start with one.
 */
const KEYWORD_KEY: Record<string, string> = {
  LOAD: "J", RUN: "R", SAVE: "S", LIST: "K", PRINT: "P",
};

/** hold a combo for `hold` frames, release, then let `gap` frames pass */
function pulse(m: Machine, specs: string[], hold: number, gap: number): void {
  for (const s of specs) m.keys.press(s);
  for (let i = 0; i < hold; i++) m.frame();
  for (const s of specs) m.keys.release(s);
  for (let i = 0; i < gap; i++) m.frame();
}

/**
 * Type a string of printable characters into the machine.  "\n" maps
 * to ENTER.  A line that starts with a known keyword (LOAD, RUN, ...)
 * is typed via its K-mode keyword key; everything else goes letter by
 * letter via the matrix.  Chars with no mapping are skipped (like the
 * TUI drops non-decodable output, undecodable input is ignored).
 */
export function typeText(m: Machine, text: string): void {
  // one leading keyword per line: consume it from the text first
  let rest = text;
  const kw = /^(LOAD|RUN|SAVE|LIST|PRINT)(?=[^A-Za-z]|$)/.exec(rest);
  let kwKey: string | null = null;
  if (kw) {
    kwKey = KEYWORD_KEY[kw[1]]!;
    rest = rest.slice(kw[1]!.length);
  }
  let prev = "";
  if (kwKey) {
    pulse(m, [kwKey], 2, 4);
    prev = kwKey;
  }
  for (const ch of rest) {
    if (ch === "\n" || ch === "\r") {
      pulse(m, ["ENTER"], 2, prev === "ENTER" ? 8 : 4);
      prev = "ENTER";
      continue;
    }
    const specs = charSpecs(ch);
    if (!specs) continue;
    // identical consecutive strikes need the longer debounce gap
    const gap = specs.length === 1 && specs[0] === prev ? 8 : 4;
    pulse(m, specs, 2, gap);
    prev = specs.length === 1 ? specs[0]! : "";
  }
}

/** type a command line and press ENTER */
export function typeLine(m: Machine, line: string): void {
  typeText(m, line + "\n");
}

/** one DRIVE-button press: hold NEXTREG $10 bit 1 long enough for the
 *  2-tick confirm, release, then let the switch settle */
export function drivePulse(m: Machine, settle = 60): void {
  m.buttons |= 2;
  for (let i = 0; i < 8; i++) m.frame();
  m.buttons &= ~2;
  for (let i = 0; i < settle; i++) m.frame();
}

/** boot to the BASIC prompt (banner + the kernel's ENTER walk) */
export function bootToPrompt(m: Machine): void {
  for (let i = 0; i < 320; i++) m.frame();
  pulse(m, ["ENTER"], 2, 4);
  for (let i = 0; i < 20; i++) m.frame();
}

export interface ScriptStep {
  kind: "text" | "drive" | "wait";
  arg: string;
  frames: number;
}

/** parse a script: plain lines are typed + ENTER, "!drive" pulses the
 *  DRIVE button, "!wait <frames>" just runs frames */
export function parseScript(src: string): ScriptStep[] {
  const steps: ScriptStep[] = [];
  for (const raw of src.split("\n")) {
    const line = raw.trim();
    if (line === "" || line.startsWith("#")) continue;
    if (line === "!drive") steps.push({ kind: "drive", arg: "", frames: 0 });
    else if (line.startsWith("!wait ")) {
      steps.push({ kind: "wait", arg: "", frames: Number(line.slice(6)) || 0 });
    } else steps.push({ kind: "text", arg: line, frames: 0 });
  }
  return steps;
}

/** run a parsed script against the machine */
export function runScript(m: Machine, steps: ScriptStep[]): void {
  for (const s of steps) {
    if (s.kind === "text") typeLine(m, s.arg);
    else if (s.kind === "drive") drivePulse(m);
    else for (let i = 0; i < s.frames; i++) m.frame();
  }
}
