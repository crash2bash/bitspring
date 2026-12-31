// The sleep timer as the page shows it. It runs in the core (sleep.rs): the music pauses with the
// window hidden too. The page only counts down, on its own clock, from the time left that each
// status says. (The Android app's core/SleepTimer.kt.)

/** The times offered, in minutes. */
export const SLEEP_MINUTES = [10, 15, 20, 30, 45, 60, 90, 120] as const;

/** A timer that is set: when the music pauses, on the page's clock (`performance.now()`, which the
 *  time of day being set doesn't move); null: when the track that plays ends. */
export interface SleepTimer {
  ends: number | null;
}

/** Statuses say the same end a few ms apart, by how long each took to arrive: less than this is no
 *  news, so that the seconds shown don't step back and forth. */
const JITTER_MS = 400;

/** The timer that a status asked for just now (`now`, on the page's clock) tells of: `was` itself
 *  while it is still the same one. */
export function sleepFrom(said: { leftMs: number | null } | null | undefined, now: number, was: SleepTimer | null): SleepTimer | null {
  if (!said) return null;
  if (said.leftMs === null) return was?.ends === null ? was : { ends: null };
  const ends = now + said.leftMs;
  return was && was.ends !== null && Math.abs(was.ends - ends) < JITTER_MS ? was : { ends };
}

/** Whether the timer `was` (a status's) ended the music since: by the clock, and there is none any
 *  more, or its time is up. (One set anew meanwhile is another; at the end of the track none ends a
 *  blind test's sound.) */
export function ranOut(was: SleepSaid, now: SleepSaid): boolean {
  return !!was && was.leftMs !== null && (!now || now.leftMs === 0);
}
type SleepSaid = { leftMs: number | null } | null | undefined;

/** Whole seconds left, rounded up: 0 only once it is over. */
export function secondsLeft(ends: number, now: number): number {
  return Math.ceil(Math.max(0, ends - now) / 1000);
}

/** How long until `secondsLeft` says one less (ms): none is skipped or shown twice. */
export function untilNextSecond(ends: number, now: number): number {
  return ((ends - now) % 1000) + 1;
}
