// What to call queue entries that aren't library files with tags in their names — streaming
// tracks above all (their "path" is an id like qobuz:track:123), and tracks on the network (a
// media server's URL, smb://…). Filled wherever such tracks are put in the queue, read by the
// queue list.
import { trackName } from "./api";

export interface Label {
  title: string;
  artist: string | null;
  album?: string | null;
  duration?: number | null;
}

export const labels: Record<string, Label> = $state({});
/** The same, plain: a long queue is kept with its names (resume.ts), and each of them read out of
 *  Svelte's state would leave a signal behind. */
const plain = new Map<string, Label>();

export function remember(list: { uri?: string | null; path?: string; title: string; artist?: string | null; album?: string | null; duration?: number | null }[]) {
  for (const t of list) {
    const key = t.uri ?? t.path;
    if (!key) continue;
    const label = { title: t.title, artist: t.artist ?? null, album: t.album ?? null, duration: t.duration || null };
    labels[key] = label;
    plain.set(key, label);
  }
}

/** What `remember` was told of these tracks, by path. */
export function labelsOf(paths: readonly string[]): Record<string, Label> {
  const out: Record<string, Label> = {};
  for (const p of paths) {
    const label = plain.get(p);
    if (label) out[p] = label;
  }
  return out;
}

export function labelOf(path: string): string {
  return labels[path]?.title ?? trackName(path);
}
