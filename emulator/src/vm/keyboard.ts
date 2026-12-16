/**
 * The Spectrum 40-key matrix (R3).
 *
 * The ULA port $FE: the half-row is selected by the bits of the HIGH byte of
 * the port address (the ROM scans with BC = $FEFE, $FDFE, $FBFE, ... one bit
 * low); the low 5 bits of the returned byte are the five keys of every
 * selected half-row ANDed together (0 = pressed).  Bits 5-7 read as 1s (bit 6
 * is the EAR input, modelled as 'no signal' until E2).
 *
 * Browser mapping (the single table, R3):
 *   bare letter/digit  -> the K/L-mode matrix key
 *   Shift + letter     -> Caps Shift + key (upper case)
 *   Ctrl  + key        -> Caps Shift + key (K/C-mode keywords)
 *   Alt   + key        -> Symbol Shift + key (E-mode tokens and symbols)
 *   Enter/Space/Backspace/arrow keys as listed in BROWSER_MAP (main.ts).
 * The ROM owns all K/L/E/G/C-mode logic; the emulator only closes switches.
 */

/** per half-row: the five key names, bit 0..bit 4 */
const HALF_ROWS: string[][] = [
  ["CS", "Z", "X", "C", "V"],
  ["A", "S", "D", "F", "G"],
  ["Q", "W", "E", "R", "T"],
  ["1", "2", "3", "4", "5"],
  ["0", "9", "8", "7", "6"],
  ["P", "O", "I", "U", "Y"],
  ["ENTER", "L", "K", "J", "H"],
  ["SPACE", "SS", "M", "N", "B"],
];

/** key name -> { row, bit } */
export const KEY_INDEX: ReadonlyMap<string, { row: number; bit: number }> = (() => {
  const m = new Map<string, { row: number; bit: number }>();
  HALF_ROWS.forEach((names, row) =>
    names.forEach((name, bit) => m.set(name, { row, bit })));
  return m;
})();

export class Keyboard {
  /** 8 half-rows; bits 0-4: 0 = pressed */
  readonly rows: number[] = new Array(8).fill(0x1f);
  /** currently held key names (any source: browser, virtual keyboard, tests) */
  readonly down = new Set<string>();

  press(name: string): void {
    const k = KEY_INDEX.get(name);
    if (!k) return;
    this.down.add(name);
    this.rows[k.row] &= ~(1 << k.bit) & 0xff;
  }

  release(name: string): void {
    const k = KEY_INDEX.get(name);
    if (!k) return;
    this.down.delete(name);
    this.rows[k.row] |= 1 << k.bit;
  }

  /** press CS/SS together with `name` (specs are ["CS","P"] style lists) */
  pressCombo(specs: string[]): void {
    for (const s of specs) this.press(s);
  }

  releaseCombo(specs: string[]): void {
    for (const s of specs) this.release(s);
  }

  releaseAll(): void {
    for (const name of [...this.down]) this.release(name);
  }

  /** ULA read for port with (port & 0xff) === 0xfe */
  readPort(port: number): number {
    const hi = (port >>> 8) & 0xff;
    let v = 0xff;
    for (let n = 0; n < 8; n++) {
      if ((hi & (1 << n)) === 0) v &= this.rows[n]!;
    }
    return (v & 0x1f) | 0xe0; // bits 5-7 high: EAR = no signal
  }
}
