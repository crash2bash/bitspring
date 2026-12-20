// Folders played through: a queue started in the Folders section goes on, as its last track
// starts, with the next folder in the tree (the next album beside it, say), one folder at a time,
// instead of stopping. The queue stays a folder long, and the next folder is there before the
// last track ends: the engine opens it ahead, with no gap between them.
// (The Android app's PlayOn.kt, the same rules.)

import type { FolderTree, TextCompare } from "./folderTree.ts";
import { sortFolderTracks, type FolderSort } from "./folderSort.ts";
import type { Repeat } from "./playOrder.ts";

/** The next folder's tracks to add after the queue's last one, and the folder they are in. */
export interface PlayOnNext {
  folder: string;
  paths: string[];
}

/**
 * Whether the queue goes on into the next folder now: switched on, the queue's last entry
 * playing, and that entry still the last one a folder put there (`tail`: a queue added to or
 * changed since ends with something else). Not with repeat (the queue comes round again, or the
 * track does) nor shuffle (a random order has no next folder).
 */
export function playsOn(on: boolean, index: number, paths: readonly string[], tail: string | null, repeat: Repeat, shuffle: boolean): boolean {
  return on && tail !== null && repeat === "off" && !shuffle && paths.length > 0 && index === paths.length - 1 && paths[index] === tail;
}

/**
 * What follows the track at `last` in `tree`: the next folder with files of its own after the one
 * its file is in, those files in `sort`'s order (as "Play" plays them). Null when it is not in
 * the tree any more or nothing follows.
 */
export function playOnAfter(tree: FolderTree, last: string, sort: FolderSort, compare: TextCompare): PlayOnNext | null {
  const here = tree.folderOf(last);
  const next = here && tree.after(here);
  return next ? { folder: next.path, paths: sortFolderTracks(next.tracks, sort, compare).map((t) => t.path) } : null;
}
