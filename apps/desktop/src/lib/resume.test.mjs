// Where listening stopped, kept for the next start: the rules (resume.ts) and what is written of it
// (resumeStore.ts). Android's ResumeRulesTest.kt, the Mac's ResumeTests.swift and Windows'
// ResumeTests.cs ask the same. Run: npm test
import assert from "node:assert/strict";
import test from "node:test";
import { shuffledOrder, straightOrder } from "./playOrder.ts";
import { dropGone, savedPlace, seekWaiting, spotToKeep, stillThere } from "./resume.ts";
import { PlaceStore } from "./resumeStore.ts";

const abc = ["/m/a.flac", "/m/b.flac", "/m/c.flac"];
const track = (path, more = {}) => ({ path, title: path, artist: null, album: null, year: null, cover: null, duration: 200, ...more });
const waitingAt = (path, position, duration = 200) => ({ position, track: track(path, { duration }) });

// ---- what is kept ----------------------------------------------------------------------------

test("an empty queue keeps nothing", () => {
  assert.equal(spotToKeep([], -1, {}), null);
  assert.equal(spotToKeep([], -1, { waiting: waitingAt("a", 12) }), null);
});

test("a loaded track is kept at its position", () => {
  assert.deepEqual(spotToKeep(abc, 2, { loaded: abc[2], position: 80.5, duration: 240 }), { index: 2, position: 80.5, duration: 240 });
  // Odd numbers are its start.
  assert.deepEqual(spotToKeep(abc, 0, { loaded: abc[0], position: NaN, duration: -1 }), { index: 0, position: 0, duration: 0 });
});

test("a place waited at stays the place, whatever the idle core says", () => {
  assert.deepEqual(spotToKeep(abc, 1, { waiting: waitingAt(abc[1], 33), position: 0, duration: 0 }), { index: 1, position: 33, duration: 200 });
  // (Of another queue, which is just being replaced: not this one's.)
  assert.deepEqual(spotToKeep(abc, 1, { waiting: waitingAt("/m/z.flac", 33) }), { index: 1, position: 0, duration: 0 });
});

test("a queue played to its end is kept from its first track", () => {
  const first = { index: 0, position: 0, duration: 0 };
  assert.deepEqual(spotToKeep(abc, 2, { loaded: abc[2], ended: true, position: 239.9, duration: 240 }), first);
  assert.deepEqual(spotToKeep(abc, 2, { ended: true }), first);
});

test("with nothing loaded, the entry Play would start, from its start", () => {
  assert.deepEqual(spotToKeep(abc, 1, { position: 50 }), { index: 1, position: 0, duration: 0 });
  // The playing entry taken out: the first, as Play would.
  assert.deepEqual(spotToKeep(abc, -1, {}), { index: 0, position: 0, duration: 0 });
  // A track that didn't start leaves the one before it loaded: its place isn't the new one's.
  assert.deepEqual(spotToKeep(abc, 1, { loaded: abc[0], position: 50, duration: 240 }), { index: 1, position: 0, duration: 0 });
});

// ---- reading it back -------------------------------------------------------------------------

const records = {
  queue: { paths: abc, straight: [2, 0, 1], nextPlace: 3, labels: { [abc[0]]: { title: "So What", artist: "Miles Davis" } }, savedAt: 1000 },
  place: { of: 1000, index: 1, position: 40, duration: 100, savedAt: 9000, title: "Adagio", artist: "Quartet", album: "Winter", year: "2021", cover: true },
  cover: "data:image/png;base64,AA",
};
const queueWith = (more) => ({ ...records, queue: { ...records.queue, ...more } });
const placeWith = (more) => ({ ...records, place: { ...records.place, ...more } });

test("what was kept is checked before it is shown", () => {
  const ok = savedPlace(records);
  assert.deepEqual(ok.queue, { paths: abc, straight: [2, 0, 1], nextPlace: 3, labels: records.queue.labels });
  assert.deepEqual([ok.index, ok.position], [1, 40]);
  assert.deepEqual(ok.track, { path: abc[1], title: "Adagio", artist: "Quartet", album: "Winter", year: "2021", cover: records.cover, duration: 100 });
  // Past the end of the queue, or no queue at all: nothing.
  assert.equal(savedPlace(placeWith({ index: 3 })), null);
  assert.equal(savedPlace(placeWith({ index: -1 })), null);
  assert.equal(savedPlace(queueWith({ paths: [] })), null);
  assert.equal(savedPlace({}), null);
  // An added order that doesn't fit the queue: the play order stands for it.
  const bent = savedPlace(queueWith({ straight: [0, 0, 1] })).queue;
  assert.deepEqual([bent.straight, bent.nextPlace], [[0, 1, 2], 3]);
  // A next place behind the places taken would hand one out twice.
  assert.equal(savedPlace(queueWith({ nextPlace: 1 })).queue.nextPlace, 3);
  // A position past the end, or no number: within the track, or its start.
  assert.equal(savedPlace(placeWith({ position: 400 })).position, 100);
  assert.equal(savedPlace(placeWith({ position: NaN })).position, 0);
  assert.equal(savedPlace(placeWith({ duration: Infinity })).track.duration, 0);
  // The cover belongs to another track; the track's name isn't known.
  assert.equal(savedPlace(placeWith({ cover: false })).track.cover, null);
  assert.equal(savedPlace(placeWith({ title: null })).track, null);
});

test("damaged records are nothing, and never an error", () => {
  for (const queue of [null, "x", 7, [], { paths: "a" }, { paths: [1, 2] }]) assert.equal(savedPlace({ ...records, queue }), null);
  for (const place of [null, "x", { index: 1 }, undefined]) assert.deepEqual([savedPlace({ ...records, place }).index, savedPlace({ ...records, place }).track], [0, null]);
  assert.deepEqual(savedPlace(queueWith({ labels: null })).queue.labels, {});
});

test("another queue's place leaves this one at its start", () => {
  const back = savedPlace(placeWith({ of: 999 }));
  assert.deepEqual([back.index, back.position, back.track], [0, 0, null]);
  assert.deepEqual(back.queue.paths, abc);
});

// ---- what is still there ---------------------------------------------------------------------

test("a file the library should list and doesn't is gone", () => {
  const there = stillThere(["/m", "/drive"], ["/m/skipped"], ["/m/a.flac", "/m/album.flac#cue:3-4", "/m/Album.zip/CD 1/01.flac"]);
  assert.ok(there("/m/a.flac"));
  assert.ok(!there("/m/b.flac"));
  // A CUE track by its file: the sheet may cut it elsewhere now.
  assert.ok(there("/m/album.flac#cue:3-9"));
  assert.ok(!there("/m/other.flac#cue:1-2"));
  // In an archive, and in one that is gone.
  assert.ok(there("/m/Album.zip/CD 1/01.flac"));
  assert.ok(!there("/m/Gone.zip/01.flac"));
  // What the library can't tell of: outside its folders, or in one it skips.
  assert.ok(there("/home/me/Downloads/new.flac"));
  assert.ok(there("/m2/x.flac"));
  assert.ok(there("/m/skipped/x.flac"));
  // Nothing at all found in a folder: its drive may not be there now.
  assert.ok(there("/drive/x.flac"));
  // Nor one that is mounted below a folder of the library's.
  assert.ok(there("/m/other drive/Album/x.flac"));
});

test("streaming and network tracks stay", () => {
  const there = stillThere(["/"], [], ["/a.flac"]);
  for (const p of ["qobuz:track:123", "http://192.168.1.10:9790/music/1.flac", "smb://nas/Music/01.flac"]) assert.ok(there(p), p);
});

test("entries that are gone go, and the waited one keeps its place", () => {
  const q = ["a", "b", "c", "d"];
  const all = dropGone(q, [0, 1, 2, 3], 2, () => true);
  assert.deepEqual(all, { paths: q, straight: [0, 1, 2, 3], index: 2, same: true });
  assert.deepEqual(dropGone(q, [0, 1, 2, 3], 2, (p) => p !== "a"), { paths: ["b", "c", "d"], straight: [1, 2, 3], index: 1, same: true });
});

test("the waited entry gone hands over to the next", () => {
  const q = ["a", "b", "c", "d"];
  const next = dropGone(q, [0, 1, 2, 3], 1, (p) => p !== "b" && p !== "c");
  assert.deepEqual([next.paths[next.index], next.same], ["d", false]);
  // Nothing after it left: the queue's first.
  const first = dropGone(q, [0, 1, 2, 3], 3, (p) => p !== "d");
  assert.deepEqual([first.index, first.same], [0, false]);
  // Nothing left at all: nothing to resume.
  assert.equal(dropGone(q, [0, 1, 2, 3], 1, () => false), null);
});

test("a shuffled queue keeps its way back after dropping", () => {
  const added = ["a", "b", "c", "d", "e"];
  const order = shuffledOrder(5, 0);
  const left = dropGone(order.map((i) => added[i]), order, 0, (p) => p !== "c");
  assert.deepEqual(straightOrder(left.straight).map((i) => left.paths[i]), ["a", "b", "d", "e"]);
});

test("seeking while waiting moves the place within the track", () => {
  const w = waitingAt("a", 80);
  assert.equal(seekWaiting(w, 30).position, 30);
  assert.equal(seekWaiting(w, 500).position, 200);
  assert.equal(seekWaiting(w, -3).position, 0);
  assert.equal(seekWaiting(w, NaN).position, 0);
  assert.equal(seekWaiting(w, 30).track, w.track);
  // Its length isn't known.
  assert.equal(seekWaiting(waitingAt("a", 80, 0), 500).position, 500);
});

// ---- what is written -------------------------------------------------------------------------

/** The web view's database as the store sees it; every write is noted. */
class Shelf {
  held = {};
  writes = [];
  clears = 0;
  full = false;
  unreadable = false;
  async read() {
    if (this.unreadable) throw new Error("UnknownError");
    return structuredClone(this.held);
  }
  async write(records) {
    if (this.full) throw new Error("QuotaExceededError");
    // (As the database takes them: nothing of Svelte's, no functions.)
    Object.assign(this.held, structuredClone(records));
    this.writes.push(Object.keys(records).sort());
  }
  async clear() {
    this.held = {};
    this.clears++;
  }
}
const queue = { paths: abc, straight: [0, 1, 2], nextPlace: 3, labels: { [abc[0]]: { title: "So What", artist: null } } };
const at = (index, position, more) => ({ queue, index, position, track: track(abc[index], { title: `t${index}`, ...more }) });
const kept = async (store, place) => (store.save(place), store.flushed());

test("nothing kept, nothing to resume", async () => {
  assert.equal(await new PlaceStore(new Shelf()).load(), null);
});

test("the queue is written once, then only the place in it", async () => {
  const shelf = new Shelf();
  const store = new PlaceStore(shelf);
  await kept(store, at(0, 12, { cover: "data:image/png;base64,AA" }));
  await kept(store, at(0, 22, { cover: "data:image/png;base64,AA" }));
  // The next track, of the same album.
  await kept(store, at(1, 0, { cover: "data:image/png;base64,AA" }));
  assert.deepEqual(shelf.writes, [["cover", "place", "queue"], ["place"], ["place"]]);
  assert.ok(JSON.stringify(shelf.held.place).length < 300);
  const back = await new PlaceStore(shelf).load();
  assert.deepEqual(back, { queue, index: 1, position: 0, track: { ...track(abc[1]), title: "t1", cover: "data:image/png;base64,AA" } });
  // The queue changed: written again. A track without a cover doesn't get the last one's.
  await kept(store, { ...at(1, 5), queue: { ...queue, paths: [...abc] } });
  assert.deepEqual(shelf.writes.at(-1), ["place", "queue"]);
  assert.equal((await new PlaceStore(shelf).load()).track.cover, null);
});

test("a cover that is only an address in the library is asked for again", async () => {
  const shelf = new Shelf();
  await kept(new PlaceStore(shelf), at(0, 12, { cover: "cover://localhost/a1" }));
  assert.ok(!("cover" in shelf.held));
  assert.equal((await new PlaceStore(shelf).load()).track.cover, null);
});

test("of saves asked for at once the last is what stays", async () => {
  const shelf = new Shelf();
  const store = new PlaceStore(shelf);
  for (let i = 0; i < 50; i++) store.save(at(0, i));
  await store.flushed();
  assert.equal((await store.load()).position, 49);
  assert.ok(shelf.writes.length <= 2, String(shelf.writes.length));
});

test("a queue cleared is forgotten", async () => {
  const shelf = new Shelf();
  const store = new PlaceStore(shelf);
  await kept(store, at(0, 12));
  await kept(store, null);
  await kept(store, null);
  assert.deepEqual([shelf.held, shelf.clears], [{}, 1]);
  assert.equal(await store.load(), null);
  // Queued again, it is written whole.
  await kept(store, at(0, 1));
  assert.deepEqual(shelf.writes.at(-1), ["place", "queue"]);
});

test("a write that failed is made up for by the next, whole", async () => {
  const shelf = new Shelf();
  const store = new PlaceStore(shelf);
  await kept(store, at(0, 12));
  shelf.full = true;
  await kept(store, { ...at(2, 1), queue: { ...queue } });
  // What was there before is still whole.
  assert.equal((await new PlaceStore(shelf).load()).position, 12);
  shelf.full = false;
  await kept(store, at(0, 32));
  assert.deepEqual(shelf.writes.at(-1), ["place", "queue"]);
  assert.equal((await new PlaceStore(shelf).load()).position, 32);
});

test("a place that couldn't be read isn't wiped by an empty queue", async () => {
  const shelf = new Shelf();
  await kept(new PlaceStore(shelf), at(0, 12));
  const store = new PlaceStore(shelf);
  shelf.unreadable = true;
  assert.equal(await store.load(), null);
  await kept(store, null);
  shelf.unreadable = false;
  assert.equal((await new PlaceStore(shelf).load()).position, 12);
});

test("two copies of the app: a place never lands in the other one's queue", async () => {
  const shelf = new Shelf();
  const [one, two] = [new PlaceStore(shelf), new PlaceStore(shelf)];
  await kept(one, at(2, 50));
  await new Promise((done) => setTimeout(done, 5));
  await kept(two, { queue: { ...queue, paths: ["/m/x.flac"], straight: [0] }, index: 0, position: 7, track: null });
  await kept(one, at(2, 60));
  const back = await new PlaceStore(shelf).load();
  assert.deepEqual([back.queue.paths, back.index, back.position, back.track], [["/m/x.flac"], 0, 0, null]);
});

test("a whole library in the queue", async () => {
  const paths = Array.from({ length: 120_000 }, (_, i) => `/home/me/Music/Artist ${i % 900}/Album ${i % 9000}/${i} Title.flac`);
  const shelf = new Shelf();
  const big = { paths, straight: paths.map((_, i) => i), nextPlace: paths.length, labels: {} };
  await kept(new PlaceStore(shelf), { queue: big, index: 100_000, position: 3, track: null });
  const back = await new PlaceStore(shelf).load();
  assert.deepEqual([back.queue.paths.length, back.queue.nextPlace, back.index], [120_000, 120_000, 100_000]);
  const there = stillThere(["/home/me/Music"], [], paths.slice(1));
  assert.equal(dropGone(paths, big.straight, 100_000, there).index, 99_999);
});
