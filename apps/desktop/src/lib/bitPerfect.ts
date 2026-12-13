// Bit-perfect mode, per output: one switch where the output is picked that passes all of its
// processing by (EQ, upsampling, crossfeed, levelling, DSD output, crossfade and the short
// fades), keeps it as it is for when the mode is off again, and has the core restart what plays
// there in place (`set_bit_perfect_outputs`). The Android app's Enhancers.kt `bitPerfectOffer`
// and PlayerState.kt, the same rules; kept free of the UI so node can test it.

import type { Device } from "./api";

/**
 * What Bit-perfect mode does on an output, or why it can't be had there. "network": no
 * processing (the player at the other end does the rest). "exclusive": a DAC, a card or a
 * computer's own output, which the app takes for itself at the file's own rate. The others can't:
 * "bluetooth" (compressed again on the way), "airplay" (the receiver's own rate), "virtual" (a
 * virtual or aggregate device, Linux' system sound included: the system mixes there), "none" (no
 * output, or one the app can't say of).
 */
export type BitPerfectOffer = "network" | "exclusive" | "bluetooth" | "airplay" | "virtual" | "none";

/** `BitPerfectOffer` for `device` (the picked output, while it is listed). */
export function bitPerfectOffer(device: Pick<Device, "network" | "transport" | "bitPerfectCapable"> | null | undefined): BitPerfectOffer {
  if (!device) return "none";
  if (device.network) return "network";
  if (device.transport === "Bluetooth") return "bluetooth";
  if (device.transport === "AirPlay") return "airplay";
  if (device.transport === "Virtual" || device.transport === "Aggregate") return "virtual";
  // (What the engine says the transport can carry untouched: built-in, USB, HDMI…)
  return device.bitPerfectCapable ? "exclusive" : "none";
}

/** The mode can be turned on for an output with this offer. */
export function bitPerfectPossible(offer: BitPerfectOffer): boolean {
  return offer === "network" || offer === "exclusive";
}

/** What the switch says under it (a locale key): what the mode does there, or why it can't be. */
export function bitPerfectHelp(offer: BitPerfectOffer): string {
  return bitPerfectPossible(offer) ? `bp.help.${offer}` : `bp.no.${offer}`;
}

/**
 * Whether the mode on an output with this offer needs the app's "Exclusive access": on a Mac or
 * a PC that switch is what takes the output for the app (hog mode, WASAPI exclusive), so the mode
 * turns it on, and turning it off takes the outputs that need it out of the mode (as Android's
 * "Bit-perfect for USB DACs" does with its USB DACs). Not on Linux: there the output itself
 * decides, the engine opening a card's own device (`hw:`) for the app alone whatever the switch
 * says, and the system sound never (it is "virtual", no mode there).
 */
export function modeNeedsExclusive(offer: BitPerfectOffer, linux: boolean): boolean {
  return offer === "exclusive" && !linux;
}

/** `keys` with `key` in the mode (`on`) or out of it; the same list when nothing changes. */
export function withBitPerfect(keys: readonly string[], key: string, on: boolean): string[] {
  const has = keys.includes(key);
  if (has === on) return [...keys];
  return on ? [...keys, key] : keys.filter((k) => k !== key);
}

/** The outputs that stay in the mode once "Exclusive access" is off (see `modeNeedsExclusive`):
 *  the network players. `isNetwork` tells a network player's settings key (it is its uid). */
export function keptWithoutExclusive(keys: readonly string[], linux: boolean, isNetwork: (key: string) => boolean): string[] {
  return linux ? [...keys] : keys.filter(isNetwork);
}

/** A saved list as the page takes it: settings keys only, each once (a damaged setting: none). */
export function savedBitPerfect(saved: unknown): string[] {
  if (!Array.isArray(saved)) return [];
  return [...new Set(saved.filter((k): k is string => typeof k === "string" && k.length > 0))];
}

/**
 * The way to the mode under the signal's verdict (Android's BitPerfectModeLink): something plays
 * (not the channel test), not bit-perfect, on an output that can have the mode and isn't in it.
 */
export function offersModeHint(o: { playing: boolean; testing: boolean; exact: boolean; inMode: boolean; offer: BitPerfectOffer }): boolean {
  return o.playing && !o.testing && !o.exact && !o.inMode && bitPerfectPossible(o.offer);
}
