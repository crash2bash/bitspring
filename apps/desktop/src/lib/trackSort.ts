// The Tracks list's orders (TrackTable's column heads), on their own: the Folders section and
// a folder on a media server sort a folder's tracks the same way (folderSort.ts), and node
// --test runs them as they are. (The Android app's sortTracks in LibraryQuery.kt.)

import type { LibTrack } from "./api";
import type { TextCompare } from "./folderTree.ts";

export type SortKey = "number" | "title" | "artist" | "album" | "year" | "duration" | "format" | "dr" | "rating" | "fav";

/** Every order the list sorts by: a stored one not among them (from a settings backup of a newer
 *  or another app) is none, and the list takes its own. */
export const SORT_KEYS: readonly SortKey[] = ["number", "title", "artist", "album", "year", "duration", "format", "dr", "rating", "fav"];

export function isSortKey(v: unknown): v is SortKey {
  return typeof v === "string" && (SORT_KEYS as readonly string[]).includes(v);
}

/** What the orders by the listener's marks and by the measured dynamics read (none: nothing
 *  marked, nothing measured). */
export interface TrackMarks {
  /** The track's measured DR (null: not measured yet). */
  dr?: (t: LibTrack) => number | null;
  /** Its stars (0: none). */
  rating?: (t: LibTrack) => number;
  /** Whether it carries the heart. */
  fav?: (t: LibTrack) => boolean;
}

/** Which way a column starts when it is chosen: text and numbers from the first, the numbers
 *  that say "more" (length, quality, stars) from the top. */
export const firstAsc = (k: SortKey): boolean => !["duration", "format", "rating"].includes(k);

/** The artist a track sorts under: the album's, else its own. */
const artistOf = (t: LibTrack) => t.albumArtist ?? t.artist ?? "";
/** Empty values (untagged files) sort last, whichever direction. */
const filledFirst = (a: string, b: string) => Number(!a) - Number(!b);

/** `tracks` by `key`, up (`asc`) or down: untagged ones last, ties in album order (album, disc,
 *  track number, then path). A new list; `tracks` stays as it is. */
export function sortTracks(tracks: LibTrack[], key: SortKey, asc: boolean, compare: TextCompare, marks: TrackMarks = {}): LibTrack[] {
  const drOf = (t: LibTrack) => marks.dr?.(t) ?? null;
  const ratingOf = (t: LibTrack) => marks.rating?.(t) ?? 0;
  const favOf = (t: LibTrack) => marks.fav?.(t) ?? false;
  // Within an artist or album, keep album order (disc, track) as the tie-breaker.
  const albumOrder = (a: LibTrack, b: LibTrack) =>
    compare(a.album ?? "", b.album ?? "") ||
    (a.discNumber ?? 1) - (b.discNumber ?? 1) ||
    (a.trackNumber ?? 999) - (b.trackNumber ?? 999) ||
    compare(a.path, b.path);
  const dir = asc ? 1 : -1;
  const by: Record<SortKey, (a: LibTrack, b: LibTrack) => number> = {
    number: (a, b) => (a.trackNumber ?? 999) - (b.trackNumber ?? 999),
    title: (a, b) => compare(a.title, b.title),
    artist: (a, b) => compare(artistOf(a), artistOf(b)) || compare(a.year ?? "", b.year ?? ""),
    album: (a, b) => compare(a.album ?? "", b.album ?? ""),
    year: (a, b) => compare(a.year ?? "", b.year ?? ""),
    duration: (a, b) => a.duration - b.duration,
    format: (a, b) => (a.bits ?? 0) - (b.bits ?? 0) || a.sampleRate - b.sampleRate,
    dr: (a, b) => (drOf(a) ?? 0) - (drOf(b) ?? 0),
    rating: (a, b) => ratingOf(a) - ratingOf(b),
    // (Favourites together, in the order of the list they came from.)
    fav: () => 0,
  };
  const value: Partial<Record<SortKey, (t: LibTrack) => string>> = {
    artist: artistOf,
    album: (t) => t.album ?? "",
    year: (t) => t.year ?? "",
    // (Not measured yet: last, like an empty tag.)
    dr: (t) => (drOf(t) == null ? "" : "x"),
    // (No stars, no heart: after the ones that have them.)
    rating: (t) => (ratingOf(t) ? "x" : ""),
    fav: (t) => (favOf(t) ? "x" : ""),
  };
  const v = value[key];
  return [...tracks].sort((a, b) => (v ? filledFirst(v(a), v(b)) : 0) || dir * by[key](a, b) || albumOrder(a, b));
}
