// Bit-perfect mode, per output (bitPerfect.ts), as the Android app's BitPerfectModeTest: which
// outputs can have it and why the others can't, and how "Exclusive access" goes with it.
// Run: npm test
import assert from "node:assert/strict";
import test from "node:test";
import { bitPerfectHelp, bitPerfectOffer, bitPerfectPossible, keptWithoutExclusive, modeNeedsExclusive, offersModeHint, savedBitPerfect, withBitPerfect } from "./bitPerfect.ts";

/** An output as the engine lists it (`bitPerfectCapable`: `Transport::can_be_bit_perfect`). */
const device = (transport, { network = false, bitPerfectCapable = !["Bluetooth", "AirPlay", "Virtual", "Aggregate"].includes(transport) } = {}) => ({ transport, network, bitPerfectCapable });

test("DACs, cards and network players can have it", () => {
  // Linux: a USB DAC's, the built-in card's and an HDMI port's own devices (hw:); a Mac or PC's outputs.
  for (const t of ["Usb", "BuiltIn", "Hdmi", "DisplayPort", "Thunderbolt"]) assert.equal(bitPerfectOffer(device(t)), "exclusive", t);
  assert.equal(bitPerfectOffer(device("Network", { network: true })), "network");
  for (const o of ["exclusive", "network"]) assert.ok(bitPerfectPossible(o), o);
  assert.equal(bitPerfectHelp("exclusive"), "bp.help.exclusive");
  assert.equal(bitPerfectHelp("network"), "bp.help.network");
});

test("Bluetooth, AirPlay, the system's mixer and no output say why not", () => {
  assert.equal(bitPerfectOffer(device("Bluetooth")), "bluetooth");
  assert.equal(bitPerfectOffer(device("AirPlay")), "airplay");
  // Linux' "System sound" (PipeWire, ALSA's default) is listed as Virtual: it mixes.
  assert.equal(bitPerfectOffer(device("Virtual")), "virtual");
  assert.equal(bitPerfectOffer(device("Aggregate")), "virtual");
  assert.equal(bitPerfectOffer(null), "none");
  assert.equal(bitPerfectOffer(undefined), "none");
  // A transport the engine says can't be bit-perfect, whatever its name.
  assert.equal(bitPerfectOffer(device("Other(7)", { bitPerfectCapable: false })), "none");
  for (const o of ["bluetooth", "airplay", "virtual", "none"]) {
    assert.ok(!bitPerfectPossible(o), o);
    assert.equal(bitPerfectHelp(o), `bp.no.${o}`);
  }
});

test("Exclusive access goes with it on a Mac or PC, not on Linux", () => {
  assert.ok(modeNeedsExclusive("exclusive", false));
  // Linux: the card's own device is the app's alone whatever the switch says.
  assert.ok(!modeNeedsExclusive("exclusive", true));
  // A network player has no exclusive access to give.
  assert.ok(!modeNeedsExclusive("network", false));
  const keys = ["q7", "upnp:wiim", "spk"];
  const network = (k) => k.startsWith("upnp:") || k.startsWith("cast:");
  assert.deepEqual(keptWithoutExclusive(keys, false, network), ["upnp:wiim"]);
  assert.deepEqual(keptWithoutExclusive(keys, true, network), keys);
});

test("on and off for one output leaves the others as they are", () => {
  assert.deepEqual(withBitPerfect(["a"], "b", true), ["a", "b"]);
  assert.deepEqual(withBitPerfect(["a", "b"], "a", false), ["b"]);
  // Already so: the same list (nothing to send).
  assert.deepEqual(withBitPerfect(["a"], "a", true), ["a"]);
  assert.deepEqual(withBitPerfect([], "a", false), []);
  // A damaged setting is no output in the mode; one twice is once.
  assert.deepEqual(savedBitPerfect(null), []);
  assert.deepEqual(savedBitPerfect("q7"), []);
  assert.deepEqual(savedBitPerfect(["q7", 3, "", "q7", "spk"]), ["q7", "spk"]);
});

test("the way to the mode shows only where it would change something", () => {
  const hint = (o) => offersModeHint({ playing: true, testing: false, exact: false, inMode: false, offer: "exclusive", ...o });
  assert.ok(hint({}));
  assert.ok(hint({ offer: "network" }));
  assert.ok(!hint({ playing: false }));
  assert.ok(!hint({ testing: true }));
  // Bit-perfect already, or the mode on (a lossy file, the OS volume): nothing the switch would add.
  assert.ok(!hint({ exact: true }));
  assert.ok(!hint({ inMode: true }));
  assert.ok(!hint({ offer: "bluetooth" }));
  assert.ok(!hint({ offer: "none" }));
});
