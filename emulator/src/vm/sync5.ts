/**
 * The sync5 Next-side endpoint (E3): the emulator plays the role the
 * `.sync5 -listen` dot command plays on hardware, pinned byte-for-byte
 * by sync5-client/sync5core.py (the daemon's Session class -- hardware
 * ground truth for the protocol):
 *
 *   - frames: [2B big-endian total][payload][cs0][cs1][pktno],
 *     total = len(payload)+5, cs0 = XOR of payload, cs1 = running sum
 *     of cs0 across the payload
 *   - we dial in with the raw word "Listen", the daemon answers the
 *     framed "Listening"; then we poll with the raw word "Poll" and
 *     every poll is answered with exactly one framed command (or the
 *     framed idle word "I")
 *   - our reply blocks are each acknowledged with the framed "Ok";
 *     "Resend" means ship the last block again
 *   - a put ('P'+path): WE pull, with raw "Get" words; the daemon
 *     serves framed chunks (<= 512 bytes) until an empty one ends the
 *     file; a failure is reported as a framed "F"+reason block (the
 *     daemon's fail_block_payload shape: a normal frame works), which
 *     the daemon acks with "Ok"
 *   - 'Q' ("QX" = quit_app, same for us): we answer the raw "Bye", the
 *     daemon replies the framed "Later", and the session ends
 *
 * All verbs run against the card images through the JS FAT layer
 * (src/vm/fat.ts).  The transport is abstract (the page uses a
 * WebSocket through the local bridge; headless tests use pipes), and
 * the drive images are fetched per command, so the endpoint always
 * sees the current cards.  Drive letters: c = card 0, d = card 1
 * (the sync5 drive mapping; a path without a drive goes to c:, the
 * emulator's "current drive").
 */

import { FatVolume, crc32 } from "./fat.ts";

const ASCII = (s: string): Uint8Array => {
  const out = new Uint8Array(s.length);
  for (let i = 0; i < s.length; i++) out[i] = s.charCodeAt(i) & 0xff;
  return out;
};
const TEXT = (b: Uint8Array): string => {
  let s = "";
  for (const c of b) s += String.fromCharCode(c);
  return s;
};

/** wire framing per sync5core.py */
export function checksums(payload: Uint8Array): [number, number] {
  let c0 = 0;
  let c1 = 0;
  for (const b of payload) {
    c0 = (c0 ^ b) & 0xff;
    c1 = (c1 + c0) & 0xff;
  }
  return [c0, c1];
}

export function frame(payload: Uint8Array, pktno: number): Uint8Array {
  const [c0, c1] = checksums(payload);
  const out = new Uint8Array(payload.length + 5);
  const total = payload.length + 5;
  out[0] = (total >> 8) & 0xff;
  out[1] = total & 0xff;
  out.set(payload, 2);
  out[out.length - 3] = c0;
  out[out.length - 2] = c1;
  out[out.length - 1] = pktno & 0xff;
  return out;
}

/** what the endpoint talks over (a WebSocket, a pipe, a test duplex) */
export interface Sync5Wire {
  send(bytes: Uint8Array): void;
  close(): void;
}

interface Frame {
  payload: Uint8Array;
  pktno: number;
}

/** the drives the endpoint serves: "c" and "d", resolved per command */
export type DriveResolver = (letter: string) => FatVolume | null;

export interface Sync5Events {
  /** a one-line status change ("connected", "idle", "session ended: quit") */
  onStatus?(text: string): void;
  /** a mutating verb changed a drive's image (E4: persistence trigger) */
  onDriveWrite?(letter: string): void;
}

export class Sync5Endpoint {
  private readonly wire: Sync5Wire;
  private readonly getDrive: DriveResolver;
  private readonly events: Sync5Events;
  private readonly rbuf: Uint8Array[] = [];
  private rlen = 0;
  private waiter: ((f: Frame) => void) | null = null;
  private fail: ((err: Error) => void) | null = null;
  private running = false;

  constructor(wire: Sync5Wire, getDrive: DriveResolver, events: Sync5Events = {}) {
    this.wire = wire;
    this.getDrive = getDrive;
    this.events = events;
  }

  /** the host pushes incoming bytes (one WS message each) */
  feed(data: Uint8Array): void {
    this.rbuf.push(data);
    this.rlen += data.length;
    this.pump();
  }

  /** fatal link/protocol condition from the host */
  abort(err: Error): void {
    this.fail?.(err);
  }

  /** the session loop; resolves when it ends (quit/close/error) */
  async start(): Promise<void> {
    if (this.running) throw new Error("sync5: already running");
    this.running = true;
    try {
      this.raw(ASCII("Listen"));
      let f = await this.nextFrame(10_000);
      if (TEXT(f.payload) !== "Listening") {
        throw new Error(`sync5: expected Listening, got ${TEXT(f.payload)}`);
      }
      this.events.onStatus?.("connected");
      for (;;) {
        this.raw(ASCII("Poll"));
        f = await this.nextFrame(60_000);
        const op = String.fromCharCode(f.payload[0] ?? 0);
        if (op === "I") {
          // idle: back off briefly, then poll again (the real dot polls
          // flat out over a UART; localhost has no such speed limit)
          await sleep(15);
          continue;
        }
        if (op === "Q") {
          this.raw(ASCII("Bye"));
          await this.nextFrame(10_000).catch(() => null); // "Later" (or close)
          this.events.onStatus?.("session ended: quit");
          this.wire.close();
          return;
        }
        await this.command(op, f.payload.subarray(1));
      }
    } finally {
      this.running = false;
    }
  }

  // ---- transport plumbing ----------------------------------------------------

  private raw(bytes: Uint8Array): void {
    this.wire.send(bytes);
  }

  private pump(): void {
    for (;;) {
      // need 2 header bytes
      if (this.rlen < 2) return;
      let total = -1;
      let hdrBytes = 0;
      for (const chunk of this.rbuf) {
        for (const b of chunk) {
          if (hdrBytes === 0) total = b << 8;
          else if (hdrBytes === 1) {
            total |= b;
            hdrBytes++;
            break;
          }
          hdrBytes++;
        }
        if (hdrBytes === 2) break;
      }
      if (hdrBytes < 2) return;
      if (total < 5 || total > 4096) {
        this.fail?.(new Error(`sync5: bad frame total ${total}`));
        return;
      }
      if (this.rlen < total) return; // wait for the whole frame
      // flatten enough of the buffer to slice the frame out
      const flat = this.flatten(total);
      const payload = flat.slice(2, total - 3);
      const [c0, c1] = checksums(payload);
      if (
        flat[total - 3] !== c0 ||
        flat[total - 2] !== c1
      ) {
        this.fail?.(new Error("sync5: frame checksum mismatch"));
        return;
      }
      this.consume(total);
      const fr: Frame = { payload, pktno: flat[total - 1]! };
      const w = this.waiter;
      this.waiter = null;
      if (w) w(fr);
      else {
        this.fail?.(new Error("sync5: unsolicited frame"));
        return;
      }
    }
  }

  /** flatten the buffered bytes (up to n) into one array */
  private flatten(n: number): Uint8Array {
    const out = new Uint8Array(Math.min(n, this.rlen));
    let o = 0;
    for (const chunk of this.rbuf) {
      const take = Math.min(chunk.length, out.length - o);
      out.set(take === chunk.length ? chunk : chunk.subarray(0, take), o);
      o += take;
      if (o >= out.length) break;
    }
    return out;
  }

  private consume(n: number): void {
    let left = n;
    while (left > 0 && this.rbuf.length > 0) {
      const chunk = this.rbuf[0]!;
      if (chunk.length <= left) {
        this.rbuf.shift();
        this.rlen -= chunk.length;
        left -= chunk.length;
      } else {
        this.rbuf[0] = chunk.subarray(left);
        this.rlen -= left;
        left = 0;
      }
    }
  }

  private nextFrame(timeoutMs: number): Promise<Frame> {
    if (this.waiter) throw new Error("sync5: double frame wait");
    return new Promise<Frame>((resolve, reject) => {
      const t = setTimeout(() => {
        this.waiter = null;
        this.fail = null;
        reject(new Error("sync5: frame timeout"));
      }, timeoutMs);
      this.fail = (err) => {
        clearTimeout(t);
        this.waiter = null;
        this.fail = null;
        reject(err);
      };
      this.waiter = (f) => {
        clearTimeout(t);
        this.fail = null;
        resolve(f);
      };
      // maybe a full frame is already buffered
      setTimeout(() => this.pump(), 0);
    });
  }

  /** send one reply block and await the framed "Ok" ack */
  private async block(payload: Uint8Array, pktno: number): Promise<void> {
    this.raw(frame(payload, pktno));
    for (;;) {
      const ack = await this.nextFrame(30_000);
      const text = TEXT(ack.payload);
      if (text === "Ok") return;
      if (text === "Resend") {
        this.raw(frame(payload, pktno));
        continue;
      }
      throw new Error(`sync5: unexpected ack ${JSON.stringify(text)}`);
    }
  }

  // ---- command dispatch ---------------------------------------------------------

  private async command(op: string, arg: Uint8Array): Promise<void> {
    switch (op) {
      case "L":
        await this.cmdLs(arg);
        return;
      case "G":
        await this.cmdGet(arg);
        return;
      case "P":
        await this.cmdPut(arg);
        return;
      case "M": // mkdir
      case "R": // rmdir
      case "X": { // rm
        const path = TEXT(arg);
        const vol = this.volume(path);
        const rel = this.remainder(path);
        let ok = false;
        if (op === "M") ok = !!vol && vol.makeDir(rel);
        else if (op === "R") ok = !!vol && vol.removeDir(rel);
        else ok = !!vol && vol.removeFile(rel);
        if (ok && vol) this.touched(path);
        await this.block(ASCII(ok ? "O" : "F"), 0);
        return;
      }
      case "V": { // ren old\0new
        const [oldP, newP] = TEXT(arg).split("\0", 2);
        const vOld = this.volume(oldP ?? "");
        const vNew = this.volume(newP ?? "");
        const ok =
          !!vOld && !!vNew && vOld === vNew &&
          vOld.rename(this.remainder(oldP ?? ""), this.remainder(newP ?? ""));
        if (ok) this.touched(oldP ?? "");
        await this.block(ASCII(ok ? "O" : "F"), 0);
        return;
      }
      case "C":
        await this.cmdRcpy(arg);
        return;
      case "S": { // fsize
        const vol = this.volume(TEXT(arg));
        const st = vol?.treeStats(this.remainder(TEXT(arg)));
        if (!st) {
          await this.block(ASCII("F"), 0);
          return;
        }
        const p = new Uint8Array(17);
        p[0] = 0x4f; // 'O'
        p.set(le32(st.files), 1);
        p.set(le32(st.dirs), 5);
        p.set(le32(st.bytes % 0x100000000), 9);
        p.set(le32(Math.floor(st.bytes / 0x100000000)), 13);
        await this.block(p, 0);
        return;
      }
      case "K": { // crc
        const vol = this.volume(TEXT(arg));
        const data = vol?.read(this.remainder(TEXT(arg)));
        if (!data) {
          await this.block(ASCII("F"), 0);
          return;
        }
        const hex = crc32(data).toString(16).toUpperCase().padStart(8, "0");
        await this.block(ASCII("O" + hex), 0);
        return;
      }
      case "W": { // drives
        const letters = ["c", "d"].filter((l) => this.getDrive(l) !== null);
        if (letters.length === 0) {
          await this.block(ASCII("F"), 0);
          return;
        }
        await this.block(ASCII("O" + letters[0]! + letters.join("")), 0);
        return;
      }
      case "Z": { // free (the daemon uppercases the drive letter)
        const drv = TEXT(arg).trim().replace(":", "").toLowerCase();
        const vol = drv === "" ? this.currentVolume() : this.getDrive(drv);
        if (!vol) {
          await this.block(ASCII("F"), 0);
          return;
        }
        const p = new Uint8Array(5);
        p[0] = 0x4f;
        p.set(le32(vol.freeBlocks512()), 1);
        await this.block(p, 0);
        return;
      }
      case "Y": // version: 'O' + type + NUL + number
        await this.block(ASCII("ONEXTMT-EMU\x00E3"), 0);
        return;
      default:
        // unknown opcode: the old-dot self-heal answer, keep the session
        await this.block(ASCII("I"), 0);
        return;
    }
  }

  // ---- verbs ----------------------------------------------------------------

  private async cmdLs(arg: Uint8Array): Promise<void> {
    const path = TEXT(arg);
    const vol = this.volume(path);
    const entries = vol?.list(this.remainder(path));
    if (!entries) {
      await this.block(ASCII("F"), 0); // handler stops on 'F'
      return;
    }
    // pack entries: flags(1) size(4 LE) namelen(1) name, ~512 per block
    let pkt = 0;
    let payload: number[] = [];
    const flush = async (end: boolean) => {
      if (payload.length > 0) {
        const bytes = new Uint8Array([0x44, ...payload]); // 'D' + entries
        await this.block(bytes, pkt);
        pkt = (pkt + 1) & 0xff;
        payload = [];
      }
      if (end) {
        await this.block(ASCII("E"), pkt);
        pkt = (pkt + 1) & 0xff;
      }
    };
    for (const e of entries) {
      const nm = ASCII(e.name);
      const item = [e.isDir ? 1 : 0, ...le32(e.size), nm.length, ...nm];
      if (payload.length + item.length > 500) await flush(false);
      payload.push(...item);
    }
    await flush(true);
  }

  private async cmdGet(arg: Uint8Array): Promise<void> {
    const path = TEXT(arg);
    const vol = this.volume(path);
    const rel = this.remainder(path);
    const files: { name: string; data: Uint8Array }[] = [];
    const st = vol?.stat(rel);
    if (st === "file") {
      const name = rel.split("/").filter(Boolean).pop()!;
      files.push({ name, data: vol!.read(rel)! });
    } else if (st === "dir" && vol) {
      const walk = (p: string) => {
        for (const e of vol.list(p) ?? []) {
          const child = (p === "/" ? "" : p.replace(/\/+$/, "")) + "/" + e.name;
          if (e.isDir) walk(child);
          else files.push({ name: e.name, data: vol.read(child)! });
        }
      };
      walk(rel);
    }
    if (files.length === 0) {
      await this.block(ASCII("F"), 0); // no such file / empty dir
      return;
    }
    let pkt = 0;
    for (const f of files) {
      // 'N': the daemon reads namelen at [5], name at [6:]
      const nm = ASCII(f.name);
      const head = new Uint8Array(6 + nm.length);
      head[0] = 0x4e; // 'N'
      head.set(le32(f.data.length), 1);
      head[5] = nm.length;
      head.set(nm, 6);
      await this.block(head, pkt);
      pkt = (pkt + 1) & 0xff;
      for (let o = 0; o < f.data.length; o += 511) {
        const chunk = f.data.subarray(o, Math.min(o + 511, f.data.length));
        const p = new Uint8Array(chunk.length + 1);
        p[0] = 0x44; // 'D'
        p.set(chunk, 1);
        await this.block(p, pkt);
        pkt = (pkt + 1) & 0xff;
      }
      await this.block(ASCII("E"), pkt); // end of this file
      pkt = (pkt + 1) & 0xff;
    }
    await this.block(ASCII("B"), pkt); // end of the stream
  }

  private async cmdPut(arg: Uint8Array): Promise<void> {
    const path = TEXT(arg);
    const vol = this.volume(path);
    const rel = this.remainder(path);
    const chunks: Uint8Array[] = [];
    let expect = 0;
    for (;;) {
      this.raw(ASCII("Get"));
      const f = await this.nextFrame(60_000);
      if (f.pktno !== expect) {
        // the daemon's Retry path resends with pktno-1; anything else
        // is a desync we cannot recover from
        if (f.pktno === ((expect - 1) & 0xff) && chunks.length > 0) continue;
        await this.failPut(path, "sequence error");
        return;
      }
      if (f.payload.length === 0) break; // EOF
      chunks.push(f.payload);
      expect = (expect + 1) & 0xff;
    }
    let size = 0;
    for (const c of chunks) size += c.length;
    const data = new Uint8Array(size);
    let o = 0;
    for (const c of chunks) {
      data.set(c, o);
      o += c.length;
    }
    if (!vol || !vol.write(rel, data)) {
      await this.failPut(path, "write failed (no card, no space, bad name)");
      return;
    }
    this.touched(path);
    // success: back to the poll loop (the daemon reported the put done
    // when it served the empty chunk answering our final "Get")
  }

  private async failPut(path: string, why: string): Promise<void> {
    // the fail_block_payload shape: a frame whose payload is 'F'+reason;
    // the daemon acks it with a framed "Ok" before we poll again
    await this.block(ASCII("F" + why), 0).catch(() => {});
    void path;
  }

  private async cmdRcpy(arg: Uint8Array): Promise<void> {
    const [srcP, dstP] = TEXT(arg).split("\0", 2);
    const vSrc = this.volume(srcP ?? "");
    const vDst = this.volume(dstP ?? "");
    const relS = this.remainder(srcP ?? "");
    const relD = this.remainder(dstP ?? "");
    const st = vSrc?.stat(relS);
    if (!vSrc || !vDst || !st) {
      await this.block(ASCII("F"), 0);
      return;
    }
    // a tree copy: every file under src goes to the same subpath under dst
    const files: { rel: string; data: Uint8Array }[] = [];
    if (st === "file") {
      files.push({ rel: "", data: vSrc.read(relS)! });
    } else {
      const walk = (p: string) => {
        for (const e of vSrc.list(p) ?? []) {
          const child = (p === "/" ? "" : p.replace(/\/+$/, "")) + "/" + e.name;
          if (e.isDir) walk(child);
          else files.push({ rel: child.slice(relS.replace(/\/+$/, "").length), data: vSrc.read(child)! });
        }
      };
      walk(relS);
    }
    let ok = true;
    let pkt = 0;
    for (const f of files) {
      const target = f.rel === "" ? relD : relD.replace(/\/+$/, "") + f.rel;
      if (!vDst.write(target, f.data)) ok = false;
      else {
        this.touched(dstP ?? "");
        const p = new Uint8Array(1 + f.rel.length);
        p[0] = 0x44; // 'D' + a nonempty tail = one copied file
        p.set(ASCII(f.rel || f.data.length.toString()), 1);
        await this.block(p, pkt);
        pkt = (pkt + 1) & 0xff;
      }
    }
    await this.block(ASCII(ok ? "O" : "F"), pkt);
  }

  // ---- drive/path plumbing ------------------------------------------------------

  /** notify the host that this path's drive image changed */
  private touched(path: string): void {
    const letter =
      path.length >= 2 && path[1] === ":"
        ? path[0]!.toLowerCase()
        : "c";
    this.events.onDriveWrite?.(letter);
  }

  /** "d:/NAME" -> the volume, or the current drive when unqualified */
  private volume(path: string): FatVolume | null {
    if (path.length >= 2 && path[1] === ":") return this.getDrive(path[0]!.toLowerCase());
    return this.currentVolume();
  }

  /** strip an optional "d:" prefix; keep the leading "/" semantics */
  private remainder(path: string): string {
    if (path.length >= 2 && path[1] === ":") path = path.slice(2);
    return path.startsWith("/") ? path : "/" + path;
  }

  private currentVolume(): FatVolume | null {
    return this.getDrive("c") ?? this.getDrive("d");
  }
}

const sleep = (ms: number): Promise<void> =>
  new Promise((r) => setTimeout(r, ms));

function le32(n: number): Uint8Array {
  const out = new Uint8Array(4);
  out[0] = n & 0xff;
  out[1] = (n >>> 8) & 0xff;
  out[2] = (n >>> 16) & 0xff;
  out[3] = (n >>> 24) & 0xff;
  return out;
}
