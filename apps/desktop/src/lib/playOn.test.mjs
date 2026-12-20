// Folders played through (playOn.ts, FolderTree.after), as the Android app's PlayOnTest. Run: npm test
import assert from "node:assert/strict";
import test from "node:test";
import { libraryFolderTree } from "./folderTree.ts";
import { playOnAfter, playsOn } from "./playOn.ts";

const compare = new Intl.Collator("en", { numeric: true, sensitivity: "base" }).compare;

const M = "/home/me/Music";
const CARD = "/media/card/Music";

const t = (path, { n = null, hiRes = false } = {}) => ({
  path, title: path.slice(path.lastIndexOf("/") + 1), artist: null, albumArtist: null, album: "a", genre: null, year: null,
  trackNumber: n, discNumber: null, duration: 100, sampleRate: 44100, bits: 16, channels: 2, format: "FLAC", lossless: true,
  hasCover: false, size: 0, mtime: 0, albumId: "a", hiRes, tagsEditable: true,
});

// Music/
//   Artist/
//     1 First/      a.flac b.flac
//     2 Second/     a.flac
//       Bonus/      x.flac          (a folder inside an album)
//     3 Empty/
//       CD1/        a.flac          (a folder with only folders in it)
//     notes.flac                    (the artist folder's own file)
//   Other/          a.flac
//   loose.flac
const library = [
  t(`${M}/Artist/1 First/b.flac`, { n: 1 }),
  t(`${M}/Artist/1 First/a.flac`, { n: 2 }),
  t(`${M}/Artist/2 Second/a.flac`),
  t(`${M}/Artist/2 Second/Bonus/x.flac`),
  t(`${M}/Artist/3 Empty/CD1/a.flac`, { hiRes: true }),
  t(`${M}/Artist/notes.flac`),
  t(`${M}/Other/a.flac`),
  t(`${M}/loose.flac`),
  t(`${CARD}/Card album/a.flac`),
];
const treeOf = (tracks, hiResOnly = false, fav = null) => libraryFolderTree(tracks, [M, CARD], hiResOnly, fav, compare, () => false);
const tree = treeOf(library);
const next = (last, sort = "name") => playOnAfter(tree, last, sort, compare);

test("the next album beside follows with its files in order", () => {
  // The next album's folders first (as "Play all" plays them), so its Bonus before its own files.
  assert.deepEqual(next(`${M}/Artist/1 First/b.flac`), { folder: `${M}/Artist/2 Second/Bonus`, paths: [`${M}/Artist/2 Second/Bonus/x.flac`] });
  assert.equal(next(`${M}/Artist/2 Second/Bonus/x.flac`).folder, `${M}/Artist/2 Second`);
});

test("a folder with only folders in it is passed down to", () => {
  assert.equal(next(`${M}/Artist/2 Second/a.flac`).folder, `${M}/Artist/3 Empty/CD1`);
});

test("after the last folder inside come the files of the one above", () => {
  // 3 Empty has no files of its own: it is passed for the artist folder's.
  assert.deepEqual(next(`${M}/Artist/3 Empty/CD1/a.flac`), { folder: `${M}/Artist`, paths: [`${M}/Artist/notes.flac`] });
  assert.equal(next(`${M}/Artist/notes.flac`).folder, `${M}/Other`);
  assert.equal(next(`${M}/Other/a.flac`).folder, M);
});

test("it goes on into the next library folder and stops after the last", () => {
  // Two library folders both named Music: by path, the home folder's first.
  const n = next(`${M}/loose.flac`);
  assert.equal(n.folder, `${CARD}/Card album`);
  assert.equal(next(`${CARD}/Card album/a.flac`), null);
  assert.equal(next("/somewhere/else/a.flac"), null);
});

test("the next folder's files are in the order chosen, and the section's filters hold", () => {
  const first = `${M}/Artist/1 First`;
  const before = treeOf([...library, t(`${M}/Artist/0 Zero/a.flac`)]);
  // By name (not as the scan found them), then by track number.
  assert.deepEqual(playOnAfter(before, `${M}/Artist/0 Zero/a.flac`, "name", compare).paths, [`${first}/a.flac`, `${first}/b.flac`]);
  assert.deepEqual(playOnAfter(before, `${M}/Artist/0 Zero/a.flac`, "number", compare).paths, [`${first}/b.flac`, `${first}/a.flac`]);
  // "Hi-res only" and the heart: a folder with nothing left is passed.
  const hearts = new Set([`${first}/a.flac`, `${M}/Other/a.flac`]);
  assert.equal(playOnAfter(treeOf(library, false, (p) => hearts.has(p)), `${first}/a.flac`, "name", compare).folder, `${M}/Other`);
  assert.equal(playOnAfter(treeOf(library, true), `${M}/Artist/3 Empty/CD1/a.flac`, "name", compare), null);
});

test("an archive is a folder like the ones beside it", () => {
  const tr = treeOf([...library, t(`${M}/Artist/1 First.zip/CD 1/01.flac`), t(`${M}/Artist/1 First.zip/CD 2/01.flac`)]);
  assert.equal(playOnAfter(tr, `${M}/Artist/1 First/b.flac`, "name", compare).folder, `${M}/Artist/1 First.zip/CD 1`);
  assert.equal(playOnAfter(tr, `${M}/Artist/1 First.zip/CD 2/01.flac`, "name", compare).folder, `${M}/Artist/2 Second/Bonus`);
});

test("only as the folder's last track plays, with nothing changed and no repeat or shuffle", () => {
  const q = ["a", "b", "c"];
  assert.equal(playsOn(true, 2, q, "c", "off", false), true);
  assert.equal(playsOn(false, 2, q, "c", "off", false), false, "switched off");
  assert.equal(playsOn(true, 1, q, "c", "off", false), false, "not the last yet");
  assert.equal(playsOn(true, 2, q, "b", "off", false), false, "added to since");
  assert.equal(playsOn(true, 2, q, null, "off", false), false, "not from a folder");
  assert.equal(playsOn(true, 2, q, "c", "all", false), false, "repeat all");
  assert.equal(playsOn(true, 2, q, "c", "one", false), false, "repeat one");
  assert.equal(playsOn(true, 2, q, "c", "off", true), false, "shuffle");
  assert.equal(playsOn(true, -1, [], "c", "off", false), false, "empty");
});
