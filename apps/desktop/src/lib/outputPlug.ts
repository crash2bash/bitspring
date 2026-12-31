// Outputs coming and going on Linux: which of those plugged in takes the music, and what takes
// its place when the output it plays on goes. (The Mac's OutputPlug.swift and Windows'
// OutputPlug.cs, with what differs here; outputFollower.ts does the moving.)
//
// What differs: System sound (PipeWire's mixer) says it is a virtual device, and is the very
// output a DAC takes over from; the others never move away from a virtual one. ALSA has no output
// for Bluetooth, nor one for the headphone jack: Bluetooth plays through System sound, and the
// jack is part of the computer's own sound card. So only a DAC can be plugged in. And a DAC the
// listener picked by hand stays when another one is plugged in.

import type { Device } from "./api.ts";

/** System sound (linux_out.rs): ALSA's "default", PipeWire or PulseAudio. */
export const SYSTEM_SOUND = "alsa:default";

/** The uid of a network player (UPnP or Chromecast), which may take a moment to be found. */
export function isNetworkUid(uid: string): boolean {
  return uid.startsWith("upnp:") || uid.startsWith("cast:");
}

/** A DAC (or headphones with one inside) on a wire of its own. */
export function isDac(d: Device | null | undefined): boolean {
  return !!d && !d.network && (d.transport === "Usb" || d.transport === "Thunderbolt");
}

/**
 * The output of those that `arrived` which takes the sound from the one `selected`, or null to
 * stay there. A DAC does; a display doesn't, nor a sound card of the computer's own that turns up
 * late. Nothing takes it from a network player, or from a virtual device other than System sound,
 * which are set up on purpose, nor from a DAC picked by hand (`byHand`: the output last picked so).
 */
export function plugged(arrived: readonly string[], devices: readonly Device[], selected: string, byHand = ""): Device | null {
  const current = devices.find((d) => d.uid === selected);
  if (!current || current.network || (current.transport === "Virtual" && current.uid !== SYSTEM_SOUND)) return null;
  if (isDac(current) && current.uid === byHand) return null;
  const dacs = devices.filter((d) => arrived.includes(d.uid) && d.uid !== selected && isDac(d));
  // (One device may bring several outputs: the system's own choice among them.)
  return dacs.find((d) => d.isDefault) ?? dacs[0] ?? null;
}

/** The output picked, listed `before` and not `after`: it went. Not a network player, which comes
 *  and goes from the list. */
export function gone(before: readonly Device[], after: readonly Device[], selected: string): boolean {
  return before.some((d) => d.uid === selected && !d.network) && !after.some((d) => d.uid === selected);
}

/** What takes the place of an output that isn't there: the system's default. Never a network
 *  player, which may be in another room; null: nothing of this computer's is left. */
export function standInFor(devices: readonly Device[]): Device | null {
  return devices.find((d) => d.isDefault) ?? devices.find((d) => !d.network) ?? null;
}
