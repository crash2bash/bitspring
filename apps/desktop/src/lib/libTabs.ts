// The library's tabs as the listener sets them (Settings → Library tabs): in their order, each
// shown or hidden. Kept as "lib.tabs", a list of the sections' ids in that order, a hidden one
// written "-id": ["albums", "folders", "-artists", …]. A settings backup carries it to every
// BitSpring app. (The Android app's LibTabs.kt, the same rules.)

/** The library's sections, in the app's own order. */
export const LIB_VIEWS = ["albums", "artists", "tracks", "genres", "folders", "playlists"] as const;
export type LibView = (typeof LIB_VIEWS)[number];

/** One of the library's tabs: its section, and whether the tab row shows it. */
export interface LibTab {
  view: LibView;
  shown: boolean;
}

/** The section kept under `id`, or null (none yet, one this version doesn't have). */
export function libViewOf(id: unknown): LibView | null {
  return LIB_VIEWS.find((v) => v === id) ?? null;
}

/**
 * The tabs a stored list makes: every section once, in the stored order (ids not known are left
 * out, a section stored twice counts where it is first), the sections it doesn't name after it,
 * shown (one added in a later version). At least one shows: a list hiding all shows the first.
 */
export function libTabs(stored: unknown): LibTab[] {
  const tabs: LibTab[] = [];
  for (const id of Array.isArray(stored) ? stored : []) {
    if (typeof id !== "string") continue;
    const view = libViewOf(id.replace(/^-/, ""));
    if (view && !tabs.some((t) => t.view === view)) tabs.push({ view, shown: !id.startsWith("-") });
  }
  for (const view of LIB_VIEWS) if (!tabs.some((t) => t.view === view)) tabs.push({ view, shown: true });
  if (!tabs.some((t) => t.shown)) tabs[0].shown = true;
  return tabs;
}

/** `tabs` as they are stored (see `libTabs`). */
export const storedTabs = (tabs: readonly LibTab[]): string[] => tabs.map((t) => (t.shown ? t.view : `-${t.view}`));

/**
 * The tabs the row shows, in order: those shown, and `current` where it stands among them when it
 * is hidden (the library went there from elsewhere: an album's artist, "Show in Folders", the
 * player's "go to"). It goes from the row once another tab is picked.
 */
export const rowTabs = (tabs: readonly LibTab[], current: LibView): LibView[] => tabs.filter((t) => t.shown || t.view === current).map((t) => t.view);

/** `tabs` with `view` shown or hidden; the last one shown stays. */
export function withShown(tabs: readonly LibTab[], view: LibView, shown: boolean): LibTab[] {
  if (!shown && tabs.filter((t) => t.shown).length <= 1) return [...tabs];
  return tabs.map((t) => (t.view === view ? { ...t, shown } : t));
}

/** `tabs` with `view` moved `by` places (-1: up), as far as the list goes. */
export function moved(tabs: readonly LibTab[], view: LibView, by: number): LibTab[] {
  const next = [...tabs];
  const from = next.findIndex((t) => t.view === view);
  if (from < 0) return next;
  const [tab] = next.splice(from, 1);
  next.splice(Math.max(0, Math.min(from + by, next.length)), 0, tab);
  return next;
}

/**
 * The section the library is on: `hiddenOpen`, a section whose tab is hidden that it went to this
 * run (from an album or the player), else `picked`, the tab last picked while it is shown, else
 * the first tab shown. Only a shown tab is kept between runs: the next one opens on the row.
 */
export function openView(tabs: readonly LibTab[], picked: LibView | null, hiddenOpen: LibView | null): LibView {
  return hiddenOpen ?? (tabs.find((t) => t.shown && t.view === picked) ?? tabs.find((t) => t.shown) ?? tabs[0]).view;
}
