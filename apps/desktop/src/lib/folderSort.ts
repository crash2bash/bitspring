// The orders of a folder's tracks: in the library's Folders section ("lib.folderSort") and in
// a folder on a media server ("net.sort"). "name" is the folder's own order: the files by name
// in the Folders section, the server's order on a media server (which may be "recently added",
// or an album's track order). "added": the newest files first, by the time the file last changed
// (as the albums' "recently added"); not on the network, whose tracks carry no file time. The
// others are the Tracks list's (trackSort.ts), the same way up as its column heads start: text
// and numbers from the first, length and quality from the top.
// (The Android app's FolderSort.kt, the same rules.)

import type { LibTrack, NetEntry } from "./api";
import type { TextCompare } from "./folderTree.ts";
import { firstAsc, sortTracks } from "./trackSort.ts";

export type FolderSort = "name" | "number" | "title" | "artist" | "album" | "year" | "duration" | "format" | "added";

/** The choices, in the menu's order. */
export const FOLDER_SORTS: readonly FolderSort[] = ["name", "number", "title", "artist", "album", "year", "duration", "format", "added"];

/** A media server's tracks carry no bits or rate (only "FLAC", "MP3") and no file time: no order
 *  by quality or by when added there. */
export const NET_SORTS: readonly FolderSort[] = FOLDER_SORTS.filter((k) => k !== "format" && k !== "added");

/** The menu's label (its locale key) for `sort`; `ownOrder` names "name" where it is something
 *  else than the files by name (a media server's own order). */
export function folderSortLabel(sort: FolderSort, ownOrder = "lib.trackSort.name"): string {
  if (sort === "name") return ownOrder;
  // ("recently added", as the albums' order says it)
  return sort === "added" ? "lib.sort.added" : `lib.trackSort.${sort}`;
}

/** The order kept under a setting: the folder's own for anything else (none yet, one gone). */
export function folderSortOf(id: unknown): FolderSort {
  return FOLDER_SORTS.find((k) => k === id) ?? "name";
}

/**
 * A folder's `tracks` (in the folder's own order) in `sort`'s: "name" keeps them as they are
 * (the very list); the others sort as the Tracks list does, untagged tracks last, ties in album
 * order.
 */
export function sortFolderTracks(tracks: LibTrack[], sort: FolderSort, compare: TextCompare): LibTrack[] {
  if (sort === "name" || tracks.length < 2) return tracks;
  // (Array.prototype.sort is stable: files of the same time keep the folder's own order.)
  if (sort === "added") return [...tracks].sort((a, b) => b.mtime - a.mtime);
  // A folder is mostly one album, maybe of several discs: its numbers go disc by disc (the
  // Tracks list's number column doesn't: there it is the number alone). Untagged ones keep
  // their place, last.
  if (sort === "number")
    return [...tracks].sort((a, b) =>
      a.trackNumber == null || b.trackNumber == null
        ? Number(a.trackNumber == null) - Number(b.trackNumber == null)
        : (a.discNumber ?? 1) - (b.discNumber ?? 1) || a.trackNumber - b.trackNumber,
    );
  return sortTracks(tracks, sort, firstAsc(sort), compare);
}

/** A folder's tracks on a media server (`tracks`: in the server's order) in `sort`'s, by the
 *  tags the server sent. The entries themselves come back (what Play and the queue take). */
export function sortNetTracks(tracks: NetEntry[], sort: FolderSort, compare: TextCompare): NetEntry[] {
  if (sort === "name" || sort === "added" || tracks.length < 2) return tracks;
  const of = new Map<LibTrack, NetEntry>();
  const rows = tracks.map((e) => {
    const row = netTrack(e);
    of.set(row, e);
    return row;
  });
  return sortFolderTracks(rows, sort, compare).map((row) => of.get(row)!);
}

/** An entry as the sort reads it: its own tags only (no number made up from its place, as the
 *  table's rows have: an untagged track sorts last). */
function netTrack(e: NetEntry): LibTrack {
  return {
    path: e.id, title: e.title, artist: e.artist ?? null, albumArtist: e.albumArtist ?? null, album: e.album ?? null, genre: e.genre ?? null,
    year: e.year ? String(e.year) : null, trackNumber: e.trackNumber ?? null, discNumber: e.discNumber ?? null, duration: e.duration ?? 0,
    sampleRate: 0, bits: null, channels: 2, format: e.format ?? "", lossless: true, hasCover: !!e.art,
    size: 0, mtime: 0, albumId: "", hiRes: false, tagsEditable: false,
  };
}
