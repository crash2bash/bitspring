// The Folders section's and the network's track orders (folderSort.ts), as the Android app's
// FolderSortTest (4PDA: "sort the tracks of a folder"). Run: npm test
import assert from "node:assert/strict";
import test from "node:test";
import { FOLDER_SORTS, NET_SORTS, folderSortLabel, folderSortOf, sortFolderTracks, sortNetTracks } from "./folderSort.ts";
import { FolderTree } from "./folderTree.ts";

// As the app's own: case doesn't count, runs of digits compare as numbers.
const compare = new Intl.Collator("en", { numeric: true, sensitivity: "base" }).compare;

/** A library track in the folder /m. */
function t(file, title, { n = null, disc = null, artist = null, album = null, year = null, secs = 200, bits = 16, rate = 44100 } = {}) {
  return {
    path: `/m/${file}`, title, artist, albumArtist: null, album, genre: null, year, trackNumber: n, discNumber: disc,
    duration: secs, sampleRate: rate, bits, channels: 2, format: "FLAC", lossless: true, hasCover: false, size: 0, mtime: 0,
    albumId: album ?? "", hiRes: false, tagsEditable: true,
  };
}

// A folder as its files are named: the names don't follow the tags.
const folder = [
  t("a.flac", "Zebra", { n: 3, artist: "Beta", album: "Two", year: "2001", secs: 100 }),
  t("b.flac", "apple", { n: 1, artist: "alpha", album: "One", year: "1999", secs: 300, bits: 24, rate: 96000 }),
  t("c.flac", "Mango", { n: 2, artist: "Gamma", album: "One", year: "2010", secs: 200 }),
];

const titles = (sort, tracks = folder) => sortFolderTracks(tracks, sort, compare).map((x) => x.title);

test("name keeps the folder's own order", () => {
  // (The Folders section's files by name, a media server's own order: as they came.)
  assert.equal(sortFolderTracks(folder, "name", compare), folder);
  assert.equal(folderSortOf(null), "name");
  assert.equal(folderSortOf("gone"), "name");
  assert.equal(folderSortOf("year"), "year");
});

test("text and numbers from the first", () => {
  assert.deepEqual(titles("number"), ["apple", "Mango", "Zebra"]);
  assert.deepEqual(titles("title"), ["apple", "Mango", "Zebra"]);
  assert.deepEqual(titles("artist"), ["apple", "Zebra", "Mango"]);
  assert.deepEqual(titles("year"), ["apple", "Zebra", "Mango"]);
  // Album ties in album order: disc, then track number.
  assert.deepEqual(titles("album"), ["apple", "Mango", "Zebra"]);
  // (The folder itself stays as it was.)
  assert.deepEqual(folder.map((x) => x.title), ["Zebra", "apple", "Mango"]);
});

test("length and quality from the largest", () => {
  assert.deepEqual(titles("duration"), ["apple", "Mango", "Zebra"]);
  assert.equal(titles("format")[0], "apple");
});

test("the album's artist before the track's", () => {
  const guests = [t("1.flac", "duet", { artist: "Zed" }), t("2.flac", "solo", { artist: "Mid" })];
  guests[0].albumArtist = "Ann";
  assert.deepEqual(titles("artist", guests), ["duet", "solo"]);
});

test("discs before track numbers, and untagged last", () => {
  const discs = [
    t("1.flac", "d2t1", { n: 1, disc: 2, album: "X" }),
    t("2.flac", "d1t2", { n: 2, disc: 1, album: "X" }),
    t("3.flac", "d1t1", { n: 1, disc: 1, album: "X" }),
  ];
  assert.deepEqual(titles("number", discs), ["d1t1", "d1t2", "d2t1"]);
  assert.deepEqual(titles("album", discs), ["d1t1", "d1t2", "d2t1"]);
  // A track without a number stays where the folder had it, after the numbered ones.
  const loose = [t("0.flac", "intro", { disc: 2 }), t("1.flac", "two", { n: 2 }), t("2.flac", "one", { n: 1 }), t("3.flac", "outro")];
  assert.deepEqual(titles("number", loose), ["one", "two", "intro", "outro"]);

  const someUntagged = [t("1.flac", "no year"), t("2.flac", "old", { year: "1970" }), t("3.flac", "new", { year: "2020" })];
  assert.deepEqual(titles("year", someUntagged), ["old", "new", "no year"]);
});

test("a media server's tracks by their tags", () => {
  const e = (id, title, { n = null, year = null } = {}) => ({ kind: "track", id: `http://nas/${id}`, title, trackNumber: n, year });
  // A server's "Recently added": its own order until another is chosen.
  const listed = [e("3", "c", { n: 3, year: 2020 }), e("1", "a", { n: 1 }), e("2", "b", { n: 2, year: 1990 })];
  assert.equal(sortNetTracks(listed, "name", compare), listed);
  assert.deepEqual(sortNetTracks(listed, "number", compare).map((x) => x.title), ["a", "b", "c"]);
  // The entries themselves come back (what Play and the queue take), untagged last.
  const byYear = sortNetTracks(listed, "year", compare);
  assert.deepEqual(byYear.map((x) => x.id), ["http://nas/2", "http://nas/3", "http://nas/1"]);
  assert.equal(byYear[0], listed[2]);
  // Two entries with the same tags stay apart.
  const twins = [e("x", "same"), e("y", "same")];
  assert.deepEqual(new Set(sortNetTracks(twins, "title", compare).map((x) => x.id)), new Set(["http://nas/x", "http://nas/y"]));
});

test("the network has no order by quality or by when added", () => {
  // (A media server's entries carry "FLAC" or "MP3", no bits or rate to order by, and no file time.)
  assert.ok(!NET_SORTS.includes("format"));
  assert.ok(!NET_SORTS.includes("added"));
  assert.equal(NET_SORTS.length, FOLDER_SORTS.length - 2);
  assert.equal(NET_SORTS[0], "name");
  // (And should one be kept for it: the server's own order.)
  const listed = [{ kind: "track", id: "http://nas/1", title: "a" }, { kind: "track", id: "http://nas/2", title: "b" }];
  assert.equal(sortNetTracks(listed, "added", compare), listed);
});

test("added puts the newest files first", () => {
  // 4PDA (KoltsOFF_KF): "by date added, the latest first". Same time: the folder's own order.
  const files = [
    { ...t("a.flac", "old"), mtime: 100 },
    { ...t("b.flac", "newest"), mtime: 300 },
    { ...t("c.flac", "same 1"), mtime: 200 },
    { ...t("d.flac", "same 2"), mtime: 200 },
  ];
  assert.deepEqual(titles("added", files), ["newest", "same 1", "same 2", "old"]);
  assert.equal(folderSortOf("added"), "added");
  // Its label is the albums' "recently added"; the others the Tracks list's.
  assert.equal(folderSortLabel("added"), "lib.sort.added");
  assert.equal(folderSortLabel("year"), "lib.trackSort.year");
  assert.equal(folderSortLabel("name"), "lib.trackSort.name");
  assert.equal(folderSortLabel("name", "lib.trackSort.server"), "lib.trackSort.server");
});

test("play all: each folder's own tracks in the order chosen, the subfolders as shown", () => {
  const track = (path, title, n) => ({ ...t("x", title, { n }), path });
  const tree = FolderTree.build(
    [track("/m/B/1.flac", "b-two", 2), track("/m/B/2.flac", "b-one", 1), track("/m/A/9.flac", "a-only", 1), track("/m/z.flac", "top-z", 1), track("/m/y.flac", "top-y", 2)],
    ["/m"],
    compare,
    () => false,
  );
  const top = tree.start;
  assert.deepEqual(top.allTracks().map((x) => x.title), ["a-only", "b-two", "b-one", "top-y", "top-z"]);
  assert.deepEqual(
    top.allTracks((ts) => sortFolderTracks(ts, "number", compare)).map((x) => x.title),
    ["a-only", "b-one", "b-two", "top-z", "top-y"],
  );
});
