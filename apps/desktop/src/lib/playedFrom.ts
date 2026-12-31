// Where in the library the queue was started: an album's page, a folder, the track list, a
// playlist. A click on the playing track's cover leads back there; a right-click (a long press
// on a touch screen) offers the album, the artist and the folder whatever it was started from.
// (The Android app's PlayedFrom.kt, the same rules.)

import { filePath, isInside, isNetworkPath } from "./paths.ts";

export type PlayedFromKind = "album" | "folder" | "tracks" | "playlist";

export interface PlayedFrom {
  kind: PlayedFromKind;
  /** The album's id, the folder's path, the playlist's id; "" for the track list. */
  value: string;
}

const KINDS: PlayedFromKind[] = ["album", "folder", "tracks", "playlist"];

/** As kept in the settings: "folder\t/Users/…/Music/…". */
export function encodePlayedFrom(f: PlayedFrom | null): string {
  return f ? `${f.kind}\t${f.value}` : "";
}

export function decodePlayedFrom(s: string | null | undefined): PlayedFrom | null {
  if (!s) return null;
  const tab = s.indexOf("\t");
  const kind = (tab < 0 ? s : s.slice(0, tab)) as PlayedFromKind;
  if (!KINDS.includes(kind)) return null;
  return { kind, value: tab < 0 ? "" : s.slice(tab + 1) };
}

/** Where a click on the playing track's cover leads. */
export type CoverPlace =
  /** The track's album (also for anything started elsewhere: streaming, a file added, the queue). */
  | { kind: "album" }
  /** The folder its file is in, in the Folders section. */
  | { kind: "folder" }
  /** The Tracks section. */
  | { kind: "tracks" }
  /** That playlist's page. */
  | { kind: "playlist"; id: string }
  /** The Network tab, where a track of a media server or a share was found: it is in no library. */
  | { kind: "network" };

/**
 * Back to where the queue was started, while the track playing still belongs to it: a track
 * from elsewhere (added to the queue later) leads to its album. A folder counts the track's file
 * anywhere below it; a playlist and the track list take what they were given.
 */
export function coverPlace(from: PlayedFrom | null, trackPath: string): CoverPlace {
  if (isNetworkPath(trackPath)) return { kind: "network" };
  switch (from?.kind) {
    case "folder":
      return from.value && isInside(filePath(trackPath), from.value) ? { kind: "folder" } : { kind: "album" };
    case "tracks":
      return { kind: "tracks" };
    case "playlist":
      return from.value ? { kind: "playlist", id: from.value } : { kind: "album" };
    default:
      return { kind: "album" };
  }
}
