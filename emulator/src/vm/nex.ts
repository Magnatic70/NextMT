/**
 * NEX V1.2 loader -- parses exactly what build.sh validates (R44) and what
 * tools/nexsim.py boots with: magic, RAM-required byte, SP/PC, the 16K
 * bank-present table at offset 18, core version, entry bank, and the bank
 * payloads in canonical order 5,2,0,1,3,4,6,7,...  Loading-screen and
 * palette sections are rejected (our nexes never carry them).
 */

export interface NexImage {
  banks: (Uint8Array | undefined)[]; // index = 16K bank number
  /** bank numbers in canonical FILE order (the handover mapping source) */
  fileBanks: number[];
  sp: number;
  pc: number;
  entryBank: number;
  ramReq: number;
}

const BANK_ORDER: number[] = [5, 2, 0, 1, 3, 4];
for (let b = 6; b < 112; b++) BANK_ORDER.push(b);

export function loadNex(data: Uint8Array): NexImage {
  const s = (i: number) => String.fromCharCode(...data.subarray(i, i + 4));
  if (data.length < 512 || s(0) !== "Next") {
    throw new Error("not a NEX file: bad magic");
  }
  if (s(4) !== "V1.2") {
    throw new Error("unexpected NEX version (want V1.2)");
  }
  const ramReq = data[8]!;
  if (ramReq !== 0) {
    throw new Error(`RAM-required byte ${ramReq} != 0 (768K model expected)`);
  }
  if (data[10] !== 0) {
    throw new Error("unexpected loading-screen flags (screen sections unsupported)");
  }
  const sp = data[12]! | (data[13]! << 8);
  const pc = data[14]! | (data[15]! << 8);
  if (data[135] !== 3 || data[136] !== 1 || data[137] !== 5) {
    throw new Error("core version != 3.01.05");
  }
  const entryBank = data[139]!;
  if (entryBank >= 112) throw new Error(`entry bank ${entryBank} out of range`);

  const banks: (Uint8Array | undefined)[] = new Array(112).fill(undefined);
  const fileBanks: number[] = [];
  let off = 512;
  for (const b of BANK_ORDER) {
    if (data[18 + b]) {
      if (off + 16384 > data.length) {
        throw new Error(`bank ${b} payload truncated`);
      }
      banks[b] = data.slice(off, off + 16384);
      fileBanks.push(b);
      off += 16384;
    }
  }
  if (off !== data.length) {
    throw new Error(`trailing data unparsed: file ${data.length}, consumed ${off}`);
  }
  return { banks, fileBanks, sp, pc, entryBank, ramReq };
}
