// The playlist picker a swiped track row opens (one for the whole window, see +page.svelte),
// also for a whole folder from its menu, and the short line that says what it did.

import type { PlaylistEntry } from "./api";
import { t } from "./i18n.svelte";
import type { SwipeSide } from "./swipe";

export const picker = $state<{
  /** What goes into the playlist: one track, or everything in a folder. */
  entries: PlaylistEntry[] | null;
  /** What it is, in the picker's head: the track's or the folder's name, and under it the artist. */
  title: string;
  sub: string | null;
  said: string | null;
}>({ entries: null, title: "", sub: null, said: null });

/** Open the picker for `entries`, named `title` (and `sub` under it). */
export function pickPlaylist(entries: PlaylistEntry[], title: string, sub: string | null = null) {
  picker.title = title;
  picker.sub = sub;
  picker.entries = entries;
}

let sayTimer: ReturnType<typeof setTimeout> | undefined;

/** Shows `text` for a few seconds (what a picker or a swipe did). */
export function say(text: string) {
  picker.said = text;
  clearTimeout(sayTimer);
  sayTimer = setTimeout(() => (picker.said = null), 2600);
}

/** A row's left swipe: open the picker for this track. */
export function playlistSwipe(entry: () => PlaylistEntry): SwipeSide {
  return { label: t("swipe.playlist"), icon: "playlist", run: () => {
    const e = entry();
    pickPlaylist([e], e.title, e.artist);
  } };
}
