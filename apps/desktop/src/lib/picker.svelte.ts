// The playlist picker a swiped track row opens (one for the whole window, see +page.svelte),
// and the short line that says what it did.

import type { PlaylistEntry } from "./api";
import { t } from "./i18n.svelte";
import type { SwipeSide } from "./swipe";

export const picker = $state<{ entry: PlaylistEntry | null; said: string | null }>({ entry: null, said: null });

let sayTimer: ReturnType<typeof setTimeout> | undefined;

/** Shows `text` for a few seconds (what a picker or a swipe did). */
export function say(text: string) {
  picker.said = text;
  clearTimeout(sayTimer);
  sayTimer = setTimeout(() => (picker.said = null), 2600);
}

/** A row's left swipe: open the picker for this track. */
export function playlistSwipe(entry: () => PlaylistEntry): SwipeSide {
  return { label: t("swipe.playlist"), icon: "playlist", run: () => (picker.entry = entry()) };
}
