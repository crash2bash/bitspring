// The folder tree (folderTree.ts), as the Android app's FolderTreeTest. Run: npm test
import assert from "node:assert/strict";
import test from "node:test";
import { FolderTree, commonFolder } from "./folderTree.ts";
import { inArchive } from "./paths.ts";

// As the app's own: case doesn't count, runs of digits compare as numbers.
const compare = new Intl.Collator("en", { numeric: true, sensitivity: "base" }).compare;

const MUSIC = "/Users/me/Music";

/** A library track; only what the tree reads. */
function t(path, { title = path.slice(path.lastIndexOf("/") + 1), album = "a", n = null, secs = 100, rate = 44100, bits = 16, format = "FLAC", hiRes = false, cover = true } = {}) {
  return {
    path, title, artist: null, albumArtist: null, album, genre: null, year: null, trackNumber: n, discNumber: null,
    duration: secs, sampleRate: rate, bits, channels: 2, format, lossless: bits !== null, hasCover: cover, size: 0, mtime: 0,
    albumId: album, hiRes, tagsEditable: true,
  };
}

const tree = (tracks, folders = [MUSIC], covers = null) => FolderTree.build(tracks, folders, compare, (id) => covers?.has(id) ?? true);

const bi2 = `${MUSIC}/БИ-2/1) Электрические альбомы`;
const library = [
  t(`${MUSIC}/Kaleo - A.B/10 Way Down We Go.flac`, { album: "kaleo", n: 10 }),
  t(`${MUSIC}/Kaleo - A.B/2 Broken Bones.flac`, { album: "kaleo", n: 2 }),
  t(`${bi2}/10.1) 2022 - Аллилуйя/01. Колыбельная.flac`, { album: "alleluia", n: 1 }),
  t(`${bi2}/10.1) 2022 - Аллилуйя/02. Пекло.flac`, { album: "alleluia", n: 2 }),
  t(`${bi2}/02.1) 2000 - БИ-2/Image_CD.flac#cue:17266-39553`, { album: "bi2", n: 2 }),
  t(`${bi2}/02.1) 2000 - БИ-2/Image_CD.flac#cue:0-17266`, { album: "bi2", n: 1 }),
  t(`${bi2}/07.2) 2011 - Spirit/2. Bonus CD/01.flac`, { album: "spirit" }),
  t(`${bi2}/07.2) 2011 - Spirit/1. Main CD/01.flac`, { album: "spirit" }),
  t(`${MUSIC}/Loose.mp3`, { album: "", format: "MP3", bits: null }),
];

test("folders and files in name order, numbers as numbers", () => {
  const tr = tree(library);
  const top = tr.start;
  assert.equal(top.path, MUSIC);
  assert.deepEqual(top.folders.map((f) => f.name), ["Kaleo - A.B", "БИ-2"]);
  assert.deepEqual(top.tracks.map((x) => x.title), ["Loose.mp3"]);
  // "2 …" before "10 …": file names, numbers as numbers.
  assert.deepEqual(top.folders[0].tracks.map((x) => x.title), ["2 Broken Bones.flac", "10 Way Down We Go.flac"]);
  assert.deepEqual(tr.find(bi2).folders.map((f) => f.name), ["02.1) 2000 - БИ-2", "07.2) 2011 - Spirit", "10.1) 2022 - Аллилуйя"]);
});

test("a CUE image is its tracks in sheet order", () => {
  const tr = tree(library);
  const image = tr.find(`${bi2}/02.1) 2000 - БИ-2`);
  assert.deepEqual(image.tracks.map((x) => x.trackNumber), [1, 2]);
  assert.equal(image.cue, true);
  // The player's "go to folder" for a CUE track: the image's folder.
  assert.equal(tr.folderOf(`${bi2}/02.1) 2000 - БИ-2/Image_CD.flac#cue:0-17266`), image);
});

test("an archive is a folder of its tracks", () => {
  const zip = `${MUSIC}/Kaleo - Surface Sounds.zip`;
  const tr = tree([
    ...library,
    t(`${zip}/CD 1/02 Break My Baby.flac`, { album: "surface", n: 2 }),
    t(`${zip}/CD 1/01 Brother Run Fast.flac`, { album: "surface", n: 1 }),
    t(`${zip}/Bonus.rar/Image.flac#cue:0-100`, { album: "bonus", n: 1 }),
  ]);
  // Among the folders beside it, by its name with the extension (it is what the file is called).
  assert.deepEqual(tr.start.folders.map((f) => f.name), ["Kaleo - A.B", "Kaleo - Surface Sounds.zip", "БИ-2"]);
  const archive = tr.find(zip);
  assert.deepEqual(archive.folders.map((f) => f.name), ["Bonus.rar", "CD 1"]);
  assert.deepEqual(archive.folders[1].tracks.map((x) => x.title), ["01 Brother Run Fast.flac", "02 Break My Baby.flac"]);
  assert.equal(archive.trackCount, 3);
  assert.equal(tr.folderOf(`${zip}/CD 1/01 Brother Run Fast.flac`), archive.folders[1]);
  assert.equal(tr.folderOf(`${zip}/Bonus.rar/Image.flac#cue:0-100`), archive.folders[0]);
  assert.equal(commonFolder([`${zip}/CD 1/01 Brother Run Fast.flac`, `${zip}/CD 1/02 Break My Baby.flac`]), `${zip}/CD 1`);
});

test("a track in an archive is told by its path", () => {
  assert.equal(inArchive("/Music/Album.zip/01.flac"), true);
  assert.equal(inArchive("/Music/Album.RAR/CD 1/Image.flac#cue:0-100"), true);
  assert.equal(inArchive("D:\\Music\\Album.zip\\01.flac"), true);
  assert.equal(inArchive("/Music/Album.zipped/01.flac"), false);
  assert.equal(inArchive("/Music/Album/01 zip.flac"), false);
});

test("play all goes through the subfolders in the order shown", () => {
  const spirit = tree(library).find(`${bi2}/07.2) 2011 - Spirit`);
  assert.deepEqual(spirit.folders.map((f) => f.name), ["1. Main CD", "2. Bonus CD"]);
  assert.deepEqual(spirit.allTracks().map((x) => x.path), [`${bi2}/07.2) 2011 - Spirit/1. Main CD/01.flac`, `${bi2}/07.2) 2011 - Spirit/2. Bonus CD/01.flac`]);
  const top = tree(library).start;
  // The folders first, then the files right in the folder.
  assert.equal(top.allTracks().at(-1).path, `${MUSIC}/Loose.mp3`);
  assert.equal(top.trackCount, library.length);
  assert.equal(top.allTracks().length, library.length);
});

test("sums", () => {
  const tr = tree([
    t(`${MUSIC}/A/1.flac`, { album: "x", rate: 96000, bits: 24, hiRes: true, secs: 60 }),
    t(`${MUSIC}/A/2.flac`, { album: "x", rate: 44100, bits: 16, secs: 30 }),
    t(`${MUSIC}/B/1.mp3`, { album: "y", format: "MP3", bits: null, rate: 44100 }),
  ]);
  const a = tr.find(`${MUSIC}/A`);
  assert.equal(a.trackCount, 2);
  assert.equal(a.duration, 90);
  assert.equal(a.maxBits, 24);
  assert.equal(a.maxRate, 96000);
  assert.equal(a.hiRes, true);
  assert.equal(a.format, "FLAC");
  assert.equal(a.albumId, "x");
  const top = tr.start;
  assert.equal(top.format, null);
  assert.equal(top.albumId, null);
  // A lossy track has no resolution to show.
  assert.equal(tr.find(`${MUSIC}/B`).maxBits, null);
});

test("the resolution shown is one track's, not a mix of two", () => {
  const tr = tree([
    t(`${MUSIC}/Mixed/a.flac`, { rate: 48000, bits: 24 }),
    t(`${MUSIC}/Mixed/b.flac`, { rate: 96000, bits: 16 }),
    t(`${MUSIC}/Mixed/Sub/c.dsf`, { rate: 2822400, bits: 1, format: "DSF" }),
  ]);
  const mixed = tr.find(`${MUSIC}/Mixed`);
  assert.equal(mixed.maxBits, 24);
  assert.equal(mixed.maxRate, 48000);
  // DSD alone shows as DSD.
  assert.equal(tr.find(`${MUSIC}/Mixed/Sub`).maxBits, 1);
  assert.equal(tr.find(`${MUSIC}/Mixed/Sub`).maxRate, 2822400);
});

test("the album's cover counts even when no file embeds it", () => {
  // (cover.jpg beside the files: the album has a cover, no track does.)
  const tr = tree([t(`${MUSIC}/Kaleo/1.flac`, { album: "kaleo", cover: false })], [MUSIC], new Set(["kaleo"]));
  assert.equal(tr.find(`${MUSIC}/Kaleo`).coverAlbum, "kaleo");
});

test("the cover is the first album with one, its own files first", () => {
  const tr = tree(
    [t(`${MUSIC}/Artist/One/1.flac`, { album: "one" }), t(`${MUSIC}/Artist/Two/1.flac`, { album: "two" }), t(`${MUSIC}/Artist/x.flac`, { album: "own" })],
    [MUSIC],
    new Set(["two", "own"]),
  );
  assert.equal(tr.find(`${MUSIC}/Artist`).coverAlbum, "own");
  assert.equal(tr.find(`${MUSIC}/Artist/One`).coverAlbum, null);
});

test("several library folders are the top list", () => {
  const disk = "/Volumes/Archive/Music";
  const tr = tree([t(`${MUSIC}/A/1.flac`), t(`${disk}/B/1.flac`)], [disk, `${MUSIC}/`]);
  assert.equal(tr.start, null);
  assert.deepEqual(new Set(tr.roots.map((r) => r.path)), new Set([MUSIC, disk]));
  const a = tr.find(`${MUSIC}/A`);
  assert.equal(tr.up(a), tr.find(MUSIC));
  assert.equal(tr.up(tr.find(MUSIC)), null);
  assert.deepEqual(a.chain().map((f) => f.path), [MUSIC, `${MUSIC}/A`]);
});

test("one library folder opens straight in", () => {
  const tr = tree(library);
  const top = tr.start;
  assert.equal(tr.up(top), null);
  assert.equal(tr.up(top.folders[0]), top);
});

test("a track outside the library folders has its own top", () => {
  const own = "/Users/me/Downloads";
  const tr = tree([t(`${MUSIC}/A/1.flac`), t(`${own}/x.dsf`, { format: "DSF", bits: 1 })]);
  assert.equal(tr.roots.length, 2);
  assert.equal(tr.folderOf(`${own}/x.dsf`).path, own);
});

test("Windows paths, a drive's root as a library folder too", () => {
  const tr = tree([t("C:\\Music\\A\\1.flac"), t("C:\\Music\\B\\1.flac")], ["C:\\Music\\"]);
  assert.equal(tr.start.path, "C:\\Music");
  assert.deepEqual(tr.start.folders.map((f) => f.name), ["A", "B"]);
  // A file right on the drive and folders on it: one top, the drive's root.
  const whole = tree([t("D:\\A\\1.flac"), t("D:\\B\\1.flac"), t("D:\\song.flac")], ["D:\\"]);
  assert.equal(whole.roots.length, 1);
  assert.equal(whole.start.path, "D:\\");
  assert.deepEqual(whole.start.folders.map((f) => f.name), ["A", "B"]);
  assert.deepEqual(whole.start.tracks.map((x) => x.path), ["D:\\song.flac"]);
  assert.equal(whole.folderOf("D:\\song.flac"), whole.start);
  assert.equal(whole.start.trackCount, 3);
});

test("a backslash in a Linux or Mac file name is part of the name", () => {
  const tr = tree([t(`${MUSIC}/Live\\Set.flac`), t(`${MUSIC}/A\\B/1.flac`)]);
  assert.deepEqual(tr.start.tracks.map((x) => x.path), [`${MUSIC}/Live\\Set.flac`]);
  assert.deepEqual(tr.start.folders.map((f) => f.name), ["A\\B"]);
  assert.equal(tr.folderOf(`${MUSIC}/Live\\Set.flac`), tr.start);
  assert.equal(commonFolder([`${MUSIC}/Live\\Set.flac`]), MUSIC);
});

test("a folder of a hundred thousand files plays all of them", () => {
  const many = Array.from({ length: 150_000 }, (_, i) => t(`${MUSIC}/Big/${i}.flac`));
  assert.equal(tree(many).find(`${MUSIC}/Big`).allTracks().length, 150_000);
});

test("a folder gone shows the nearest one above", () => {
  const tr = tree(library);
  assert.equal(tr.nearest(`${bi2}/99) gone/deeper`).path, bi2);
  assert.equal(tr.nearest(null), tr.start);
  assert.equal(tr.nearest("/elsewhere/x"), tr.start);
});

test("an album's folder is where all its files are", () => {
  assert.equal(commonFolder([`${bi2}/02.1) 2000 - БИ-2/Image_CD.flac#cue:0-17266`, `${bi2}/02.1) 2000 - БИ-2/Image_CD.flac#cue:17266-39553`]), `${bi2}/02.1) 2000 - БИ-2`);
  assert.equal(commonFolder([`${MUSIC}/Spirit/1. Main CD/01.flac`, `${MUSIC}/Spirit/2. Bonus CD/01.flac`]), `${MUSIC}/Spirit`);
  assert.equal(commonFolder([`${MUSIC}/Loose.mp3`]), MUSIC);
  assert.equal(commonFolder([]), null);
  // An album on two drives: no folder holds it all.
  assert.equal(commonFolder(["C:\\Music\\A\\01.flac", "D:\\Music\\A\\02.flac"]), null);
  assert.equal(commonFolder(["D:\\01.flac", "D:\\A\\02.flac"]), "D:\\");
  assert.equal(commonFolder(["/a/01.flac", "/b/02.flac"]), "/");
});

test("search finds folders and tracks below", () => {
  const tr = tree(library);
  const inBi2 = tr.search(tr.find(bi2), "аллилуйя");
  assert.deepEqual(inBi2.folders.map((f) => f.name), ["10.1) 2022 - Аллилуйя"]);
  assert.equal(inBi2.tracks.length, 0);
  assert.deepEqual(tr.search(tr.start, "пекло").tracks.map((x) => x.title), ["02. Пекло.flac"]);
  // Not outside the folder searched.
  assert.equal(tr.search(tr.find(`${MUSIC}/Kaleo - A.B`), "пекло").tracks.length, 0);
});
