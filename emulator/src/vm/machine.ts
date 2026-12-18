/**
 * The NextMT virtual machine: Z80 + ZX Spectrum Next MMU subset + ULA port.
 *
 * The hardware contract is the complete inventory in emu-plan.md section 2
 * (everything NextMT touches and nothing more).  Semantics of the tricky
 * parts (NEX handover state, the hw-im2 latch mode, the ULA interrupt
 * pulse window, the pending-status clears) are ported from tools/nexsim.py,
 * which is the hardware-verified ground truth for the M1/M4 boot path.
 */

import { Z80, type Z80Bus } from "./z80.ts";
import { loadNex, type NexImage } from "./nex.ts";
import { Keyboard } from "./keyboard.ts";
import { SdCard } from "./sd.ts";

export const PAGE_COUNT = 224;      // 224 x 8K = 1.75 MB (Next page pool)
export const PAGE_SIZE = 8192;

/** cycles per frame at 3.5 MHz (a 48K frame); scaled by the CPU speed reg */
const FRAME_35 = 69888;
/** ULA interrupt pulse window in cycles (nexsim's proven model) */
const INT_WINDOW = 256;

export class Machine implements Z80Bus {
  pages: Uint8Array[] = [];
  /** 8 MMU slots: page memory or undefined = unmapped (diagnostic) */
  slotMem: (Uint8Array | undefined)[] = new Array(8).fill(undefined);
  /** page number mapped in each slot, -1 = unmapped */
  slotPage: number[] = new Array(8).fill(-1);

  cpu: Z80;
  cycles = 0;
  frameCount = 0;
  nextFrameAt = FRAME_35;
  intWindowUntil = -1;
  hwIm2 = true;      // NextReg $C0 bit 0: NEX loaders hand over in latch mode
  pendingInt = false; // latched ULA request (hw-im2 mode)
  ulaInt = true;     // NextReg $22 semantics: enabled after boot writes 0

  nrSelect = 0;
  nrShadow = new Uint8Array(256); // readable storage for unmodelled regs
  buttons = 0;       // NextReg $10: bit 1 = DRIVE held (driven by the UI)
  speedReg = 3;      // NextReg $07: 3 = 28 MHz (the hardware handover state)
  border = 7;
  /** the 40-key matrix, driven by the UI and the tests (E1) */
  keys = new Keyboard();
  /** two SD slots (E2): raw card images behind the SPI model */
  cards: (SdCard | undefined)[] = [undefined, undefined];
  /** $E7 CS latch: bit n low = card n selected */
  private csLatch = 0xff;
  /** MISO byte of the last OUT $EB exchange (sd_xchg: out then in) */
  private lastMiso = 0xff;

  strict: boolean;
  faults: string[] = [];

  resetRequested = false;
  onReset: (() => void) | null = null;
  onFrameBoundary: (() => void) | null = null;

  nex: NexImage | null = null;
  /** high page of the boot-time $0000-$3FFF bank: the ROM font plate */
  fontPage = 13;

  constructor(strict = false) {
    this.strict = strict;
    for (let i = 0; i < PAGE_COUNT; i++) this.pages.push(new Uint8Array(PAGE_SIZE));
    this.cpu = new Z80(this);
  }

  // ---- NEX ------------------------------------------------------------------
  loadNex(data: Uint8Array): void {
    this.nex = loadNex(data);
    this.hardReset();
  }

  hardReset(): void {
    const nex = this.nex;
    if (!nex) throw new Error("hardReset without a loaded NEX");
    for (const p of this.pages) p.fill(0);
    for (let b = 0; b < nex.banks.length; b++) {
      const bank = nex.banks[b];
      if (!bank) continue;
      this.pages[b * 2].set(bank.subarray(0, PAGE_SIZE));
      this.pages[b * 2 + 1].set(bank.subarray(PAGE_SIZE, 2 * PAGE_SIZE));
    }
    // handover state (hardware truth, not nexsim's diagnostic fiction):
    // the file's banks are mapped into consecutive slot pairs in FILE order,
    // then the entry bank lands in slots 6/7.  For NextMT's nex (banks
    // 6,8,9 + entry 9) that means slot 0 = page 12 -- REQUIRED: the task
    // factory's birth stores to $0000-$0004 write page 12 through slot 0
    // ("the one window never remapped", src/nextmt_m4.asm k_task_new).
    this.slotMem.fill(undefined);
    this.slotPage.fill(-1);
    let slot = 0;
    for (const bank of nex.fileBanks) {
      if (slot >= 6) break;
      this.mapSlot(slot, bank * 2);
      this.mapSlot(slot + 1, bank * 2 + 1);
      slot += 2;
    }
    this.mapSlot(6, nex.entryBank * 2);
    this.mapSlot(7, nex.entryBank * 2 + 1);
    // The ROM font plate: the high page of the boot-time $0000-$3FFF bank
    // pair (page 13 for NextMT, slot 1 = bank 6).  Snapshot it here: the
    // kernel remaps slot 1 during task slices, but the font plate itself
    // never moves.  screen.ts decodes the screen against this page.
    this.fontPage = this.slotPage[1] < 0 ? 13 : this.slotPage[1];
    this.cpu.sp = nex.sp;
    this.cpu.pc = nex.pc;
    this.cpu.a = this.cpu.f = this.cpu.b = this.cpu.c = this.cpu.d = 0;
    this.cpu.e = this.cpu.h = this.cpu.l = this.cpu.i = this.cpu.r = 0;
    this.cpu.ix = this.cpu.iy = 0;
    this.cpu.a_ = this.cpu.f_ = this.cpu.b_ = this.cpu.c_ = 0;
    this.cpu.d_ = this.cpu.e_ = this.cpu.h_ = this.cpu.l_ = 0;
    this.cpu.iff1 = false;
    this.cpu.iff2 = false;
    this.cpu.im = 1;
    this.cpu.eiPending = false;
    this.cpu.halted = false;

    this.cycles = 0;
    this.frameCount = 0;
    this.nextFrameAt = FRAME_35 << this.speedReg;
    this.intWindowUntil = -1;
    this.hwIm2 = true;
    this.pendingInt = false;
    this.nrShadow.fill(0);
    this.nrSelect = 0;
    this.speedReg = 3;
    this.border = 7;
    this.keys.releaseAll();
    this.resetRequested = false;
    this.faults.length = 0;
    this.onReset?.();
  }

  private mapSlot(slot: number, page: number): void {
    if (page < 0 || page >= PAGE_COUNT) {
      this.fault(`MMU slot ${slot} mapped to invalid page ${page}`);
      return;
    }
    this.slotPage[slot] = page;
    this.slotMem[slot] = this.pages[page];
  }

  // ---- Z80Bus ----------------------------------------------------------------
  read8(addr: number): number {
    const m = this.slotMem[addr >>> 13];
    if (m === undefined) {
      this.fault(`read from unmapped slot at ${addr.toString(16)} (pc ${this.cpu.pc.toString(16)})`);
      return 0;
    }
    return m[addr & 0x1fff];
  }

  write8(addr: number, val: number): void {
    const m = this.slotMem[addr >>> 13];
    if (m === undefined) {
      this.fault(`write to unmapped slot at ${addr.toString(16)} (pc ${this.cpu.pc.toString(16)})`);
      return;
    }
    m[addr & 0x1fff] = val & 0xff;
  }

  inPort(port: number): number {
    const lo = port & 0xff;
    if (lo === 0xfe) { // ULA keyboard/EAR: half-row select is the HIGH byte
      return this.keys.readPort(port);
    }
    if (lo === 0xeb) { // SPI MISO: what the card clocked out on the last OUT
      return this.lastMiso;
    }
    if (port === 0x253b) return this.nextregRead(this.nrSelect);
    if (port === 0x243b) return this.nrSelect;
    // SD SPI (E2) and everything else: stub for now (E2 fills these in)
    this.fault(`unmodelled IN port ${port.toString(16)} (pc ${this.cpu.pc.toString(16)})`);
    return 0xff;
  }

  outPort(port: number, val: number): void {
    const lo = port & 0xff;
    if (lo === 0xfe) { // border (bits 0-2) + beeper (bit 3): border only
      this.border = val & 7;
      return;
    }
    if (lo === 0xeb) { // SPI MOSI: clock the byte into the selected card
      const card = this.cards.find((c, n) => c !== undefined && (this.csLatch & (1 << n)) === 0);
      this.lastMiso = card ? card.exchange(val) : 0xff;
      return;
    }
    if (lo === 0xe7) { // SPI CS: bit n low = card n; falling edge = re-select
      for (let n = 0; n < 2; n++) {
        const was = (this.csLatch & (1 << n)) === 0;
        const now = (val & (1 << n)) === 0;
        if (!was && now) this.cards[n]?.select();
      }
      this.csLatch = val & 0xff;
      return;
    }
    if (port === 0x243b) {
      this.nrSelect = val & 0xff;
      return;
    }
    if (port === 0x253b) {
      this.nextregWrite(this.nrSelect, val & 0xff);
      return;
    }
    this.fault(`unmodelled OUT port ${port.toString(16)} <- ${val.toString(16)} (pc ${this.cpu.pc.toString(16)})`);
  }

  nextreg(reg: number, val: number): void {
    this.nextregWrite(reg, val & 0xff);
  }

  fault(msg: string): void {
    if (this.strict) throw new Error(`VM fault: ${msg}`);
    this.faults.push(msg);
    if (this.faults.length > 50) this.faults.shift();
  }

  // ---- NEXTREG ----------------------------------------------------------------
  nextregWrite(reg: number, val: number): void {
    if (reg >= 0x50 && reg <= 0x57) {
      this.mapSlot(reg - 0x50, val);
      return;
    }
    switch (reg) {
      case 0x07: // CPU speed: 0=3.5, 1=7, 2=14, 3=28 MHz
        this.speedReg = val & 3;
        return;
      case 0x02: // bit 1 = core hard-reset request
        if (val & 2) this.resetRequested = true;
        return;
      case 0xc0: // interrupt subsystem mode: bit 0 = hw-im2 latched requests
        this.hwIm2 = (val & 1) !== 0;
        return;
      case 0xc8: // clear pending interrupt status (bit 0 = ULA int)
        if (val & 1) this.pendingInt = false;
        return;
      case 0x22: // ULA interrupt enable mask
        this.ulaInt = true; // boot writes 0 = ULA int enabled; never disabled
        return;
      default:
        this.nrShadow[reg] = val; // accepted, no modelled effect
        return;
    }
  }

  nextregRead(reg: number): number {
    if (reg >= 0x50 && reg <= 0x57) return this.slotPage[reg - 0x50] & 0xff;
    switch (reg) {
      case 0x07: return this.speedReg;
      case 0x10: return this.buttons;
      case 0x22: return this.intLineActive() ? 0x80 : 0x00;
      case 0xc0: return this.hwIm2 ? 1 : 0;
      default: return this.nrShadow[reg];
    }
  }

  // ---- interrupt line -----------------------------------------------------------
  /** Z80Bus hook: maskable interrupt line asserted right now. */
  intActive(): boolean {
    return this.intLineActive();
  }

  /** ULA /INT asserted: pulse window, or latched request in hw-im2 mode. */
  intLineActive(): boolean {
    if (this.ulaInt && this.cycles < this.intWindowUntil) return true;
    return this.hwIm2 && this.pendingInt;
  }

  // ---- frame -----------------------------------------------------------------
  cyclesPerFrame(): number {
    return FRAME_35 << this.speedReg;
  }

  /** Run one 50 Hz frame: budget of cycles, one interrupt pulse. */
  frame(): void {
    const frameEnd = this.cycles + this.cyclesPerFrame();
    while (this.cycles < frameEnd) {
      if (this.cycles >= this.nextFrameAt) {
        this.nextFrameAt += this.cyclesPerFrame();
        this.intWindowUntil = this.cycles + INT_WINDOW;
        this.frameCount++;
        if (this.hwIm2) this.pendingInt = true;
        this.onFrameBoundary?.();
      }
      if (this.resetRequested) {
        this.hardReset();
        return;
      }
      if (this.cpu.iff1 && !this.cpu.eiPending && this.intLineActive()) {
        this.cycles += this.cpu.acceptInt();
      }
      this.cycles += this.cpu.step();
    }
  }
}
