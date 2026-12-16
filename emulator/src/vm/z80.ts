/**
 * Complete Z80 interpreter for the NextMT virtual machine.
 *
 * Scope (emu-plan.md R1): every documented opcode plus the commonly relied
 * on undocumented ones (SLL CB 30-37, the ED aliases, NMOS OUT (C),0) and
 * the two ZX Spectrum Next NEXTREG encodings ED 91 / ED 92.  T-state counts
 * are per-instruction and only pace the 50 Hz frame budget -- there is no
 * contention model (DIVERGENCES).
 *
 * Block instructions (LDIR/CPIR/INIR/OTDR and friends) execute ONE iteration
 * per step() call and rewind PC to the instruction when they continue, so
 * interrupts are accepted between iterations exactly like real hardware:
 * the kernel's 8K screen copy LDIRs run a third of a frame at 28 MHz and
 * ticks must be able to land inside them.
 */

export const F_C = 0x01;
export const F_N = 0x02;
export const F_PV = 0x04;
export const F3 = 0x08;
export const F_H = 0x10;
export const F5 = 0x20;
export const F_Z = 0x40;
export const F_S = 0x80;

export interface Z80Bus {
  read8(addr: number): number;
  write8(addr: number, val: number): void;
  inPort(port: number): number;
  outPort(port: number, val: number): void;
  nextreg(reg: number, val: number): void;
  /** unimplemented opcode family (ED space etc.): report, keep running */
  fault(msg: string): void;
  /** maskable interrupt line asserted right now */
  intActive(): boolean;
}

// lookup tables -----------------------------------------------------------
const sz53 = new Uint8Array(256); // S/Z plus undocumented F3/F5
for (let v = 0; v < 256; v++) sz53[v] = (v & 0xa8) | (v === 0 ? F_Z : 0);
const sz53p = new Uint8Array(256); // ... plus parity
{
  const par = new Uint8Array(256);
  for (let v = 0; v < 256; v++) {
    let ones = 0;
    for (let i = 0; i < 8; i++) ones += (v >> i) & 1;
    par[v] = ones % 2 === 0 ? F_PV : 0;
  }
  for (let v = 0; v < 256; v++) sz53p[v] = sz53[v] | par[v];
}

export class Z80 {
  // main register set
  a = 0; f = 0; b = 0; c = 0; d = 0; e = 0; h = 0; l = 0;
  // shadow set
  a_ = 0; f_ = 0; b_ = 0; c_ = 0; d_ = 0; e_ = 0; h_ = 0; l_ = 0;
  ix = 0; iy = 0; sp = 0; pc = 0; i = 0; r = 0;
  iff1 = false;
  iff2 = false;
  im: 0 | 1 | 2 = 1;
  eiPending = false;
  halted = false;

  // (plain assignment: a parameter property is not strip-able TS, and
  // the TUI runs from node with --experimental-strip-types)
  bus: Z80Bus;

  constructor(bus: Z80Bus) {
    this.bus = bus;
  }

  // ---- pair accessors ----------------------------------------------------
  get bc() { return (this.b << 8) | this.c; }
  set bc(v: number) { this.b = (v >>> 8) & 0xff; this.c = v & 0xff; }
  get de() { return (this.d << 8) | this.e; }
  set de(v: number) { this.d = (v >>> 8) & 0xff; this.e = v & 0xff; }
  get hl() { return (this.h << 8) | this.l; }
  set hl(v: number) { this.h = (v >>> 8) & 0xff; this.l = v & 0xff; }
  get af() { return (this.a << 8) | this.f; }
  set af(v: number) { this.a = (v >>> 8) & 0xff; this.f = v & 0xff; }

  // ---- bus/stack helpers --------------------------------------------------
  rd(addr: number) { return this.bus.read8(addr & 0xffff); }
  wr(addr: number, v: number) { this.bus.write8(addr & 0xffff, v & 0xff); }
  rd16(addr: number) { return this.rd(addr) | (this.rd(addr + 1) << 8); }
  wr16(addr: number, v: number) { this.wr(addr, v); this.wr(addr + 1, v >>> 8); }
  push(v: number) { this.sp = (this.sp - 2) & 0xffff; this.wr16(this.sp, v); }
  pop() { const v = this.rd16(this.sp); this.sp = (this.sp + 2) & 0xffff; return v; }

  private imm8() { const v = this.rd(this.pc); this.pc = (this.pc + 1) & 0xffff; return v; }
  private imm16() { const lo = this.imm8(); return lo | (this.imm8() << 8); }

  // ---- interrupts ----------------------------------------------------------
  /** Accept a maskable interrupt (caller checked the line). Returns T-states. */
  acceptInt(): number {
    this.halted = false;
    this.push(this.pc);
    this.iff1 = false;
    this.eiPending = false;
    if (this.im === 2) {
      this.pc = this.rd16(((this.i << 8) | 0xff) & 0xffff);
    } else {
      this.pc = 0x0038; // IM1 (IM0 with 0xFF on the bus = RST $38)
    }
    return 13;
  }

  // ---- execution -----------------------------------------------------------
  step(): number {
    this.eiPending = false; // consumed unless EI re-arms it below
    if (this.halted) return 4;
    const op = this.rd(this.pc);
    this.pc = (this.pc + 1) & 0xffff;
    this.r = (this.r & 0x80) | ((this.r + 1) & 0x7f);
    return this.exec(op, 0);
  }

  /** opcode `op` with base `xy`: 0=HL, 1=IX, 2=IY */
  private exec(op: number, xy: 0 | 1 | 2): number {
    if (xy === 0) {
      if (op === 0xdd || op === 0xfd) {
        let b: 1 | 2 = op === 0xdd ? 1 : 2;
        let o = this.rd(this.pc);
        while (o === 0xdd || o === 0xfd) { // collapsed prefixes
          this.pc = (this.pc + 1) & 0xffff;
          this.r = (this.r & 0x80) | ((this.r + 1) & 0x7f);
          b = o === 0xdd ? 1 : 2;
          o = this.rd(this.pc);
        }
        this.pc = (this.pc + 1) & 0xffff;
        this.r = (this.r & 0x80) | ((this.r + 1) & 0x7f);
        if (o === 0xed) return this.execEd(b);
        if (o === 0xcb) return this.execXyCb(b);
        return this.exec(o, b);
      }
      if (op === 0xcb || op === 0xed) {
        // NB: step() already advanced PC past the prefix byte; execCb/
        // execEd fetch the opcode at PC themselves.
        return op === 0xcb ? this.execCb() : this.execEd(0);
      }
    }

    const xyp = xy === 1 ? this.ix : this.iy;
    const hl = xy === 0 ? this.hl : xyp;
    // (XY+d) displacement: fetched ONCE per instruction (real hardware
    // fetches it a single time; INC (IX+d) reads and writes the same cell)
    let xyDisp: number | null = null;
    const hlAddr = (): number => {
      if (xy === 0) return this.hl;
      if (xyDisp === null) xyDisp = sext(this.imm8());
      return (xyp + xyDisp) & 0xffff;
    };
    // In the DD/FD block the register operands 4/5 (H/L) normally become
    // XYH/XYL -- EXCEPT for the four memory-form opcodes LD H,(XY+d),
    // LD L,(XY+d), LD (XY+d),H and LD (XY+d),L (0x66/0x6E/0x74/0x75),
    // which use the real H and L registers.
    const realHL = xy !== 0 && (op === 0x66 || op === 0x6e || op === 0x74 || op === 0x75);
    const getR = (i: number): number => {
      switch (i) {
        case 0: return this.b;
        case 1: return this.c;
        case 2: return this.d;
        case 3: return this.e;
        case 4: return xy === 0 || realHL ? this.h : xyp >>> 8;
        case 5: return xy === 0 || realHL ? this.l : xyp & 0xff;
        case 6: return this.rd(hlAddr());
        default: return this.a;
      }
    };
    const setR = (i: number, v: number): void => {
      v &= 0xff;
      switch (i) {
        case 0: this.b = v; return;
        case 1: this.c = v; return;
        case 2: this.d = v; return;
        case 3: this.e = v; return;
        case 4:
          if (xy === 0 || realHL) this.h = v;
          else if (xy === 1) this.ix = (this.ix & 0x00ff) | (v << 8);
          else this.iy = (this.iy & 0x00ff) | (v << 8);
          return;
        case 5:
          if (xy === 0 || realHL) this.l = v;
          else if (xy === 1) this.ix = (this.ix & 0xff00) | v;
          else this.iy = (this.iy & 0xff00) | v;
          return;
        case 6: this.wr(hlAddr(), v); return;
        default: this.a = v; return;
      }
    };
    const setHL16 = (v: number): void => {
      if (xy === 0) this.hl = v;
      else if (xy === 1) this.ix = v & 0xffff;
      else this.iy = v & 0xffff;
    };
    const getRP = (i: number): number => {
      switch (i) {
        case 0: return this.bc;
        case 1: return this.de;
        case 2: return hl;
        default: return this.sp;
      }
    };
    const setRP = (i: number, v: number): void => {
      switch (i) {
        case 0: this.bc = v; return;
        case 1: this.de = v; return;
        case 2: setHL16(v); return;
        default: this.sp = v & 0xffff; return;
      }
    };

    const x = op >>> 6;
    const y = (op >>> 3) & 7;
    const z = op & 7;

    if (x === 0) {
      switch (z) {
        case 0:
          switch (y) {
            case 0: return 4;                                    // NOP
            case 1: {                                            // EX AF,AF'
              const a = this.a, f = this.f;
              this.a = this.a_; this.f = this.f_;
              this.a_ = a; this.f_ = f;
              return 4;
            }
            case 2: {                                            // DJNZ d
              const d = sext(this.imm8());
              this.b = (this.b - 1) & 0xff;
              if (this.b !== 0) {
                this.pc = (this.pc + d) & 0xffff;
                return 13;
              }
              return 8;
            }
            case 3: {                                            // JR d
              const d = sext(this.imm8());
              this.pc = (this.pc + d) & 0xffff;
              return 12;
            }
            default: {                                           // JR cc,d (4-7)
              const d = sext(this.imm8());
              if (this.cond(y - 4)) {
                this.pc = (this.pc + d) & 0xffff;
                return 12;
              }
              return 7;
            }
          }
        case 1:                                                  // LD rp,nn / ADD
          if (y & 1) {                                           // ADD HL,rp
            const v = getRP(y >> 1);
            const sum = hl + v;
            const r = sum & 0xffff;
            setHL16(r);
            this.f = (this.f & (F_S | F_Z | F_PV)) |
              (((hl & 0x0fff) + (v & 0x0fff)) > 0x0fff ? F_H : 0) |
              (sum > 0xffff ? F_C : 0) |
              ((r >>> 8) & 0x28);
            return xy !== 0 ? 15 : 11;
          }
          setRP(y >> 1, this.imm16());
          return xy !== 0 ? 14 : 10;
        case 2:
          switch (y) {
            case 0: this.wr(this.bc, this.a); return 7;          // LD (BC),A
            case 1: this.a = this.rd(this.bc); return 7;         // LD A,(BC)
            case 2: this.wr(this.de, this.a); return 7;          // LD (DE),A
            case 3: this.a = this.rd(this.de); return 7;         // LD A,(DE)
            case 4: {                                            // LD (nn),HL/XY
              const a = this.imm16();
              this.wr16(a, hl);
              return xy !== 0 ? 20 : 16;
            }
            case 5: setHL16(this.rd16(this.imm16()));            // LD HL/XY,(nn)
              return xy !== 0 ? 20 : 16;
            case 6: this.wr(this.imm16(), this.a); return 13;    // LD (nn),A
            default: this.a = this.rd(this.imm16()); return 13; // LD A,(nn)
          }
        case 3: {                                                // INC/DEC rp
          const v = getRP(y >> 1);
          setRP(y >> 1, (v + (y & 1 ? -1 : 1)) & 0xffff);
          return xy !== 0 ? 10 : 6;
        }
        case 4: {                                                // INC r
          const v = getR(y);
          const r = (v + 1) & 0xff;
          setR(y, r);
          this.f = (this.f & F_C) | sz53[r] |
            ((v & 0x0f) === 0x0f ? F_H : 0) | (v === 0x7f ? F_PV : 0);
          return xy !== 0 && y === 6 ? 23 : 4;
        }
        case 5: {                                                // DEC r
          const v = getR(y);
          const r = (v - 1) & 0xff;
          setR(y, r);
          this.f = (this.f & F_C) | sz53[r] | F_N |
            ((v & 0x0f) === 0 ? F_H : 0) | (v === 0x80 ? F_PV : 0);
          return xy !== 0 && y === 6 ? 23 : 4;
        }
        case 6:                                                  // LD r,n
          if (xy !== 0 && y === 6) {                              // LD (XY+d),n
            const addr = hlAddr();
            this.wr(addr, this.imm8());
            return 19;
          }
          setR(y, this.imm8());
          return xy !== 0 && y === 6 ? 11 : 7;
        default:
          switch (y) {
            case 0: {                                            // RLCA
              const c = this.a >>> 7;
              this.a = ((this.a << 1) | c) & 0xff;
              this.f = (this.f & (F_S | F_Z | F_PV)) | c | (this.a & 0x28);
              return 4;
            }
            case 1: {                                           // RRCA
              const c = this.a & 1;
              this.a = ((this.a >>> 1) | (c << 7)) & 0xff;
              this.f = (this.f & (F_S | F_Z | F_PV)) | c | (this.a & 0x28);
              return 4;
            }
            case 2: {                                           // RLA
              const c = this.a >>> 7;
              this.a = ((this.a << 1) | (this.f & 1)) & 0xff;
              this.f = (this.f & (F_S | F_Z | F_PV)) | c | (this.a & 0x28);
              return 4;
            }
            case 3: {                                           // RRA
              const c = this.a & 1;
              this.a = ((this.a >>> 1) | ((this.f & 1) << 7)) & 0xff;
              this.f = (this.f & (F_S | F_Z | F_PV)) | c | (this.a & 0x28);
              return 4;
            }
            case 4: return this.daa();                           // DAA
            case 5:                                             // CPL
              this.a = ~this.a & 0xff;
              this.f = (this.f & (F_S | F_Z | F_PV | F_C)) | F_H | F_N |
                (this.a & 0x28);
              return 4;
            case 6:                                            // SCF
              this.f = (this.f & (F_S | F_Z | F_PV)) | F_C | (this.a & 0x28);
              return 4;
            default: {                                          // CCF
              const c = this.f & F_C;
              this.f = (this.f & (F_S | F_Z | F_PV)) | (c ? F_H : 0) |
                (c ? 0 : F_C) | (this.a & 0x28);
              return 4;
            }
          }
      }
    }

    if (x === 1) {                                              // LD r,r' / HALT
      if (op === 0x76) { this.halted = true; return 4; }
      setR(y, getR(z));
      return xy !== 0 && (y === 6 || z === 6) ? 19 : 4;
    }

    if (x === 2) {                                              // ALU A,r'
      this.alu(y, getR(z));
      return xy !== 0 && z === 6 ? 19 : 4;
    }

    // x === 3: control block
    switch (z) {
      case 0:                                                   // RET cc
        if (this.cond(y)) {
          this.pc = this.pop();
          return 11;
        }
        return 5;
      case 1:
        switch (y) {
          case 0: case 2: case 4: case 6: {                     // POP
            const v = this.pop();
            switch (y) {
              case 0: this.bc = v; break;
              case 2: this.de = v; break;
              case 4: setHL16(v); break;
              default: this.af = v; break;
            }
            return xy !== 0 && y === 4 ? 14 : 10;
          }
          case 1: this.pc = this.pop(); return 10;               // RET
          case 3: {                                             // EXX
            let t = this.b; this.b = this.b_; this.b_ = t;
            t = this.c; this.c = this.c_; this.c_ = t;
            t = this.d; this.d = this.d_; this.d_ = t;
            t = this.e; this.e = this.e_; this.e_ = t;
            t = this.h; this.h = this.h_; this.h_ = t;
            t = this.l; this.l = this.l_; this.l_ = t;
            return 4;
          }
          case 5: this.pc = hl; return xy !== 0 ? 8 : 4;         // JP (HL)
          default: this.sp = hl & 0xffff; return xy !== 0 ? 10 : 6; // LD SP,HL
        }
      case 2: {                                                 // JP cc,nn
        const addr = this.imm16();
        if (this.cond(y)) this.pc = addr;
        return 10;
      }
      case 3:
        switch (y) {
          case 0: this.pc = this.imm16(); return 10;             // JP nn
          case 2: {                                             // OUT (n),A
            const p = this.imm8();
            this.bus.outPort((this.a << 8) | p, this.a);
            return 11;
          }
          case 3: {                                             // IN A,(n)
            const p = this.imm8();
            this.a = this.bus.inPort((this.a << 8) | p);
            return 11;
          }
          case 4: {                                            // EX (SP),HL/XY
            const m = this.rd16(this.sp);
            this.wr16(this.sp, hl);
            setHL16(m);
            return xy !== 0 ? 23 : 19;
          }
          case 5: {                                            // EX DE,HL
            const t = this.de;
            this.de = this.hl;
            this.hl = t;
            return 4;
          }
          case 6: this.iff1 = false; this.iff2 = false; return 4; // DI
          default:                                              // EI
            this.iff1 = true;
            this.iff2 = true;
            this.eiPending = true; // the following instruction is protected
            return 4;
        }
      case 4: {                                                 // CALL cc,nn
        const addr = this.imm16();
        if (this.cond(y)) {
          this.push(this.pc);
          this.pc = addr;
          return 17;
        }
        return 10;
      }
      case 5:
        if ((y & 1) === 0) {                                     // PUSH
          const v = y === 0 ? this.bc : y === 2 ? this.de :
            y === 4 ? hl : this.af;
          this.push(v);
          return xy !== 0 && y === 4 ? 15 : 11;
        }
        if (y === 1) {                                          // CALL nn
          const addr = this.imm16();
          this.push(this.pc);
          this.pc = addr;
          return 17;
        }
        return 4; // 3/5/7 = DD/ED/FD, handled in the prologue
      case 6:                                                   // ALU A,n
        this.alu(y, this.imm8());
        return 7;
      default:                                                  // RST y
        this.push(this.pc);
        this.pc = y << 3;
        return 11;
    }
  }

  private cond(cc: number): boolean {
    switch (cc) {
      case 0: return (this.f & F_Z) === 0;   // NZ
      case 1: return (this.f & F_Z) !== 0;   // Z
      case 2: return (this.f & F_C) === 0;   // NC
      case 3: return (this.f & F_C) !== 0;   // C
      case 4: return (this.f & F_PV) === 0;  // PO
      case 5: return (this.f & F_PV) !== 0;  // PE
      case 6: return (this.f & F_S) === 0;   // P
      default: return (this.f & F_S) !== 0; // M
    }
  }

  /** ALU: 0 ADD, 1 ADC, 2 SUB, 3 SBC, 4 AND, 5 XOR, 6 OR, 7 CP */
  private alu(op: number, v: number): void {
    const a = this.a;
    switch (op) {
      case 0: case 1: {                                          // ADD/ADC
        const cin = op === 1 && (this.f & F_C) !== 0 ? 1 : 0;
        const sum = a + v + cin;
        const r = sum & 0xff;
        this.f = sz53[r] |
          (((a & 0x0f) + (v & 0x0f) + cin) > 0x0f ? F_H : 0) |
          (sum > 0xff ? F_C : 0) |
          ((~(a ^ v) & (a ^ r)) & 0x80 ? F_PV : 0);
        this.a = r;
        return;
      }
      case 2: case 3: {                                          // SUB/SBC
        const cin = op === 3 && (this.f & F_C) !== 0 ? 1 : 0;
        const diff = a - v - cin;
        const r = diff & 0xff;
        this.f = sz53[r] | F_N |
          (((a & 0x0f) - (v & 0x0f) - cin) < 0 ? F_H : 0) |
          (diff < 0 ? F_C : 0) |
          ((((a ^ v) & (a ^ r)) & 0x80) !== 0 ? F_PV : 0);
        this.a = r; // both SUB and SBC store the result
        return;
      }
      case 4:                                                    // AND
        this.a = a & v;
        this.f = sz53p[this.a] | F_H;
        return;
      case 5:                                                    // XOR
        this.a = a ^ v;
        this.f = sz53p[this.a];
        return;
      case 6:                                                    // OR
        this.a = a | v;
        this.f = sz53p[this.a];
        return;
      default: {                                                 // CP
        const diff = a - v;
        const r = diff & 0xff;
        this.f = sz53[r] | F_N |
          (((a & 0x0f) - (v & 0x0f)) < 0 ? F_H : 0) |
          (diff < 0 ? F_C : 0) |
          ((((a ^ v) & (a ^ r)) & 0x80) !== 0 ? F_PV : 0);
      }
    }
  }

  private daa(): number {
    const a = this.a;
    const n = (this.f & F_N) !== 0;
    let corr = 0;
    if ((a & 0x0f) > 9 || (this.f & F_H) !== 0) corr |= 0x06;
    if (a > 0x99 || (this.f & F_C) !== 0) corr |= 0x60;
    const r = (n ? a - corr : a + corr) & 0xff;
    const carry = (corr & 0x60) !== 0 || (this.f & F_C) !== 0;
    this.f = (this.f & F_N) | sz53p[r] | (carry ? F_C : 0) |
      ((corr & 0x06) !== 0 ? F_H : 0);
    this.a = r;
    return 4;
  }

  // ---- ED -----------------------------------------------------------------
  private execEd(xy: 0 | 1 | 2): number {
    const op = this.rd(this.pc);
    this.pc = (this.pc + 1) & 0xffff;

    // Z80N NEXTREG encodings (the only Next-native opcodes NextMT uses)
    if (op === 0x91) {                                          // NEXTREG n,n
      const reg = this.imm8();
      const val = this.imm8();
      this.bus.nextreg(reg, val);
      return 20;
    }
    if (op === 0x92) {                                          // NEXTREG n,A
      const reg = this.imm8();
      this.bus.nextreg(reg, this.a);
      return 20;
    }

    if (op >= 0xa0 && op <= 0xbf) {                             // block group
      const kind = op & 3;      // 0 LD, 1 CP, 2 IN, 3 OUT
      const down = (op & 8) !== 0;
      const repeat = (op & 0x10) !== 0;
      return this.blockOp(kind, down, repeat);
    }

    if (op < 0x40 || op > 0x7f) {                               // undefined ED
      this.bus.fault(`undefined ED ${op.toString(16).padStart(2, "0")} at ${(this.pc - 1).toString(16).padStart(4, "0")}`);
      return 8;
    }

    // ED 0x40-0x7F: decode by low nibble (the ED matrix is column-structured)
    const t = op & 0x0f;
    const hi = op & 0xf0;
    switch (t) {
      case 0: case 8: {                                          // IN r,(C)
        const r = (op >>> 3) & 7;
        const v = this.bus.inPort(this.bc);
        if (r !== 6) this.setReg8(r, v);                        // r==6: IN (C)
        this.f = sz53p[v] | (this.f & F_C);
        return 12;
      }
      case 1: case 9: {                                          // OUT (C),r
        const r = (op >>> 3) & 7;
        if (r !== 6) this.bus.outPort(this.bc, this.getReg8(r));
        else this.bus.outPort(this.bc, 0);                      // NMOS OUT (C),0
        return 12;
      }
      case 2: case 0xa: {                                        // SBC/ADC HL,rp
        const rp = (op >>> 4) & 3;
        const adc = t === 0xa;
        const hl = xy === 1 ? this.ix : xy === 2 ? this.iy : this.hl;
        const v = this.rpEd(rp);
        if (adc) {
          const cin = (this.f & F_C) !== 0 ? 1 : 0;
          const sum = hl + v + cin;
          const r = sum & 0xffff;
          if (xy === 1) this.ix = r;
          else if (xy === 2) this.iy = r;
          else this.hl = r;
          // 16-bit flag rules: S/F3/F5 from the HIGH byte, Z from the
          // full 16-bit result (never just the low byte -- OUT-LINE4's
          // X_PTR compare prints a flashing '?' mid-listing otherwise)
          this.f = ((r >>> 8) & 0xa8) | (r === 0 ? F_Z : 0) |
            (((hl & 0x0fff) + (v & 0x0fff) + cin) > 0x0fff ? F_H : 0) |
            (sum > 0xffff ? F_C : 0) |
            ((~(hl ^ v) & (hl ^ r)) & 0x8000 ? F_PV : 0);
        } else {
          const cin = (this.f & F_C) !== 0 ? 1 : 0;
          const diff = hl - v - cin;
          const r = diff & 0xffff;
          if (xy === 1) this.ix = r;
          else if (xy === 2) this.iy = r;
          else this.hl = r;
          this.f = ((r >>> 8) & 0xa8) | (r === 0 ? F_Z : 0) | F_N |
            (((hl & 0x0fff) - (v & 0x0fff) - cin) < 0 ? F_H : 0) |
            (diff < 0 ? F_C : 0) |
            ((((hl ^ v) & (hl ^ r)) & 0x8000) !== 0 ? F_PV : 0);
        }
        return 15;
      }
      case 3: {                                                 // LD (nn),rp
        const a = this.imm16();
        this.wr16(a, this.rpEd((op >>> 4) & 3));
        return 20;
      }
      case 0xb: {                                               // LD rp,(nn)
        const a = this.imm16();
        const v = this.rd16(a);
        switch ((op >>> 4) & 3) {
          case 0: this.bc = v; break;
          case 1: this.de = v; break;
          case 2:
            if (xy === 1) this.ix = v;
            else if (xy === 2) this.iy = v;
            else this.hl = v;
            break;
          default: this.sp = v; break;
        }
        return 20;
      }
      case 4: case 0xc: {                                       // NEG (aliases)
        const a = this.a;
        const r = -a & 0xff;
        this.f = sz53[r] | F_N |
          ((a & 0x0f) !== 0 ? F_H : 0) |
          (a !== 0 ? F_C : 0) | (a === 0x80 ? F_PV : 0);
        this.a = r;
        return 8;
      }
      case 5: case 0xd: {                                       // RETN / RETI
        this.pc = this.pop();
        this.iff1 = this.iff2;
        return 14;
      }
      case 6: case 0xe: {                                       // IM 0/1/2
        if (op === 0x56 || op === 0x76) this.im = 1;
        else if (op === 0x5e || op === 0x7e) this.im = 2;
        else this.im = 0;
        return 8;
      }
      default: {                                                // t = 7 / 0xF
        switch (op) {
          case 0x47: this.i = this.a; return 9;                 // LD I,A
          case 0x4f: this.r = this.a; return 9;                  // LD R,A
          case 0x57:                                            // LD A,I
            this.f = (this.f & F_C) | sz53[this.i] | (this.iff2 ? F_PV : 0);
            this.a = this.i;
            return 9;
          case 0x5f: {                                          // LD A,R
            const r = this.r & 0xff;
            this.f = (this.f & F_C) | sz53[r] | (this.iff2 ? F_PV : 0);
            this.a = r;
            return 9;
          }
          case 0x67: {                                          // RRD
            const m = this.rd(this.hl);
            const a = this.a;
            this.a = (a & 0xf0) | (m & 0x0f);
            this.wr(this.hl, ((m >>> 4) | ((a & 0x0f) << 4)) & 0xff);
            this.f = (this.f & F_C) | sz53p[this.a];
            return 18;
          }
          case 0x6f: {                                          // RLD
            const m = this.rd(this.hl);
            const a = this.a;
            this.a = (a & 0xf0) | (m >>> 4);
            this.wr(this.hl, (((m & 0x0f) << 4) | (a & 0x0f)) & 0xff);
            this.f = (this.f & F_C) | sz53p[this.a];
            return 18;
          }
          default: // ED 77 / ED 7F: undefined
            return 8;
        }
      }
    }
  }

  private rpEd(y: number): number {
    switch (y) {
      case 0: return this.bc;
      case 1: return this.de;
      case 2: return this.hl;
      default: return this.sp;
    }
  }

  /** one iteration of a block instruction; PC rewinds while continuing */
  private blockOp(kind: number, down: boolean, repeat: boolean): number {
    const inc = down ? -1 : 1;
    switch (kind) {
      case 0: {                                                 // LDI/LDD[ R]
        const v = this.rd(this.hl);
        this.wr(this.de, v);
        this.hl = (this.hl + inc) & 0xffff;
        this.de = (this.de + inc) & 0xffff;
        const bc = (this.bc - 1) & 0xffff;
        this.bc = bc;
        this.f = (this.f & (F_S | F_Z | F_C)) | (bc !== 0 ? F_PV : 0) |
          (((v & 0x0f) + inc > 0x0f || (v & 0x0f) + inc < 0) ? F_H : 0) |
          ((v + inc) & 0x28);
        if (repeat && bc !== 0) {
          this.pc = (this.pc - 2) & 0xffff;
          return 21;
        }
        return 16;
      }
      case 1: {                                                 // CPI/CPD[ R]
        const a = this.a;
        const v = this.rd(this.hl);
        const diff = (a - v) & 0xff;
        this.hl = (this.hl + inc) & 0xffff;
        const bc = (this.bc - 1) & 0xffff;
        this.bc = bc;
        const half = ((a & 0x0f) - (v & 0x0f)) < 0;
        const n = (diff - (half ? 1 : 0)) & 0xff; // NMOS F3/F5 source
        this.f = sz53[diff] | F_N | (half ? F_H : 0) |
          (bc !== 0 ? F_PV : 0) | (n & 0x28);
        const done = diff === 0 || bc === 0;
        if (repeat && !done) {
          this.pc = (this.pc - 2) & 0xffff;
          return 21;
        }
        return 16;
      }
      case 2: {                                                 // INI/IND[ R]
        const v = this.bus.inPort(this.bc);
        this.wr(this.hl, v);
        this.hl = (this.hl + inc) & 0xffff;
        this.b = (this.b - 1) & 0xff;
        const n = (v + inc) & 0xff;
        this.f = sz53[this.b] | (this.b === 0 ? F_Z : 0) | F_N |
          (((v & 0x0f) + inc > 0x0f) ? F_H : 0) | (n & 0x28);
        if (repeat && this.b !== 0) {
          this.pc = (this.pc - 2) & 0xffff;
          return 21;
        }
        return 16;
      }
      default: {                                                // OUTI/OUTD[ R]
        const v = this.rd(this.hl);
        this.b = (this.b - 1) & 0xff;
        this.bus.outPort(this.bc, v);
        this.hl = (this.hl + inc) & 0xffff;
        const n = (v + inc) & 0xff;
        this.f = sz53[this.b] | (this.b === 0 ? F_Z : 0) | F_N |
          (((v & 0x0f) + inc > 0x0f) ? F_H : 0) | (n & 0x28);
        if (repeat && this.b !== 0) {
          this.pc = (this.pc - 2) & 0xffff;
          return 21;
        }
        return 16;
      }
    }
  }

  // ---- CB -------------------------------------------------------------------
  private execCb(): number {
    const op = this.rd(this.pc);
    this.pc = (this.pc + 1) & 0xffff;
    const y = op >>> 3;
    const z = op & 7;
    if (z === 6) {
      const v = this.rd(this.hl);
      const r = this.cbOp(y, v);
      if (y < 8 || y >= 16) this.wr(this.hl, r); // BIT never writes
      return 15;
    }
    const v = this.getReg8(z);
    const r = this.cbOp(y, v);
    this.setReg8(z, r);
    return 8;
  }

  private execXyCb(xyb: 1 | 2): number {
    const d = sext(this.rd(this.pc));
    this.pc = (this.pc + 1) & 0xffff;
    const op = this.rd(this.pc);
    this.pc = (this.pc + 1) & 0xffff;
    const y = op >>> 3;
    const addr = ((xyb === 1 ? this.ix : this.iy) + d) & 0xffff;
    const v = this.rd(addr);
    const r = this.cbOp(y, v);
    if (y < 8 || y >= 16) this.wr(addr, r); // BIT never writes
    return 23;
  }

  private cbOp(y: number, v: number): number {
    if (y < 8) {                                                 // rot/shift
      let r = v;
      let c = 0;
      switch (y) {
        case 0: c = v >>> 7; r = ((v << 1) | c) & 0xff; break;         // RLC
        case 1: c = v & 1; r = ((v >>> 1) | (c << 7)) & 0xff; break;   // RRC
        case 2: c = v >>> 7; r = ((v << 1) | (this.f & 1)) & 0xff; break; // RL
        case 3: c = v & 1; r = ((v >>> 1) | ((this.f & 1) << 7)) & 0xff; break; // RR
        case 4: c = v >>> 7; r = (v << 1) & 0xff; break;               // SLA
        case 5: c = v & 1; r = ((v >>> 1) | (v & 0x80)) & 0xff; break; // SRA
        case 6: c = v >>> 7; r = ((v << 1) | 1) & 0xff; break;        // SLL (undoc)
        default: c = v & 1; r = v >>> 1; break;                        // SRL
      }
      this.f = sz53p[r] | c;
      return r;
    }
    if (y < 16) {                                                // BIT (no write)
      const bit = y & 7;
      const set = (v & (1 << bit)) !== 0;
      this.f = (this.f & F_C) | F_H |
        (set ? 0 : F_Z | F_PV) |
        (bit === 7 && !set ? F_S : 0) |
        (v & 0x28);
      return v;
    }
    if (y < 24) return (v & ~(1 << (y & 7))) & 0xff;            // RES
    return (v | (1 << (y & 7))) & 0xff;                          // SET
  }

  private getReg8(i: number): number {
    switch (i) {
      case 0: return this.b;
      case 1: return this.c;
      case 2: return this.d;
      case 3: return this.e;
      case 4: return this.h;
      case 5: return this.l;
      case 7: return this.a;
      default: return 0;
    }
  }
  private setReg8(i: number, v: number): void {
    switch (i) {
      case 0: this.b = v; break;
      case 1: this.c = v; break;
      case 2: this.d = v; break;
      case 3: this.e = v; break;
      case 4: this.h = v; break;
      case 5: this.l = v; break;
      case 7: this.a = v; break;
    }
  }
}

export function sext(v: number): number {
  return v < 128 ? v : v - 256;
}
