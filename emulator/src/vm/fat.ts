/**
 * The JS FAT16/FAT32 layer over a raw card image (E3): what the sync5
 * endpoint needs to serve ls/get/put/rm/ren/mkdir/rmdir against the
 * emulated cards -- the same operations the kernel's Z80 driver performs
 * through the SPI model, but done directly on the image array (the page
 * OWNS the image; one writer at a time, like a real card where the dot
 * writes it behind the ROM's back).
 *
 * Conventions mirror the kernel driver (src/nextmt_m4.asm fat_init) and
 * tools/mksd16.py:
 *   - bare BPB at LBA 0 (the fixtures are superfloppy images; a real
 *     card dump with an MBR is NOT mounted -- partition 0 only, and
 *     only when its boot sector carries a bare BPB)
 *   - FAT16: fatsz16/rootent, the root dir is a fixed sector run
 *   - FAT32: fatsz32/rootclu, the root dir is a cluster chain; the
 *     FSInfo free count is refreshed after every mutation (the ROM
 *     only uses it as a hint -- it scans the FAT for allocs)
 *   - both FAT copies are written on every FAT mutation, exactly like
 *     the ROM's fat_set_entry (fatstart + fatsz) and a real card
 *   - 8.3 names only: matched case-insensitively (the ROM convention),
 *     stored with the caller's case preserved (so a put "121013.scr"
 *     keeps its lowercase .scr, which the scr_fetch tooling matches)
 *   - 512-byte sectors assumed (bps is checked, not converted)
 */

const SECT = 512;
const ATTR_LFN = 0x0f;
const ATTR_DIR = 0x10;
const ATTR_VOL = 0x08;
const EOC16 = 0xffff;
const EOC32 = 0x0fffffff;

export interface DirEntry {
  name: string;
  isDir: boolean;
  size: number;
  cluster: number;
  /** byte offset of the entry's first byte in the image */
  entryOff: number;
  /** true when this is the terminating $00 entry (list() never emits it) */
}

interface RawEntry {
  off: number;
  first: number;
  attr: number;
  cluster: number;
  size: number;
}

/** a directory location: the FAT16 fixed root, or a cluster chain */
interface DirLoc {
  root16: boolean;
  cluster: number; // first cluster of the chain (0 for the FAT16 root)
}

export class FatVolume {
  readonly image: Uint8Array;
  readonly fattype: 16 | 32;
  private readonly spc: number;
  private readonly fatstart: number;
  private readonly fatsz: number;
  private readonly datastart: number;
  private readonly rootdir: number; // FAT16: first root sector
  private readonly rootsec: number; // FAT16: root sector count
  private readonly rootclu: number; // FAT32
  private readonly fsinfo: number; // FAT32 FSInfo sector (0 = none)
  private readonly maxclu: number; // highest legal cluster number

  private constructor(image: Uint8Array, fattype: 16 | 32) {
    this.image = image;
    this.fattype = fattype;
    const u16 = (o: number) => (image[o]! | (image[o + 1]! << 8)) & 0xffff;
    const u32 = (o: number) =>
      ((image[o]! | (image[o + 1]! << 8) | (image[o + 2]! << 16)) >>> 0) +
      image[o + 3]! * 0x1000000;
    if (u16(11) !== SECT) throw new Error("FAT: bytes/sector != 512");
    this.spc = image[13]!;
    const rsvd = u16(14);
    const nfats = image[16]!;
    const rootent = u16(17);
    const totsec = u16(19) || u32(32);
    if (fattype === 16) {
      this.fatsz = u16(22);
      this.rootdir = rsvd + nfats * this.fatsz;
      this.rootsec = (rootent * 32) / SECT;
      this.datastart = this.rootdir + this.rootsec;
      this.rootclu = 0;
      this.fsinfo = 0;
    } else {
      this.fatsz = u32(36);
      this.rootclu = u32(44);
      this.fsinfo = u16(48);
      this.rootdir = 0;
      this.rootsec = 0;
      this.datastart = rsvd + nfats * this.fatsz;
    }
    this.fatstart = rsvd;
    this.maxclu = Math.floor((totsec - this.datastart) / this.spc) + 1;
  }

  /** mount the image's volume, or null when it is not a bare FAT */
  static open(image: Uint8Array): FatVolume | null {
    if (image.length < 1024) return null;
    if (image[510] !== 0x55 || image[511] !== 0xaa) return null;
    const u16 = (o: number) => (image[o]! | (image[o + 1]! << 8)) & 0xffff;
    const u32 = (o: number) =>
      ((image[o]! | (image[o + 1]! << 8) | (image[o + 2]! << 16)) >>> 0) +
      image[o + 3]! * 0x1000000;
    if (u16(11) !== SECT || image[13]! === 0) return null;
    if (u16(22) !== 0) return new FatVolume(image, 16); // fatsz16: FAT16
    if (u32(36) !== 0 && u16(17) === 0) return new FatVolume(image, 32);
    return null;
  }

  // ---- sector/FAT primitives ------------------------------------------------

  private rd(lba: number, off: number): number {
    return this.image[lba * SECT + off]!;
  }
  private wr(lba: number, off: number, b: number): void {
    this.image[lba * SECT + off] = b & 0xff;
  }

  private fatGet(n: number): number {
    const off = this.fatstart * SECT + (this.fattype === 16 ? 2 * n : 4 * n);
    if (this.fattype === 16) {
      return this.image[off]! | (this.image[off + 1]! << 8);
    }
    return (
      (((this.image[off]! |
        (this.image[off + 1]! << 8) |
        (this.image[off + 2]! << 16)) >>>
        0) +
        this.image[off + 3]! * 0x1000000) &
      0x0fffffff
    );
  }

  /** set the FAT entry in BOTH copies (the ROM's fat_set_entry shape) */
  private fatSet(n: number, val: number): void {
    const bytes =
      this.fattype === 16
        ? [val & 0xff, (val >> 8) & 0xff]
        : [val & 0xff, (val >> 8) & 0xff, (val >> 16) & 0xff, (val >> 24) & 0x0f];
    for (let copy = 0; copy < 2; copy++) {
      const base =
        (this.fatstart + copy * this.fatsz) * SECT +
        (this.fattype === 16 ? 2 * n : 4 * n);
      for (let i = 0; i < bytes.length; i++) this.image[base + i] = bytes[i]!;
    }
  }

  private isEoc(c: number): boolean {
    return this.fattype === 16 ? c >= 0xfff8 : c >= 0x0ffffff8;
  }

  /** the cluster chain starting at c (loop-guarded) */
  private chain(c: number): number[] {
    const out: number[] = [];
    while (c >= 2 && !this.isEoc(c) && out.length <= this.maxclu) {
      out.push(c);
      c = this.fatGet(c);
    }
    return out;
  }

  private cluLba(c: number): number {
    return this.datastart + (c - 2) * this.spc;
  }

  /** allocate n clusters (first-fit from 2), link them, return the head */
  private alloc(n: number): number {
    const free: number[] = [];
    for (let c = 2; c <= this.maxclu && free.length < n; c++) {
      if (this.fatGet(c) === 0) free.push(c);
    }
    if (free.length < n) return 0;
    for (let i = 0; i < free.length - 1; i++) this.fatSet(free[i]!, free[i + 1]!);
    this.fatSet(free[free.length - 1]!, this.fattype === 16 ? EOC16 : EOC32);
    return free[0]!;
  }

  private freeChain(c: number): void {
    for (const cl of this.chain(c)) this.fatSet(cl, 0);
  }

  /** zero a freshly allocated cluster (dirs must start empty) */
  private zeroCluster(c: number): void {
    const start = this.cluLba(c) * SECT;
    this.image.fill(0, start, start + this.spc * SECT);
  }

  /** refresh the FAT32 FSInfo free count (hint only; the ROM rescans) */
  private refreshFsinfo(): void {
    if (this.fattype !== 32 || this.fsinfo === 0) return;
    let free = 0;
    for (let c = 2; c <= this.maxclu; c++) if (this.fatGet(c) === 0) free++;
    const o = this.fsinfo * SECT + 488;
    this.image[o] = free & 0xff;
    this.image[o + 1] = (free >> 8) & 0xff;
    this.image[o + 2] = (free >> 16) & 0xff;
    this.image[o + 3] = (free >> 24) & 0xff;
  }

  // ---- names ----------------------------------------------------------------

  /** "NAME.EXT" -> the 11 raw bytes (case preserved), or null if not 8.3 */
  static to83(name: string): Uint8Array | null {
    if (name === "." || name === "..") {
      // the directory dot entries: dot-padded, no split
      const out = new Uint8Array(11).fill(0x20);
      for (let i = 0; i < name.length; i++) out[i] = name.charCodeAt(i);
      return out;
    }
    const dot = name.lastIndexOf(".");
    let base = dot > 0 ? name.slice(0, dot) : name;
    let ext = dot > 0 ? name.slice(dot + 1) : "";
    if (base.length === 0 || base.length > 8 || ext.length > 3) return null;
    if (base.includes(".") || ext.includes(".")) return null;
    const ok = (s: string) =>
      s === "" || /^[A-Za-z0-9$%'\-_@~!(){}^#&]+$/.test(s);
    if (!ok(base) || !ok(ext)) return null;
    base = base.padEnd(8, " ");
    ext = ext.padEnd(3, " ");
    const out = new Uint8Array(11);
    for (let i = 0; i < 11; i++) out[i] = (base + ext).charCodeAt(i);
    return out;
  }

  /** the 11 raw name bytes -> "NAME.EXT" (no dot when the ext is blank) */
  static from83(raw: number | undefined, img: Uint8Array, off: number): string {
    let s = "";
    for (let i = 0; i < 11; i++) {
      const c = img[off + i] ?? 0x20;
      s += String.fromCharCode(c === 0 ? 0x20 : c);
    }
    const base = s.slice(0, 8).trimEnd();
    const ext = s.slice(8).trimEnd();
    return ext ? base + "." + ext : base;
  }

  // ---- directory walking ------------------------------------------------------

  private root(): DirLoc {
    return { root16: this.fattype === 16, cluster: this.rootclu };
  }

  /** the sectors of a directory location, chain order */
  private dirSectors(loc: DirLoc): number[] {
    if (loc.root16) {
      const out: number[] = [];
      for (let s = 0; s < this.rootsec; s++) out.push(this.rootdir + s);
      return out;
    }
    const out: number[] = [];
    for (const c of this.chain(loc.cluster)) {
      for (let i = 0; i < this.spc; i++) out.push(this.cluLba(c) + i);
    }
    return out;
  }

  /** every live entry of a directory (skips LFN/volume/dot/blank/E5) */
  private rawEntries(loc: DirLoc): RawEntry[] {
    const out: RawEntry[] = [];
    for (const lba of this.dirSectors(loc)) {
      for (let e = 0; e < 16; e++) {
        const off = lba * SECT + e * 32;
        const first = this.image[off]!;
        if (first === 0x00 || first === 0xe5) continue;
        const attr = this.rd(lba, e * 32 + 11);
        if (attr & ATTR_LFN || attr & ATTR_VOL) continue;
        const name = FatVolume.from83(undefined, this.image, off);
        if (name === "." || name === "..") continue;
        const cluster =
          this.rd(lba, e * 32 + 26) | (this.rd(lba, e * 32 + 27) << 8);
        const hi =
          this.fattype === 32
            ? this.rd(lba, e * 32 + 20) | (this.rd(lba, e * 32 + 21) << 8)
            : 0;
        const size =
          this.rd(lba, e * 32 + 28) |
          (this.rd(lba, e * 32 + 29) << 8) |
          (this.rd(lba, e * 32 + 30) << 16) |
          (this.rd(lba, e * 32 + 31) << 24);
        out.push({
          off,
          first,
          attr,
          cluster: (cluster | (hi << 16)) >>> 0,
          size: size >>> 0,
        });
      }
    }
    return out;
  }

  /** resolve a "/a/b/c" path to a directory location, or null */
  private findDir(path: string): DirLoc | null {
    const parts = path.split("/").filter((p) => p !== "" && p !== ".");
    let loc = this.root();
    for (const part of parts) {
      const hit = this.rawEntries(loc).find(
        (e) =>
          FatVolume.from83(undefined, this.image, e.off).toLowerCase() ===
          part.toLowerCase(),
      );
      if (!hit || !(hit.attr & ATTR_DIR)) return null;
      loc = { root16: false, cluster: hit.cluster };
    }
    return loc;
  }

  /** resolve to an entry (file or dir); null when absent */
  private findEntry(path: string): { entry: RawEntry; name: string } | null {
    const parts = path.split("/").filter((p) => p !== "" && p !== ".");
    if (parts.length === 0) return null;
    const parent = this.findDir(parts.slice(0, -1).join("/"));
    if (!parent) return null;
    const name = parts[parts.length - 1]!;
    const hit = this.rawEntries(parent).find(
      (e) =>
        FatVolume.from83(undefined, this.image, e.off).toLowerCase() ===
        name.toLowerCase(),
    );
    return hit ? { entry: hit, name } : null;
  }

  // ---- public operations ------------------------------------------------------

  /** list a directory (null: no such directory) */
  list(path: string): DirEntry[] | null {
    const loc = this.findDir(path);
    if (!loc) return null;
    return this.rawEntries(loc).map((e) => ({
      name: FatVolume.from83(undefined, this.image, e.off),
      isDir: !!(e.attr & ATTR_DIR),
      size: e.size,
      cluster: e.cluster,
      entryOff: e.off,
    }));
  }

  /** read a file (null: missing, or it is a directory) */
  read(path: string): Uint8Array | null {
    const hit = this.findEntry(path);
    if (!hit || hit.entry.attr & ATTR_DIR) return null;
    const out = new Uint8Array(hit.entry.size);
    let written = 0;
    for (const c of this.chain(hit.entry.cluster)) {
      const base = this.cluLba(c) * SECT;
      const take = Math.min(this.spc * SECT, hit.entry.size - written);
      out.set(this.image.subarray(base, base + take), written);
      written += take;
      if (written >= hit.entry.size) break;
    }
    return out;
  }

  /** write a file (create or overwrite); false on any failure */
  write(path: string, data: Uint8Array): boolean {
    const parts = path.split("/").filter((p) => p !== "" && p !== ".");
    if (parts.length === 0) return false;
    const name83 = FatVolume.to83(parts[parts.length - 1]!);
    if (!name83) return false;
    const parent = this.findDir(parts.slice(0, -1).join("/"));
    if (!parent) return false;

    // overwrite: drop the old version first (its chain, then the entry)
    const existing = this.rawEntries(parent).find(
      (e) =>
        FatVolume.from83(undefined, this.image, e.off).toLowerCase() ===
        parts[parts.length - 1]!.toLowerCase(),
    );
    if (existing) {
      if (existing.attr & ATTR_DIR) return false;
      this.freeChain(existing.cluster);
      this.image[existing.off] = 0xe5;
    }

    // allocate the data chain and store the payload
    const need = Math.ceil(data.length / (this.spc * SECT));
    const head = data.length === 0 ? 0 : this.alloc(need);
    if (data.length > 0 && head === 0) {
      this.refreshFsinfo();
      return false; // disk full
    }
    let off = 0;
    for (const c of this.chain(head)) {
      const base = this.cluLba(c) * SECT;
      const take = Math.min(this.spc * SECT, data.length - off);
      this.image.set(data.subarray(off, off + take), base);
      off += take;
    }

    // the dirent: a free slot, or the chain grows (data dirs only)
    const slot = this.findSlot(parent);
    if (!slot) {
      this.freeChain(head);
      this.refreshFsinfo();
      return false;
    }
    this.makeEntry(slot, name83, 0x20, head, data.length);
    this.refreshFsinfo();
    return true;
  }

  /** remove a file (false: missing, or it is a directory) */
  removeFile(path: string): boolean {
    const hit = this.findEntry(path);
    if (!hit || hit.entry.attr & ATTR_DIR) return false;
    this.freeChain(hit.entry.cluster);
    this.image[hit.entry.off] = 0xe5;
    this.refreshFsinfo();
    return true;
  }

  /** create a directory (single level, esxDOS-style) */
  makeDir(path: string): boolean {
    const parts = path.split("/").filter((p) => p !== "" && p !== ".");
    if (parts.length === 0) return false;
    const name83 = FatVolume.to83(parts[parts.length - 1]!);
    if (!name83) return false;
    const parent = this.findDir(parts.slice(0, -1).join("/"));
    if (!parent) return false;
    const exists = this.rawEntries(parent).some(
      (e) =>
        FatVolume.from83(undefined, this.image, e.off).toLowerCase() ===
        parts[parts.length - 1]!.toLowerCase(),
    );
    if (exists) return false;

    const c = this.alloc(1);
    if (c === 0) return false;
    this.zeroCluster(c);
    // the dot entries: "." -> this cluster, ".." -> the parent's
    const dot = (off: number, nm: string, clu: number) => {
      const raw = FatVolume.to83(nm)!;
      for (let i = 0; i < 11; i++) this.image[off + i] = raw[i]!;
      this.image[off + 11] = ATTR_DIR;
      this.image[off + 26] = clu & 0xff;
      this.image[off + 27] = (clu >> 8) & 0xff;
      if (this.fattype === 32) {
        this.image[off + 20] = (clu >> 16) & 0xff;
        this.image[off + 21] = (clu >> 24) & 0xff;
      }
    };
    const base = this.cluLba(c) * SECT;
    dot(base, ".", c);
    dot(base + 32, "..", parent.root16 ? 0 : parent.cluster);

    const slot = this.findSlot(parent);
    if (!slot) {
      this.freeChain(c);
      this.refreshFsinfo();
      return false;
    }
    this.makeEntry(slot, name83, ATTR_DIR, c, 0);
    this.refreshFsinfo();
    return true;
  }

  /** remove an EMPTY directory */
  removeDir(path: string): boolean {
    const hit = this.findEntry(path);
    if (!hit || !(hit.entry.attr & ATTR_DIR)) return false;
    const loc: DirLoc = { root16: false, cluster: hit.entry.cluster };
    // only dot entries (and dead/LFN ones) may remain
    for (const lba of this.dirSectors(loc)) {
      for (let e = 0; e < 16; e++) {
        const off = lba * SECT + e * 32;
        const first = this.image[off]!;
        if (first === 0x00 || first === 0xe5) continue;
        if (first === 0x2e) continue; // '.' / '..'
        return false; // a live entry: not empty
      }
    }
    this.freeChain(hit.entry.cluster);
    this.image[hit.entry.off] = 0xe5;
    this.refreshFsinfo();
    return true;
  }

  /** rename, or move when the new path lives in another directory */
  rename(oldPath: string, newPath: string): boolean {
    const oldHit = this.findEntry(oldPath);
    if (!oldHit) return false;
    const parts = newPath.split("/").filter((p) => p !== "" && p !== ".");
    if (parts.length === 0) return false;
    const name83 = FatVolume.to83(parts[parts.length - 1]!);
    if (!name83) return false;
    const parent = this.findDir(parts.slice(0, -1).join("/"));
    if (!parent) return false;

    // target must not exist (or be the same entry)
    const newName = parts[parts.length - 1]!;
    const clash = this.rawEntries(parent).find(
      (e) =>
        e.off !== oldHit.entry.off &&
        FatVolume.from83(undefined, this.image, e.off).toLowerCase() ===
          newName.toLowerCase(),
    );
    if (clash) return false;

    const sameDir = this.dirSectors(parent).some(
      (lba) =>
        oldHit.entry.off >= lba * SECT &&
        oldHit.entry.off < (lba + 1) * SECT,
    );
    if (sameDir) {
      for (let i = 0; i < 11; i++) {
        this.image[oldHit.entry.off + i] = name83[i]!;
      }
      return true;
    }
    // move: a fresh entry in the target dir, then kill the old one
    const slot = this.findSlot(parent);
    if (!slot) return false;
    this.makeEntry(
      slot,
      name83,
      oldHit.entry.attr,
      oldHit.entry.cluster,
      oldHit.entry.size,
    );
    this.image[oldHit.entry.off] = 0xe5;
    return true;
  }

  /** what lives at a path: "file" | "dir" | null */
  stat(path: string): "file" | "dir" | null {
    const hit = this.findEntry(path);
    if (hit) return hit.entry.attr & ATTR_DIR ? "dir" : "file";
    return this.findDir(path) ? "dir" : null;
  }

  /** free space in 512-byte blocks (the 'free' verb's unit) */
  freeBlocks512(): number {
    let free = 0;
    for (let c = 2; c <= this.maxclu; c++) if (this.fatGet(c) === 0) free++;
    return free * this.spc;
  }

  /** recursive file/dir/byte count of a file or directory tree */
  treeStats(path: string): { files: number; dirs: number; bytes: number } | null {
    const st = this.stat(path);
    if (st === "file") {
      const hit = this.findEntry(path)!;
      return { files: 1, dirs: 0, bytes: hit.entry.size };
    }
    if (st !== "dir") return null;
    const walk = (p: string): { files: number; dirs: number; bytes: number } => {
      let files = 0, dirs = 0, bytes = 0;
      for (const e of this.list(p) ?? []) {
        if (e.isDir) {
          dirs++;
          const sub = walk(
            (p === "/" ? "" : p.replace(/\/+$/, "")) + "/" + e.name,
          );
          files += sub.files;
          dirs += sub.dirs;
          bytes += sub.bytes;
        } else {
          files++;
          bytes += e.size;
        }
      }
      return { files, dirs, bytes };
    };
    return walk(path === "" ? "/" : path);
  }

  // ---- dirent plumbing ---------------------------------------------------------

  /** a free dirent slot {off} -- extends a chain dir when none is free */
  private findSlot(loc: DirLoc): { off: number } | null {
    const sectors = this.dirSectors(loc);
    for (const lba of sectors) {
      for (let e = 0; e < 16; e++) {
        const off = lba * SECT + e * 32;
        const first = this.image[off]!;
        if (first === 0x00 || first === 0xe5) return { off };
      }
    }
    if (loc.root16) return null; // the FAT16 root is a fixed area
    // grow the chain by one zeroed cluster; its first entry is the slot
    const cls = this.chain(loc.cluster);
    if (cls.length === 0) return null;
    const last = cls[cls.length - 1]!;
    const c = this.alloc(1);
    if (c === 0) return null;
    this.zeroCluster(c);
    this.fatSet(last, c);
    this.fatSet(c, this.fattype === 16 ? EOC16 : EOC32);
    return { off: this.cluLba(c) * SECT };
  }

  private makeEntry(
    slot: { off: number },
    name83: Uint8Array,
    attr: number,
    cluster: number,
    size: number,
  ): void {
    const o = slot.off;
    for (let i = 0; i < 11; i++) this.image[o + i] = name83[i]!;
    this.image[o + 11] = attr;
    for (let i = 12; i < 26; i++) this.image[o + i] = 0;
    this.image[o + 26] = cluster & 0xff;
    this.image[o + 27] = (cluster >> 8) & 0xff;
    if (this.fattype === 32) {
      this.image[o + 20] = (cluster >> 16) & 0xff;
      this.image[o + 21] = (cluster >> 24) & 0xff;
    } else {
      this.image[o + 20] = 0;
      this.image[o + 21] = 0;
    }
    this.image[o + 28] = size & 0xff;
    this.image[o + 29] = (size >> 8) & 0xff;
    this.image[o + 30] = (size >> 16) & 0xff;
    this.image[o + 31] = (size >> 24) & 0xff;
  }
}

/** CRC-32 (the 'crc' verb's checksum; matches zlib.crc32) */
export function crc32(data: Uint8Array): number {
  let c = 0xffffffff;
  for (let i = 0; i < data.length; i++) {
    c ^= data[i]!;
    for (let k = 0; k < 8; k++) c = (c >>> 1) ^ (0xedb88320 & -(c & 1));
  }
  return (c ^ 0xffffffff) >>> 0;
}
