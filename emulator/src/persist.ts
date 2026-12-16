/**
 * Card-image persistence (E4, R4): the page OWNS the images, so card
 * content survives a page reload -- live bytes for session restore, the
 * as-loaded bytes as the "revert card" base.  IndexedDB is the store
 * (File System Access write-back is the "save to disk" button's job);
 * in headless/node this module is a feature-detected no-op, so the VM
 * core keeps no DOM dependency.
 *
 * Records: one per slot, two kinds -- "live" (current bytes, what a
 * reload restores) and "base" (the file bytes at pick time, what
 * "revert" restores) -- plus one "rom" record: the last successfully
 * loaded .nex, what the page auto-boots on reload.
 */

const DB_NAME = "nextmt-cards";
const STORE = "cards";

export interface StoredCard {
  name: string;
  bytes: Uint8Array;
}

let dbp: Promise<IDBDatabase> | null = null;

function open(): Promise<IDBDatabase> {
  if (!dbp) {
    dbp = new Promise((resolve, reject) => {
      const req = indexedDB.open(DB_NAME, 1);
      req.onupgradeneeded = () => {
        req.result.createObjectStore(STORE);
      };
      req.onsuccess = () => resolve(req.result);
      req.onerror = () => reject(req.error);
    });
  }
  return dbp!;
}

function tx(
  mode: IDBTransactionMode,
  run: (s: IDBObjectStore) => void,
): Promise<void> {
  return open().then(
    (db) =>
      new Promise((resolve, reject) => {
        const t = db.transaction(STORE, mode);
        run(t.objectStore(STORE));
        t.oncomplete = () => resolve();
        t.onerror = () => reject(t.error);
      }),
  );
}

function req<T>(r: IDBRequest<T>): Promise<T> {
  return new Promise((resolve, reject) => {
    r.onsuccess = () => resolve(r.result);
    r.onerror = () => reject(r.error);
  });
}

/** persist one record ("live" or "base") for a slot */
export async function saveCard(
  slot: number,
  kind: "live" | "base",
  name: string,
  bytes: Uint8Array,
): Promise<void> {
  if (typeof indexedDB === "undefined") return;
  await tx("readwrite", (s) =>
    s.put({ name, bytes: bytes.slice() }, `${kind}-${slot}`),
  );
}

/** fetch one record; null when the slot has none (or no IndexedDB) */
export async function loadCard(
  slot: number,
  kind: "live" | "base",
): Promise<StoredCard | null> {
  if (typeof indexedDB === "undefined") return null;
  const db = await open();
  const s = db.transaction(STORE).objectStore(STORE);
  const rec = (await req(s.get(`${kind}-${slot}`))) as StoredCard | undefined;
  return rec ? { name: rec.name, bytes: new Uint8Array(rec.bytes) } : null;
}

/** drop both records of a slot (eject) */
export async function clearCard(slot: number): Promise<void> {
  if (typeof indexedDB === "undefined") return;
  await tx("readwrite", (s) => {
    s.delete(`live-${slot}`);
    s.delete(`base-${slot}`);
  });
}

// ---- the last-used ROM (.nex) --------------------------------------------
//
// Same store, one record under the "rom" key: the page reloads it and
// the cards into a running machine without touching the file picker.

/** remember the last successfully loaded ROM */
export async function saveRom(name: string, bytes: Uint8Array): Promise<void> {
  if (typeof indexedDB === "undefined") return;
  await tx("readwrite", (s) =>
    s.put({ name, bytes: bytes.slice() }, "rom"),
  );
}

/** the last stored ROM, or null (also when there is no IndexedDB) */
export async function loadRom(): Promise<StoredCard | null> {
  if (typeof indexedDB === "undefined") return null;
  const db = await open();
  const s = db.transaction(STORE).objectStore(STORE);
  const rec = (await req(s.get("rom"))) as StoredCard | undefined;
  return rec ? { name: rec.name, bytes: new Uint8Array(rec.bytes) } : null;
}

/** is persistence available at all? (the UI hides its buttons if not) */
export function persistAvailable(): boolean {
  return typeof indexedDB !== "undefined";
}
