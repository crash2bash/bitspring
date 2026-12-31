// Where listening stopped, kept across a quit, a restart and an update, and offered back at the
// next start without a sound: the queue shows, the player shows its track paused at the place, and
// nothing is opened in the core until Play. (Android's Resume.kt, the Mac's Resume.swift and
// Windows' Resume.cs, the same rules.) resumeStore.ts keeps the place; the page applies the rules.

import type { NowPlaying } from "./api.ts";
import { filePath, isInside, parentOf } from "./paths.ts";

/** What the player shows of a track: as the core said it, or as the queue and the library know it. */
export type Shown = Pick<NowPlaying, "path" | "title" | "artist" | "album" | "year" | "cover" | "duration">;

/** What the queue calls an entry its file's name doesn't say (labels.svelte.ts). */
export interface SavedLabel {
  title: string;
  artist: string | null;
  album?: string | null;
  duration?: number | null;
}

/** The queue as it is kept: in play order (`paths`), with each entry's place in the order it was
 *  added in (`straight`, `nextPlace`: what switching shuffle off goes back to, see playOrder.ts)
 *  and what the queue calls its entries. */
export interface SavedQueue {
  paths: string[];
  straight: number[];
  nextPlace: number;
  labels: Record<string, SavedLabel>;
}

/** The place in it: the entry listened to, how far into it (seconds), and that track. */
export interface SavedPlace {
  queue: SavedQueue;
  index: number;
  position: number;
  /** Null: nothing but its path is known. */
  track: Shown | null;
}

/** The queue's entry waits to resume: `track` shows paused at `position` (seconds), with nothing
 *  loaded in the core. Play starts it there. */
export interface Waiting {
  position: number;
  track: Shown;
}

const positive = (v: unknown): number => (typeof v === "number" && Number.isFinite(v) && v > 0 ? v : 0);
const text = (v: unknown): string | null => (typeof v === "string" ? v : null);
const object = (v: unknown): Record<string, unknown> => (typeof v === "object" && v !== null ? (v as Record<string, unknown>) : {});

/**
 * The place that the records kept hold (resumeStore.ts writes them), or null when there is nothing
 * a start can show: no queue, or an index outside it. They are read as they were written, but maybe
 * by another version: an added order that doesn't fit the queue gives way to the play order, and a
 * position is a number within the track. A place that isn't this queue's (two copies of the app ran
 * at once, say) is left out: the queue then waits at its start.
 */
export function savedPlace(records: { queue?: unknown; place?: unknown; cover?: unknown }): SavedPlace | null {
  const { paths, straight, nextPlace, labels, savedAt } = object(records.queue);
  if (!Array.isArray(paths) || !paths.length || !paths.every((p) => typeof p === "string")) return null;
  const said = object(records.place);
  const place = said.of === savedAt ? said : { index: 0 };
  const index = place.index as number;
  if (!Number.isInteger(index) || index < 0 || index >= paths.length) return null;

  const fits = Array.isArray(straight) && straight.length === paths.length && new Set(straight).size === straight.length && straight.every((i) => Number.isInteger(i) && i >= 0);
  const places: number[] = fits ? straight : paths.map((_, i) => i);
  const after = places.reduce((most, i) => Math.max(most, i), -1) + 1;
  const duration = positive(place.duration);
  const title = text(place.title);
  return {
    queue: { paths, straight: places, nextPlace: Math.max(fits ? positive(nextPlace) : 0, after), labels: object(labels) as Record<string, SavedLabel> },
    index,
    position: duration ? Math.min(positive(place.position), duration) : positive(place.position),
    track: title
      ? { path: paths[index], title, artist: text(place.artist), album: text(place.album), year: text(place.year), cover: place.cover === true ? text(records.cover) : null, duration }
      : null,
  };
}

/**
 * The place to keep, from the player's state: null when there is nothing to resume (the queue is
 * empty). `waiting`: the player waits to resume (its place stays the place). `loaded`: the path of
 * the track the core has loaded, whose `position` and `duration` these are; they count only when it
 * is the queue's entry (a track that didn't start leaves the one before loaded). `ended`: the queue
 * played to its end: its first track from the start, not "nothing". Anything else (stopped, a track
 * that didn't start, the playing entry taken out of the queue) keeps the entry Play would start,
 * from its start.
 */
export function spotToKeep(
  paths: readonly string[],
  index: number,
  state: { waiting?: Waiting | null; loaded?: string | null; ended?: boolean; position?: number; duration?: number },
): { index: number; position: number; duration: number } | null {
  if (!paths.length) return null;
  const { waiting, loaded, ended, position, duration } = state;
  const entry = paths[index];
  if (waiting && entry === waiting.track.path) return { index, position: waiting.position, duration: waiting.track.duration };
  if (ended) return { index: 0, position: 0, duration: 0 };
  if (loaded && entry === loaded) return { index, position: positive(position), duration: positive(duration) };
  return { index: entry === undefined ? 0 : index, position: 0, duration: 0 };
}

/** Seeking while waiting moves the place, and no more: not past the track's end, where its length is known. */
export function seekWaiting(w: Waiting, seconds: number): Waiting {
  return { ...w, position: Math.min(positive(seconds), w.track.duration || Infinity) };
}

/**
 * Whether a remembered entry can still play, as far as the library can tell (its folders, those it
 * skips, and its tracks' paths after a whole look through them): a file in one of its folders that
 * it doesn't list is gone, when it lists others where that file was. Anything else it knows
 * nothing of is kept, and says so if it can't play: a file outside the library, a streaming track,
 * one on the network. So is all of a folder it lists nothing in: that may be on a drive that isn't
 * there now, which can be anywhere below a folder of the library's. (An archive goes as a file does.)
 */
export function stillThere(folders: readonly string[], skipped: readonly string[], tracks: readonly string[]): (path: string) => boolean {
  // (By file: a CUE sheet edited since cuts its image into other tracks, and the old ones still play.)
  const files = new Set(tracks.map(filePath));
  // The folders with something listed in them, however deep.
  const seen = new Set<string>();
  for (const p of tracks) {
    for (let f = holder(p); !seen.has(f); f = parentOf(f)) seen.add(f);
  }
  return (path) => files.has(filePath(path)) || !folders.some((f) => isInside(path, f)) || !seen.has(holder(path)) || skipped.some((f) => isInside(path, f));
}

/** The folder on the disk that holds a track's file, or the archive the track is in. */
function holder(path: string): string {
  const file = filePath(path);
  const archive = /^.*?\.(zip|rar)(?=[\\/])/i.exec(file);
  return parentOf(archive ? archive[0] : file);
}

/** What is left of a remembered queue after `dropGone`. `same`: the entry waited at is still there. */
export interface Kept {
  paths: string[];
  straight: number[];
  index: number;
  same: boolean;
}

/**
 * The remembered queue without the entries that `keep` says are gone. The waiting entry stays it if
 * it is still there; gone, the next one still there takes its place, from its start (past the end,
 * the queue's first one left). Null when nothing is left to resume.
 */
export function dropGone(paths: readonly string[], straight: readonly number[], index: number, keep: (path: string) => boolean): Kept | null {
  const left = paths.map((_, i) => i).filter((i) => keep(paths[i]));
  if (!left.length) return null;
  const same = left.indexOf(index);
  const after = left.findIndex((i) => i > index);
  return { paths: left.map((i) => paths[i]), straight: left.map((i) => straight[i] ?? i), index: Math.max(same < 0 ? after : same, 0), same: same >= 0 };
}
