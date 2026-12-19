/**
 * Keymap measurement (roadmap 21): what does each matrix key *type* in
 * each editor mode?  The answer lives in the ROM's keyboard decode
 * tables ($01EB-$02E4 area), which NextMT has patched in several places
 * (custom K-mode keywords, the E-DIGITS layer on $0367).  Rather than
 * reverse-engineering the table layout per build, this module MEASURES
 * the map: it boots a private, throwaway Machine on the same ROM bytes
 * and reads what lands on the edit line after every (mode, key) press.
 *
 * Modes (GUI mnemonics):
 *   L   -- plain typing at the cursor (the "ABC" button; C-mode is just
 *          the uppercase twin, derived, not measured)
 *   K   -- keyword mode, i.e. the first key of a fresh line
 *   SS  -- Symbol Shift held with the key
 *   E   -- extended mode (arm with CS+SS, then the key)
 *   ESS -- extended mode with Symbol Shift held (the custom keyword
 *          layer: REBOOT, TASK_N, TASK_C, SEND, ERASE, ... )
 *
 * Method per key: read the edit line (lower screen rows 22+23 -- short
 * lines always sit there with the cursor letter as the final glyph),
 * strike the key with the K-SCAN/KSTATE-proven pulse timing, read again
 * and take the difference minus the trailing cursor glyph (the cursor
 * is the last glyph on a short line, so one keypress adds exactly one
 * buffer character -- a whole token like PRINT or TASK_N counts as
 * one).  Cleanup is one RUBOUT (CS+0 deletes one buffer character);
 * when the line afterwards is not byte-identical to the batch baseline
 * (a control key fired something unexpected) the machine is hard-reset
 * and the boot walk redone.  The whole run is ~4000 frames.
 */

import { Machine } from "./machine.ts";
import { textLines } from "./screen.ts";

export type MeasuredMode = "L" | "K" | "SS" | "E" | "ESS";
export type KeymapResult = Record<MeasuredMode, Record<string, string>>;

/** keys that are worth measuring (the GUI grid without CS/SS/ENTER) */
export const KEYMAP_KEYS: string[] = [
  "1", "2", "3", "4", "5", "6", "7", "8", "9", "0",
  "Q", "W", "E", "R", "T", "Y", "U", "I", "O", "P",
  "A", "S", "D", "F", "G", "H", "J", "K", "L",
  "Z", "X", "C", "V", "B", "N", "M", "SPACE",
];

/** hold a combo `hold` frames, release, then a `gap`-frame debounce pause */
function pulse(m: Machine, specs: string[], hold: number, gap: number): void {
  for (const s of specs) m.keys.press(s);
  for (let i = 0; i < hold; i++) m.frame();
  for (const s of specs) m.keys.release(s);
  for (let i = 0; i < gap; i++) m.frame();
}

/**
 * The edit line as text: both lower-screen rows (the boot report and
 * any echo land in row 22, the edit line itself in row 23) with the
 * trailing blank padding cut.  The batch baseline -- report text plus
 * prefix plus the trailing cursor glyph -- is what a clean line equals.
 */
function editLine(m: Machine): string {
  const lines = textLines(m);
  return (lines[22]! + lines[23]!).replace(/\s+$/, "");
}

/** boot a fresh machine to the BASIC prompt (banner + ENTER walk) */
function bootToPrompt(m: Machine): void {
  for (let i = 0; i < 320; i++) m.frame();
  pulse(m, ["ENTER"], 2, 4);
  for (let i = 0; i < 20; i++) m.frame();
}

/**
 * Measure one key in one mode and return the text it typed ("" when the
 * key produced nothing, e.g. a control-code entry).  `baseline` is the
 * clean edit line this batch starts from; it is left restored -- one
 * rubout per produced buffer character, hard reset + boot walk when
 * that does not bring the exact baseline back.
 */
function measureKey(m: Machine, mode: MeasuredMode, key: string, baseline: string): string {
  // arm the mode
  if (mode === "E" || mode === "ESS") {
    m.keys.press("CS");
    m.keys.press("SS");
    for (let i = 0; i < 3; i++) m.frame();
    m.keys.release("CS");
    m.keys.release("SS");
    for (let i = 0; i < 4; i++) m.frame();
  }
  const combo = mode === "SS" || mode === "ESS" ? ["SS", key] : [key];

  const before = editLine(m);
  pulse(m, combo, 2, 4);
  const after = editLine(m);
  if (after === before) return "";

  // strip the old text (all but its trailing cursor glyph), then the
  // new cursor glyph: what remains is what this key typed
  const text = after.slice(before.length - 1, after.length - 1);

  // clean up: one rubout per buffer character produced; the line must
  // come back byte-identical to the baseline
  if (text.length > 0) {
    pulse(m, ["CS", "0"], 2, 4);
    if (editLine(m) !== baseline) {
      // unexpected state (a control key fired): big hammer
      m.hardReset();
      bootToPrompt(m);
      if (mode === "L") pulse(m, ["P"], 2, 4); // re-type the PRINT prefix
    }
  }
  return text;
}

/**
 * A measurement session on one private machine: the GUI measures mode
 * by mode, yielding to the browser between modes so it can paint a
 * progress indication.  Each measure() call leaves the edit line clean,
 * so the modes can run in any order.
 */
export interface KeymapSession {
  measure(mode: MeasuredMode): Record<string, string>;
}

export function startKeymapSession(romBytes: Uint8Array, keys: string[] = KEYMAP_KEYS): KeymapSession {
  const m = new Machine(false);
  m.loadNex(romBytes);
  bootToPrompt(m);
  const measureAll = (mode: MeasuredMode): Record<string, string> => {
    const out: Record<string, string> = {};
    if (mode === "L") pulse(m, ["P"], 2, 4); // PRINT first: cursor goes L
    const base = editLine(m);
    for (const k of keys) out[k] = measureKey(m, mode, k, base);
    if (mode === "L") pulse(m, ["CS", "0"], 2, 4); // rubout the PRINT prefix
    return out;
  };
  return { measure: measureAll };
}

/**
 * Measure the whole mode x key map on a private machine in one go.
 * `romBytes` are the .nex bytes of the ROM to inspect; the machine the
 * caller displays is never touched.
 */
export function measureKeymap(romBytes: Uint8Array, keys: string[] = KEYMAP_KEYS): KeymapResult {
  const session = startKeymapSession(romBytes, keys);
  const result: KeymapResult = { L: {}, K: {}, SS: {}, E: {}, ESS: {} };
  for (const mode of ["K", "L", "SS", "E", "ESS"] as MeasuredMode[]) {
    result[mode] = session.measure(mode);
  }
  return result;
}
