/**
 * The SPI SD card model (E2, R4): two slots, ports $EB (data) / $E7 (CS,
 * bit n low = card n).  Byte-accurate framing for the exact command set
 * the kernel driver uses (src/nextmt_m4.asm sd_xchg/sd_cmd/sd_init/
 * sd_read/sd_write -- the transplanted fc37b45 driver, the hardware
 * ground truth):
 *
 *   - sd_xchg is full duplex: OUT $EB clocks MOSI out, IN $EB returns the
 *     MISO byte of the same 8 clocks.  The response for a window is what
 *     the card had queued BEFORE the byte is digested.
 *   - sd_init's FAST PATH: the machine's power-up leaves the cards
 *     initialised in SPI mode, CRC off -- so CMD58 answers R1 $00
 *     immediately (ready) and the OCR reports CCS (SDHC block addressing).
 *     The full CMD0 -> CMD8 -> CMD55/ACMD41 path is modelled too: CMD0
 *     demotes to idle ($01), CMD8 echoes the $1AA arg, ACMD41 (HCS set)
 *     re-readies the card.
 *   - CMD17: R1 $00, then the $FE data token, 512 bytes, 2 CRC bytes.
 *   - CMD24: R1 $00, then the card waits for the $FE token, collects 512
 *     bytes + 2 dummy CRCs, then answers the data-response token $05
 *     and is instantly not-busy ($FF) -- the driver's busy poll sees done.
 *   - Deselect (CS high) aborts any transaction; a new select starts a
 *     clean command state.  With no card selected IN $EB reads $FF: the
 *     driver's response-wait loop times out -> CF=1, "no card".
 *
 * Cards are plain raw images (mksd16.py FAT16 / --fat32, or real card
 * dumps); writes mutate the image in memory (E4 adds persistence).
 */

const BLOCK = 512;

export class SdCard {
  readonly image: Uint8Array;
  /** true once a CMD24 commit mutated the image (E4: persistence marks);
   *  cleared by the host after it stores the bytes */
  dirty = false;
  private phase: "idle" | "cmd" | "rdata" | "wtoken" | "wdata" | "wcrc" = "idle";
  private cmd: number[] = [];
  private resp: number[] = [];
  private byteAddr = 0;
  private dataIdx = 0;
  private crcIdx = 0;
  private writeBuf = new Uint8Array(BLOCK);
  private ready = true; // power-up state: the FPGA boot initialised us

  constructor(image: Uint8Array) {
    this.image = image;
  }

  /** CS falling edge (re-selected): abort any transaction, clean state */
  select(): void {
    this.phase = "idle";
    this.cmd = [];
    this.resp = [];
  }

  /** one 8-clock exchange: MOSI in, MISO out (response queued first) */
  exchange(mosi: number): number {
    const miso = this.emit();
    this.feed(mosi & 0xff);
    return miso;
  }

  private emit(): number {
    if (this.resp.length > 0) return this.resp.shift()!;
    switch (this.phase) {
      case "rdata":
        if (this.dataIdx < BLOCK) return this.image[this.byteAddr + this.dataIdx++] ?? 0;
        this.dataIdx++; // 2 CRC bytes then idle
        if (this.dataIdx > BLOCK + 2) this.phase = "idle";
        return 0xff;
      default:
        return 0xff; // idle / command reception / write token wait
    }
  }

  private feed(b: number): void {
    switch (this.phase) {
      case "idle":
        // a command byte has bit 6 set and bit 7 clear (cmd | $40)
        if ((b & 0xc0) === 0x40) {
          this.cmd = [b & 0x3f];
          this.phase = "cmd";
        }
        return;
      case "cmd":
        this.cmd.push(b);
        if (this.cmd.length === 6) {
          this.phase = "idle"; // dispatch overrides to rdata/wtoken when it starts a data phase
          this.dispatch(this.cmd[0]!, (this.cmd[1]! << 24) | (this.cmd[2]! << 16) | (this.cmd[3]! << 8) | this.cmd[4]!);
        }
        return;
      case "wtoken":
        if (b === 0xfe) {
          this.phase = "wdata";
          this.dataIdx = 0;
        }
        return;
      case "wdata":
        this.writeBuf[this.dataIdx++] = b;
        if (this.dataIdx === BLOCK) {
          this.phase = "wcrc";
          this.crcIdx = 0;
        }
        return;
      case "wcrc":
        if (++this.crcIdx === 2) {
          // commit the block, answer: data accepted ($05), then not busy
          const end = this.byteAddr + BLOCK;
          if (end <= this.image.length) {
            this.image.set(this.writeBuf.subarray(0, BLOCK), this.byteAddr);
            this.dirty = true; // the ROM wrote the card (SAVE and friends)
          }
          this.resp.push(0x05, 0xff);
        }
        return;
      default:
        return; // rdata: master clocks $FFs, nothing to digest
    }
  }

  private dispatch(cmd: number, arg: number): void {
    switch (cmd) {
      case 0: // GO_IDLE: demote to the v1-style init path
        this.ready = false;
        this.resp.push(0x01);
        return;
      case 8: // SEND_IF_COND: R1 (idle) + the 4-byte arg echo
        this.resp.push(0x01, (arg >>> 24) & 0xff, (arg >>> 16) & 0xff, (arg >>> 8) & 0xff, arg & 0xff);
        return;
      case 55: // APP_CMD
        this.resp.push(this.ready ? 0x00 : 0x01);
        return;
      case 41: // ACMD41: HCS arg -> ready at once (an initialised card)
        if (arg & 0x40000000) this.ready = true;
        this.resp.push(this.ready ? 0x00 : 0x01);
        return;
      case 58: // READ_OCR: R3 = R1 + OCR; CCS set -> block addressing
        this.resp.push(this.ready ? 0x00 : 0x01, 0x40, 0xff, 0x80, 0x00);
        return;
      case 16: // SET_BLOCKLEN: accepted, fixed 512 in this model
        this.resp.push(this.ready ? 0x00 : 0x01);
        return;
      case 17: // READ_SINGLE_BLOCK: arg = LBA (block addressing)
        if (!this.ready) {
          this.resp.push(0x01);
          return;
        }
        this.byteAddr = arg * BLOCK;
        this.dataIdx = 0;
        this.phase = "rdata";
        this.resp.push(0x00, 0xfe); // R1, then the data token before the block
        return;
      case 24: // WRITE_SINGLE_BLOCK: arg = LBA
        if (!this.ready) {
          this.resp.push(0x01);
          return;
        }
        this.byteAddr = arg * BLOCK;
        this.phase = "wtoken";
        this.resp.push(0x00);
        return;
      default: // illegal command (R1 bit 6) -- the driver sees non-zero
        this.resp.push(0x40);
    }
  }
}
