/**
 * ULA rendering and screen text decoding.
 *
 * The ULA renders the fixed PAGE_DISPLAY (page 10, per
 * src/nextmt_m4.asm): only the visible task's slot-2 maps there, and
 * the kernel keeps the visible task's content on it -- so the display
 * is stable while background tasks write their own pages during their
 * timeslices.  FLASH toggles every 16 frames like real hardware.
 *
 * textLines() decodes the pixel bitmap back to characters by glyph-matching
 * against the writable ROM font plate (page 13, the patched ROM upper half,
 * font at ROM address $3D00 = page offset $1D00).  This is how the headless
 * tests "read" the screen.
 */

import type { Machine } from "./machine.ts";

export const SCREEN_W = 320;  // 256 + 2x32 border
export const SCREEN_H = 256;  // 192 + 2x32 border

/** The fixed page the ULA renders (src/nextmt_m4.asm: PAGE_DISPLAY).
 *  Only the visible task's slot-2 maps here, and the kernel copies the
 *  visible content in and out on DRIVE switches, so this page -- not
 *  whatever slot 2 happens to map during a timeslice -- is the stable
 *  "what the display shows" truth. */
export const PAGE_DISPLAY = 10;

/**
 * The raw screen dump as a .SCR: the first 6912 bytes of the fixed ULA
 * display page (6144 bitmap + 768 attributes), the same format the
 * hardware screenshots and all the tools read.  Shared by the browser
 * front-end and the TUI so both write byte-identical files.
 */
export function scrDump(m: Machine): Uint8Array | null {
  const page = m.pages[PAGE_DISPLAY];
  return page ? page.subarray(0, 6912).slice() : null;
}

// standard ULA palette, packed as little-endian ABGR (A<<24|B<<16|G<<8|R)
// for direct ImageData/Uint32 writes
const PALETTE: number[] = [
  0xff000000, 0xffc80000, 0xff0000c8, 0xffc800c8,
  0xff00c800, 0xffc8c800, 0xff00c8c8, 0xffc8c8c8,
  0xff000000, 0xffff0000, 0xff0000ff, 0xffff00ff,
  0xff00ff00, 0xffffff00, 0xff00ffff, 0xffffffff,
];

/** pixel-line base offset within the screen area, 48K ULA layout */
function lineBase(y: number): number {
  return ((y & 7) << 8) | ((y & 0x38) << 2) | ((y & 0xc0) << 5);
}

/** Render one frame into `out` (Uint32Array of 320*256 ABGR pixels). */
export function renderScreen(m: Machine, out: Uint32Array): void {
  // border
  out.fill(PALETTE[m.border & 7]!, 0, SCREEN_W * SCREEN_H);
  const scr = m.pages[PAGE_DISPLAY]; // the fixed ULA display page
  if (!scr) return;
  const flash = (m.frameCount >> 4) & 1;
  for (let row = 0; row < 24; row++) {
    for (let col = 0; col < 32; col++) {
      const attr = scr[0x1800 + row * 32 + col]!;
      let ink = attr & 7;
      let paper = (attr >> 3) & 7;
      const bright = attr & 0x40 ? 8 : 0;
      if ((attr & 0x80) !== 0 && flash !== 0) {
        const t = ink; ink = paper; paper = t;
      }
      const inkC = PALETTE[bright | ink]!;
      const paperC = PALETTE[bright | paper]!;
      const cellBase = lineBase(row * 8);
      for (let i = 0; i < 8; i++) {
        const bits = scr[cellBase + (i << 8) + col]!;
        let py = (row * 8 + i + 32) * SCREEN_W + (col * 8 + 32);
        for (let bit = 7; bit >= 0; bit--) {
          out[py] = (bits >> bit) & 1 ? inkC : paperC;
          py++;
        }
      }
    }
  }
}

/**
 * Decode the visible 24x32 text into a grid by glyph-matching the ROM
 * font plate.  Cells whose glyph is not a standard character (UDGs,
 * token graphics, anything outside 0x20-0x7F) decode as null -- the
 * TUI drops those, textLines() renders them as '?'.
 */
export function decodeGrid(m: Machine): (string | null)[][] {
  const grid: (string | null)[][] = [];
  const scr = m.pages[PAGE_DISPLAY]; // the fixed ULA display page
  if (!scr) return grid;
  // The font plate covers 0x20-0x7F at page offset $1D00 of the high page
  // of the boot-time $0000-$3FFF bank pair: page 13 for the NextMT layout
  // (bank 6), page 5 for the 48K ROM wrapper (bank 2).  machine.fontPage
  // snapshots it at boot because the kernel remaps slot 1 at runtime.
  const font = m.pages[m.fontPage];
  if (!font) return grid;

  const glyphToChar = new Map<number, number>();
  for (let c = 0x20; c <= 0x7f; c++) {
    let key = 0;
    for (let i = 0; i < 8; i++) {
      key = (key * 31 + font[0x1d00 + (c - 0x20) * 8 + i]!) | 0;
    }
    if (!glyphToChar.has(key)) glyphToChar.set(key, c);
  }

  for (let row = 0; row < 24; row++) {
    const line: (string | null)[] = [];
    for (let col = 0; col < 32; col++) {
      let key = 0;
      const cellBase = lineBase(row * 8);
      for (let i = 0; i < 8; i++) {
        key = (key * 31 + scr[cellBase + (i << 8) + col]!) | 0;
      }
      const code = glyphToChar.get(key);
      line.push(code === undefined ? null : String.fromCharCode(code));
    }
    grid.push(line);
  }
  return grid;
}

/**
 * Decode the visible 24x32 text into strings by glyph-matching the ROM font
 * plate.  Unrecognised glyphs (UDGs, token chars beyond the font range)
 * decode as '?'.  (Thin wrapper over decodeGrid, which keeps the null.)
 */
export function textLines(m: Machine): string[] {
  return decodeGrid(m).map((row) =>
    row.map((c) => c ?? "?").join("")
  );
}
