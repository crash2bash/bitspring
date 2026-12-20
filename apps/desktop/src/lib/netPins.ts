// Folders on the network pinned to the top of the Network tab, to open in one click without
// walking down from the server's top (docs/network-sources.md). Kept as "net.pins", so a settings
// backup carries them; a pinned folder of a server forgotten goes with it.
// (The Android app's NetPins.kt, the same rules.)

/** A folder opened on the way to a pinned one: what `network_browse` takes, and its name. */
export interface PinStep {
  folder: string;
  title: string;
}

/**
 * A folder pinned: the server it is on (its id, kind and name, for when it isn't listed now) and
 * the folders from the server's top down to it, so Up walks back the way it was reached.
 */
export interface NetPin {
  server: string;
  kind: string;
  serverName: string;
  path: PinStep[];
}

export const pinFolder = (p: NetPin): string => p.path[p.path.length - 1].folder;
export const pinTitle = (p: NetPin): string => p.path[p.path.length - 1].title;

/** Whether `p` is the folder `folder` of `server`. */
export const isPinOf = (p: NetPin, server: string, folder: string): boolean => p.server === server && pinFolder(p) === folder;

/** A stored pin with what a pin holds and no more (another app reads the list too), or null:
 *  it can't be read, or leads nowhere. */
function readPin(v: unknown): NetPin | null {
  const p = v as Partial<NetPin> | null;
  if (!p || typeof p.server !== "string" || typeof p.kind !== "string" || typeof p.serverName !== "string" || !Array.isArray(p.path) || !p.path.length) return null;
  const path: PinStep[] = [];
  for (const s of p.path as (Partial<PinStep> | null)[]) {
    if (!s || typeof s.folder !== "string" || typeof s.title !== "string") return null;
    path.push({ folder: s.folder, title: s.title });
  }
  return { server: p.server, kind: p.kind, serverName: p.serverName, path };
}

/** The pins as stored; one that can't be read (or leads nowhere) is left out, and a folder pinned
 *  twice (a hand-edited or merged file) is listed once, where it first was. */
export function netPins(stored: unknown): NetPin[] {
  let pins: NetPin[] = [];
  for (const v of Array.isArray(stored) ? stored : []) {
    const pin = readPin(v);
    if (pin) pins = withPin(pins, pin);
  }
  return pins;
}

/** `pins` with `pin` added at the end (once: pinned again, a folder keeps its place). */
export function withPin(pins: NetPin[], pin: NetPin): NetPin[] {
  return pins.some((p) => isPinOf(p, pin.server, pinFolder(pin))) ? pins : [...pins, pin];
}

/** `pins` without the folder `folder` of `server`. */
export function withoutPin(pins: NetPin[], server: string, folder: string): NetPin[] {
  return pins.filter((p) => !isPinOf(p, server, folder));
}
