// The library's Folders section: the tracks by the folders their files are in, from the
// library folders down. Built from the library's own list (what the scan found), not from the
// disk: a folder shows once a scan has found music in it, a folder with no music in it (scans,
// artwork) never shows, and a CD image with a CUE sheet shows as its tracks.
// (The Android app's FolderTree.kt, the same rules.)

import type { LibTrack } from "./api";
import { filePath, folderName, isInside, parentOf } from "./paths.ts";

/** How names are put in order: the UI language's collator, numbers as numbers ("2" before "10"). */
export type TextCompare = (a: string, b: string) => number;

/** A folder holding library tracks, itself or somewhere below. */
export class FolderNode {
  /** The folders right inside, in name order. */
  readonly folders: FolderNode[] = [];
  /** The tracks whose files are right inside, in file name order (a CUE image's in sheet order). */
  readonly tracks: LibTrack[] = [];

  /** How many tracks there are here and below, and how long they play. */
  trackCount = 0;
  duration = 0;
  /** The best resolution here and below (bits null for lossy only), as one track's pair. */
  maxBits: number | null = null;
  maxRate = 0;
  /** Whether any track here or below is hi-res. */
  hiRes = false;
  /** The one format of every track here and below ("FLAC"), or null when they differ. */
  format: string | null = null;
  /** An album whose cover stands for the folder: the first one with a cover, its own files first. */
  coverAlbum: string | null = null;
  /** Whether a track right here comes from a CD image cut by a CUE sheet. */
  cue = false;
  /** The album when every track here and below is from one (its page can open), else null. */
  albumId: string | null = null;

  /** The folder's path (the one the files' paths start with). */
  readonly path: string;
  /** Its parent in the tree: null for a top folder (a library folder). */
  readonly parent: FolderNode | null;

  constructor(path: string, parent: FolderNode | null) {
    this.path = path;
    this.parent = parent;
  }

  get name(): string {
    return folderName(this.path);
  }

  /** Every track here and below, in the order shown: the folders first, then the files here,
   *  each folder's own put in order by `each` (the order chosen for a folder's tracks). */
  allTracks(each: (tracks: LibTrack[]) => LibTrack[] = (tracks) => tracks): LibTrack[] {
    const into: LibTrack[] = [];
    const collect = (f: FolderNode) => {
      for (const c of f.folders) collect(c);
      // (One by one: spread into a call, a folder of a hundred thousand files overflows the stack.)
      for (const t of each(f.tracks)) into.push(t);
    };
    collect(this);
    return into;
  }

  /** The folders from the top down to this one (this one last). */
  chain(): FolderNode[] {
    const out: FolderNode[] = [];
    for (let f: FolderNode | null = this; f; f = f.parent) out.unshift(f);
    return out;
  }

  /**
   * Keeps the better of the resolution so far and `bits`/`rate`, as a pair from one track (24/48
   * and 16/96 make 24/48, not an invented 24/96): more bits first, then the higher rate; DSD
   * (1 bit) below any PCM.
   */
  private best(bits: number | null, rate: number) {
    const b = bits ?? 0;
    const now = this.maxBits ?? 0;
    if (this.maxRate === 0 || b > now || (b === now && rate > this.maxRate)) {
      this.maxBits = bits;
      this.maxRate = rate;
    }
  }

  /** Sorts everything below and works the sums out, the deepest folders first. */
  finish(compare: TextCompare, hasCover: (albumId: string) => boolean) {
    for (const f of this.folders) f.finish(compare, hasCover);
    this.folders.sort((a, b) => compare(a.name, b.name) || cmp(a.path, b.path));
    // (Each track's file, its name and its place in the file worked out once, not at every comparison.)
    const places = this.tracks.map((track) => {
      const file = filePath(track.path);
      return { track, file, name: folderName(file), start: startInFile(track.path) };
    });
    places.sort((a, b) =>
      a.file === b.file ? a.start - b.start || cmp(a.track.path, b.track.path) : compare(a.name, b.name) || cmp(a.file, b.file),
    );
    this.tracks.length = 0;
    for (const p of places) this.tracks.push(p.track);

    const formats = new Set<string>();
    const albums = new Set<string>();
    let mixed = false;
    let anyAlbumless = false;
    for (const t of this.tracks) {
      this.trackCount++;
      this.duration += t.duration;
      if (t.lossless && t.sampleRate > 0) this.best(t.bits, t.sampleRate);
      if (t.hiRes) this.hiRes = true;
      formats.add(t.format);
      if (!t.albumId) anyAlbumless = true;
      else albums.add(t.albumId);
      if (t.path.includes("#cue:")) this.cue = true;
      // (The album's cover, wherever it comes from: embedded, or cover.jpg beside the files.)
      if (this.coverAlbum === null && t.albumId && hasCover(t.albumId)) this.coverAlbum = t.albumId;
    }
    for (const f of this.folders) {
      this.trackCount += f.trackCount;
      this.duration += f.duration;
      if (f.maxRate > 0) this.best(f.maxBits, f.maxRate);
      if (f.hiRes) this.hiRes = true;
      if (f.format === null) mixed = true;
      else formats.add(f.format);
      if (f.albumId === null) anyAlbumless = true;
      else albums.add(f.albumId);
      if (this.coverAlbum === null) this.coverAlbum = f.coverAlbum;
    }
    this.format = !mixed && formats.size === 1 ? [...formats][0] : null;
    this.albumId = !anyAlbumless && albums.size === 1 ? [...albums][0] : null;
  }
}

/** The tree: the top folders and every folder by its path. */
export class FolderTree {
  /** The library folders that hold tracks, in name order. */
  readonly roots: FolderNode[];
  private readonly byPath: Map<string, FolderNode>;

  private constructor(roots: FolderNode[], byPath: Map<string, FolderNode>) {
    this.roots = roots;
    this.byPath = byPath;
  }

  /** The folder at `path`, if it holds tracks (itself or below). */
  find(path: string | null | undefined): FolderNode | null {
    return path == null ? null : (this.byPath.get(path) ?? null);
  }

  /**
   * Where the section starts: with one library folder, inside it (no list of one to click
   * through); with several, the list of them (null).
   */
  get start(): FolderNode | null {
    return this.roots.length === 1 ? this.roots[0] : null;
  }

  /**
   * The folder at `path`, or else the nearest folder above it still in the tree (a filter can
   * leave a folder empty for a while; a scan can take it away), or else where the section starts.
   */
  nearest(path: string | null | undefined): FolderNode | null {
    if (path == null) return this.start;
    let p = path;
    for (;;) {
      const f = this.byPath.get(p);
      if (f) return f;
      const up = parentOf(p);
      if (up === p) return this.start;
      p = up;
    }
  }

  /** The folder above `node` as the section shows it: null for the start. */
  up(node: FolderNode): FolderNode | null {
    return node === this.start ? null : node.parent;
  }

  /** The folder holding the file of the track at `path` (a CUE track's: its image's), if in the tree. */
  folderOf(path: string): FolderNode | null {
    return this.byPath.get(parentOf(filePath(path))) ?? null;
  }

  /**
   * The folder whose own files play after `node`'s, in the order the section plays (each folder's
   * folders first, then its own files), on across the whole tree: the next folder beside it (down
   * to its first files), else the one above it (its own files come after its folders'). Folders
   * with no files of their own are passed. Null after the last one.
   */
  after(node: FolderNode): FolderNode | null {
    let n = this.nextInOrder(node);
    while (n && !n.tracks.length) n = this.nextInOrder(n);
    return n;
  }

  private nextInOrder(n: FolderNode): FolderNode | null {
    const beside = n.parent?.folders ?? this.roots;
    const i = beside.indexOf(n);
    if (i < 0) return null;
    if (i + 1 >= beside.length) return n.parent;
    let first = beside[i + 1];
    while (first.folders.length) first = first.folders[0];
    return first;
  }

  /**
   * The search inside `from` (everywhere for null): the folders whose names hold `term` (lower
   * case), and the tracks whose title, artist, album or file name do, each in the order shown.
   */
  search(from: FolderNode | null, term: string): { folders: FolderNode[]; tracks: LibTrack[] } {
    const folders: FolderNode[] = [];
    const tracks: LibTrack[] = [];
    const walk = (f: FolderNode) => {
      for (const c of f.folders) {
        if (c.name.toLowerCase().includes(term)) folders.push(c);
        walk(c);
      }
      for (const t of f.tracks) if (trackMatches(t, term)) tracks.push(t);
    };
    if (from) walk(from);
    else
      for (const r of this.roots) {
        if (r.name.toLowerCase().includes(term)) folders.push(r);
        walk(r);
      }
    return { folders, tracks };
  }

  /**
   * The tree of `tracks` under `libraryFolders`. A track outside all of them (BitSpring's own
   * folder for DSD files on Android, say) makes its own folder a top one. `hasCover`: whether
   * the album with this id has a cover to show.
   */
  static build(tracks: LibTrack[], libraryFolders: string[], compare: TextCompare, hasCover: (albumId: string) => boolean): FolderTree {
    // The deepest library folder that holds a path is its top (one folder can sit inside another).
    const tops = [...new Set(libraryFolders.map(trimFolder))].sort((a, b) => b.length - a.length);
    const byPath = new Map<string, FolderNode>();
    const roots: FolderNode[] = [];

    const root = (dir: string) => {
      const n = new FolderNode(dir, null);
      byPath.set(dir, n);
      roots.push(n);
      return n;
    };
    const node = (dir: string, top: string): FolderNode => {
      const known = byPath.get(dir);
      if (known) return known;
      if (dir === top) return root(dir);
      const up = parentOf(dir);
      // (A path that never reaches its top: a root of its own rather than a loop.)
      if (up === dir) return root(dir);
      const parent = node(up, top);
      const n = new FolderNode(dir, parent);
      parent.folders.push(n);
      byPath.set(dir, n);
      return n;
    };

    for (const t of tracks) {
      const dir = parentOf(filePath(t.path));
      const top = tops.find((f) => isInside(dir, f)) ?? dir;
      node(dir, top).tracks.push(t);
    }
    for (const r of roots) r.finish(compare, hasCover);
    roots.sort((a, b) => compare(a.name, b.name) || cmp(a.path, b.path));
    return new FolderTree(roots, byPath);
  }
}

/**
 * The Folders section's tree of the library: `tracks` under the library folders, less what the
 * hi-res filter (`hiResOnly`) and the heart filter (`fav`: whether a track carries the heart,
 * null for off) leave out (a folder with nothing left goes).
 */
export function libraryFolderTree(
  tracks: LibTrack[],
  libraryFolders: string[],
  hiResOnly: boolean,
  fav: ((path: string) => boolean) | null,
  compare: TextCompare,
  hasCover: (albumId: string) => boolean,
): FolderTree {
  const kept = hiResOnly || fav ? tracks.filter((t) => (!hiResOnly || t.hiRes) && (!fav || fav(t.path))) : tracks;
  return FolderTree.build(kept, libraryFolders, compare, hasCover);
}

/** A library folder as its files' paths start: no separator at the end (but a root keeps its own). */
function trimFolder(f: string): string {
  const t = f.replace(/[\\/]+$/, "");
  return t === "" || /^[A-Za-z]:$/.test(t) ? f : t;
}

/** Plain order, for ties the collator calls equal ("a" and "A"): always the same order. */
const cmp = (a: string, b: string) => (a < b ? -1 : a > b ? 1 : 0);

/** Whether the search `term` (lower case) is in the track's title, artist, album or file name. */
function trackMatches(t: LibTrack, term: string): boolean {
  return (
    t.title.toLowerCase().includes(term) ||
    !!t.artist?.toLowerCase().includes(term) ||
    !!t.albumArtist?.toLowerCase().includes(term) ||
    !!t.album?.toLowerCase().includes(term) ||
    folderName(filePath(t.path)).toLowerCase().includes(term)
  );
}

/** Where a track starts in its file: a CUE track's frame, a SACD image's track number; 0 for a whole file. */
function startInFile(path: string): number {
  const m = /#cue:(\d+)-/.exec(path) ?? /#sacd:(\d+)$/.exec(path);
  return m ? Number(m[1]) : 0;
}

/** The deepest folder all of `paths`' files are in (a CUE track's: its image's); null for none,
 *  or when no folder holds them all (an album on two drives). */
export function commonFolder(paths: string[]): string | null {
  if (!paths.length) return null;
  let common = parentOf(filePath(paths[0]));
  for (const p of paths) {
    const file = filePath(p);
    while (!isInside(file, common)) {
      const up = parentOf(common);
      if (up === common) return null;
      common = up;
    }
  }
  return common;
}
