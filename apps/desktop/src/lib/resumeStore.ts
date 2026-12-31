// Keeps the place listening stopped at (resume.ts) in the web view's database (IndexedDB), not in
// localStorage beside the settings. "Play" on a row of the Tracks tab puts the whole library in the
// queue, and 30,000 paths are megabytes: localStorage has room for about five, for everything (full,
// no setting could be saved either), is written on the page's own thread, and goes into a settings
// backup whole (uiBackup.ts), which takes one. The other apps keep the place in files of its own
// for the same reasons (resume.json, resume-position.json), and out of the backup too.
//
// Three records, written all together or not at all: `queue`, megabytes, only when the queue
// changes; `place`, some hundred bytes, at every save (each ten seconds while music plays); and
// `cover`, when the track's is another one than before. The cover is kept as the picture itself:
// the other apps read it from the file again, and a page can't.

import { savedPlace, type SavedPlace, type SavedQueue } from "./resume.ts";

/** Where the records are: the web view's database, or a test's own. */
export interface Shelf {
  /** Every record, by name. */
  read(): Promise<Record<string, unknown>>;
  /** Writes these records, all of them or none, and leaves the others as they are. */
  write(records: Record<string, unknown>): Promise<void>;
  clear(): Promise<void>;
}

export class PlaceStore {
  private readonly shelf: Shelf;
  /** What the shelf holds, as far as this start knows: the queue (the very object it was saved
   *  from), the time it was written, which its place names, and the cover. */
  private queue: SavedQueue | null = null;
  private stamp = 0;
  private cover: string | null = null;
  private holds = false;
  /** The save asked for last, not begun yet. */
  private next: { place: SavedPlace | null } | null = null;
  private writing: Promise<void> | null = null;

  constructor(shelf: Shelf) {
    this.shelf = shelf;
  }

  /** The place kept; null when there is none, or it can't be read. */
  async load(): Promise<SavedPlace | null> {
    try {
      const records = await this.shelf.read();
      this.holds = Object.keys(records).length > 0;
      return savedPlace(records);
    } catch {
      return null;
    }
  }

  /** Keeps `place` (null: nothing to resume), soon. Of saves asked for while one is being written
   *  only the last is. A queue is written again when it is another object than the last one. */
  save(place: SavedPlace | null) {
    this.next = { place };
    this.writing ??= this.writeAll();
  }

  /** Once every save asked for so far is written, or has failed. */
  async flushed(): Promise<void> {
    await this.writing;
  }

  private async writeAll() {
    while (this.next) {
      const { place } = this.next;
      this.next = null;
      try {
        await (place ? this.write(place) : this.forget());
      } catch {
        // (No room, say.) The next save writes everything again.
        this.queue = this.cover = null;
      }
    }
    this.writing = null;
  }

  private async write({ queue, index, position, track }: SavedPlace) {
    const now = Date.now();
    const whole = queue !== this.queue;
    const stamp = whole ? now : this.stamp;
    // (An address in the library is asked for again: an album's can change.)
    const cover = track?.cover?.startsWith("data:") ? track.cover : null;
    const records: Record<string, unknown> = {
      place: {
        of: stamp, index, position, savedAt: now, duration: track?.duration ?? 0,
        title: track?.title ?? null, artist: track?.artist ?? null, album: track?.album ?? null, year: track?.year ?? null, cover: cover !== null,
      },
    };
    if (whole) records.queue = { ...queue, savedAt: now };
    if (cover && cover !== this.cover) records.cover = cover;
    await this.shelf.write(records);
    this.queue = queue;
    this.stamp = stamp;
    this.cover = cover ?? this.cover;
    this.holds = true;
  }

  private async forget() {
    // (Nor when it couldn't be read: what may be there stays for a start that can.)
    if (!this.holds) return;
    await this.shelf.clear();
    this.queue = this.cover = null;
    this.holds = false;
  }
}

const STORE = "resume";

/** The web view's database, opened when it is first asked for. */
export function databaseShelf(name = "bitspring"): Shelf {
  let db: Promise<IDBDatabase> | null = null;
  const open = () =>
    (db ??= new Promise<IDBDatabase>((done, fail) => {
      const asked = indexedDB.open(name, 1);
      asked.onupgradeneeded = () => asked.result.createObjectStore(STORE);
      asked.onerror = () => fail(asked.error);
      asked.onsuccess = () => {
        // (The web view may close it by itself: opened again at the next call.)
        asked.result.onclose = () => (db = null);
        done(asked.result);
      };
    }).catch((e) => {
      db = null;
      throw e;
    }));
  /** Runs `work` in one transaction, and is done when that is on disk. */
  async function run<T>(mode: IDBTransactionMode, work: (store: IDBObjectStore) => T): Promise<T> {
    const tx = (await open()).transaction(STORE, mode);
    return new Promise((done, fail) => {
      tx.oncomplete = () => done(result);
      tx.onabort = () => fail(tx.error);
      let result: T;
      try {
        result = work(tx.objectStore(STORE));
      } catch (e) {
        // (A record it can't take: none of the others goes in either.)
        tx.abort();
        fail(e);
      }
    });
  }
  return {
    async read() {
      const [names, records] = await run("readonly", (s) => [s.getAllKeys(), s.getAll()] as const);
      return Object.fromEntries(names.result.map((n, i) => [String(n), records.result[i]]));
    },
    write: (records) =>
      run("readwrite", (s) => {
        for (const [name, record] of Object.entries(records)) s.put(record, name);
      }),
    clear: () => run("readwrite", (s) => void s.clear()),
  };
}
