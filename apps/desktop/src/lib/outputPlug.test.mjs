// Outputs plugged in and pulled out on Linux: what takes the sound, what doesn't (outputPlug.ts),
// and what happens to the music (outputFollower.ts). The Mac's OutputPlugTests.swift and Windows'
// OutputPlugTests.cs ask the same, but for what differs here. Run: npm test
import assert from "node:assert/strict";
import test from "node:test";
import { OutputFollower } from "./outputFollower.ts";
import { gone, isDac, plugged, standInFor } from "./outputPlug.ts";

const output = (uid, transport, { isDefault = false } = {}) => ({
  uid, key: uid, name: uid, transport, channels: 2, rates: [44100, 48000], nominalRate: 48000, isDefault,
  bitPerfectCapable: transport !== "Virtual", maxDop: null, network: transport === "Network", model: null, protocol: null,
});
const system = output("alsa:default", "Virtual", { isDefault: true });
const builtIn = output("alsa:PCH:0", "BuiltIn");
const display = output("alsa:HDMI:3", "Hdmi");
const dac = output("alsa:Q7:0", "Usb");
const other = output("alsa:Dongle:0", "Usb");
const wiim = output("upnp:wiim", "Network");
/** The outputs as Linux lists them: a USB DAC is the default while there is one, else System sound. */
const listing = (...outputs) => {
  const first = outputs.find((d) => d.transport === "Usb") ?? outputs.find((d) => d.uid === system.uid);
  return outputs.map((d) => ({ ...d, isDefault: d === first }));
};

// ---- the rules -------------------------------------------------------------------------------

const taken = (selected, arrived, byHand) => plugged(arrived.map((d) => d.uid), listing(selected, ...arrived), selected.uid, byHand)?.uid ?? null;

test("a DAC takes the sound", () => {
  // From System sound above all: a virtual device, but the one everything plays through here.
  assert.equal(taken(system, [dac]), dac.uid);
  assert.equal(taken(builtIn, [dac]), dac.uid);
  assert.equal(taken(display, [dac]), dac.uid);
  assert.equal(taken(dac, [other]), other.uid);
  assert.equal(taken(system, [output("alsa:TB:0", "Thunderbolt")]), "alsa:TB:0");
});

test("a DAC picked by hand stays", () => {
  assert.equal(taken(dac, [other], dac.uid), null);
  // Another one picked by hand before, or an output that is no DAC: no reason to stay.
  assert.equal(taken(dac, [other], other.uid), other.uid);
  assert.equal(taken(system, [dac], system.uid), dac.uid);
});

test("displays, the computer's own sound card and System sound do not", () => {
  assert.equal(taken(system, [display]), null);
  assert.equal(taken(system, [builtIn]), null);
  assert.equal(taken(builtIn, [system]), null);
});

test("what was set up on purpose stays", () => {
  assert.equal(taken(wiim, [dac]), null);
  assert.equal(taken(output("alsa:Loopback:0", "Virtual"), [dac]), null);
});

test("of a device's outputs the system's choice", () => {
  const [line, phones] = [output("alsa:X:0", "Usb"), output("alsa:X:1", "Usb", { isDefault: true })];
  assert.equal(plugged([line.uid, phones.uid], [system, line, phones], system.uid)?.uid, phones.uid);
  assert.equal(plugged([line.uid], [system, line, phones], system.uid)?.uid, line.uid);
});

test("not listed yet is nothing", () => {
  assert.equal(plugged([dac.uid], [system], system.uid), null);
  assert.equal(plugged([], [system, dac], system.uid), null);
  assert.equal(plugged([dac.uid], [dac], system.uid), null);
});

test("an output that went, and what stands in for it", () => {
  assert.ok(gone([system, dac], [system], dac.uid));
  assert.ok(!gone([system, dac], [system], system.uid));
  assert.ok(!gone([system], [system], dac.uid), "it was not there before either");
  assert.ok(!gone([system, wiim], [system], wiim.uid), "network players come and go");
  assert.equal(standInFor(listing(system, builtIn))?.uid, system.uid);
  assert.equal(standInFor([wiim, builtIn])?.uid, builtIn.uid);
  assert.equal(standInFor([wiim]), null);
  assert.ok(isDac(dac) && !isDac(system) && !isDac(wiim) && !isDac(undefined));
});

// ---- the music -------------------------------------------------------------------------------

/** Enough turns of the event loop for everything the stand-in answers. */
const settled = () => new Promise((done) => setTimeout(done, 15));

/** The page and the core behind it: outputs that come and go, a track that plays on one of them. */
class Player {
  constructor(outputs, selected) {
    this.there = listing(...outputs);
    this.devices = this.there;
    this.selected = selected.uid;
    this.byHand = "";
    this.playOnPlug = false;
    this.loading = this.testing = this.blindTest = this.ended = false;
    /** What the core has loaded: null when nothing. */
    this.track = { on: selected.uid, index: 4, position: 77, paused: false };
    /** Every start asked of the core: the output and where. */
    this.starts = [];
    this.resumes = this.pauses = 0;
    this.wontOpen = new Set();
    this.unreadable = false;
    /** While set, reads wait for it and then answer with the list as it was when asked. */
    this.hold = null;
    /** While set, a track being opened waits for it. */
    this.holdOpening = null;
    this.switches = 0;
    this.outputs = new OutputFollower(this, Promise.resolve(), { waits: [0, 1, 1, 1] });
  }
  get live() {
    return !!this.track && !this.ended && !this.testing;
  }
  get playing() {
    return this.live && !this.track.paused;
  }
  async read() {
    const answer = this.there;
    if (this.hold) await this.hold;
    return this.unreadable ? null : answer;
  }
  list(devices) {
    this.devices = devices;
  }
  async select(uid) {
    if (uid === this.selected) return null;
    this.selected = uid;
    const mine = ++this.switches;
    await null; // (its processing goes in first)
    await this.opened();
    if (mine !== this.switches || !this.live || this.blindTest || this.track.on === uid) return null;
    const { index, position, paused } = this.track;
    return (await this.start({ index, position, paused })) ? null : { index, position, paused };
  }
  async play(place) {
    await this.start(place);
  }
  /** As the core starts a track: what played before is over, whether the output opens or not. */
  async start({ index, position, paused }) {
    const on = this.selected;
    this.starts.push({ on, position, paused });
    this.loading = true;
    this.track = null;
    if (this.holdOpening) await this.holdOpening;
    await null;
    this.loading = false;
    if (this.wontOpen.has(on)) return false;
    this.track = { on, index, position, paused };
    return true;
  }
  async pause() {
    this.pauses++;
    if (this.track) this.track.paused = true;
  }
  async resume() {
    this.resumes++;
    if (this.track) this.track.paused = false;
  }
  async catchUp() {}
  async opened() {
    while (this.loading) await new Promise((done) => setTimeout(done, 1));
  }
  pick(d) {
    this.outputs.picked(d.uid);
    this.byHand = d.uid;
    return this.select(d.uid);
  }
  /** The system's outputs are now `outputs`; the core says which arrived. */
  async change(outputs, ...arrived) {
    this.there = listing(...outputs);
    await this.outputs.changed(arrived.map((d) => d.uid));
    await settled();
  }
}

test("the music moves to a DAC plugged in, at its place, with one start", async () => {
  const p = new Player([system], system);
  await p.change([system, dac], dac);
  assert.equal(p.selected, dac.uid);
  assert.deepEqual(p.starts, [{ on: dac.uid, position: 77, paused: false }]);
  assert.ok(p.playing);
  assert.equal(p.resumes, 0);
});

test("paused, it stays paused", async () => {
  const p = new Player([system], system);
  p.track.paused = true;
  await p.change([system, dac], dac);
  assert.deepEqual(p.starts, [{ on: dac.uid, position: 77, paused: true }]);
  assert.ok(!p.playing);
});

test("a DAC pulled out pauses, and is picked again when it is back", async () => {
  const p = new Player([system, dac], dac);
  await p.change([system]);
  assert.equal(p.selected, system.uid);
  assert.equal(p.pauses, 1);
  assert.deepEqual(p.starts, [{ on: system.uid, position: 77, paused: true }]);
  // Back after a moment (no plug): picked again, still paused.
  await p.change([system, dac]);
  assert.equal(p.selected, dac.uid);
  assert.deepEqual(p.starts.slice(1), [{ on: dac.uid, position: 77, paused: true }]);
  // Pulled out once more and plugged in later, as an output that arrived.
  await p.change([system]);
  await p.change([system, dac], dac);
  assert.equal(p.selected, dac.uid);
  assert.equal(p.starts.length, 4);
});

test("the core saying it lost its output and the list saying so are one change", async () => {
  const p = new Player([system, dac], dac);
  p.there = listing(system);
  await Promise.all([p.outputs.changed([], true), p.outputs.changed([]), p.outputs.refresh()]);
  await settled();
  assert.equal(p.selected, system.uid);
  assert.equal(p.starts.length, 1);
});

test("a DAC still listed as the core loses it is looked for until it goes", async () => {
  const p = new Player([system, dac], dac);
  const lost = p.outputs.changed([], true);
  await null;
  p.there = listing(system);
  await lost;
  await settled();
  assert.equal(p.selected, system.uid);
  assert.equal(p.starts.length, 1);
  assert.ok(!p.playing);
});

test("back but listed late, it is still picked again", async () => {
  const p = new Player([system, dac], dac);
  await p.change([system]);
  const change = p.outputs.changed([]);
  await new Promise((done) => setTimeout(done, 1));
  p.there = listing(system, dac);
  await change;
  await settled();
  assert.equal(p.selected, dac.uid);
});

test("another output picked meanwhile stays", async () => {
  const p = new Player([system, display, dac], dac);
  await p.change([system, display]);
  await p.pick(display);
  await p.change([system, display, dac]);
  assert.equal(p.selected, display.uid);
  assert.equal(p.starts.length, 2);
});

test("a DAC picked by hand keeps the music, and is the one that comes back", async () => {
  const p = new Player([system, dac], system);
  await p.pick(dac);
  await p.change([system, dac, other], other);
  assert.equal(p.selected, dac.uid);
  assert.equal(p.starts.length, 1);
  assert.ok(p.playing);
  // Pulled out, the other one stands in, as the system's default.
  await p.change([system, other]);
  assert.equal(p.selected, other.uid);
  assert.ok(!p.playing);
  await p.change([system, dac, other], dac);
  assert.equal(p.selected, dac.uid);
});

test("back after a moment takes nothing from System sound", async () => {
  const p = new Player([system, dac], system);
  await p.change([system]);
  await p.change([system, dac]);
  assert.equal(p.selected, system.uid);
  assert.ok(p.playing);
  assert.equal(p.starts.length, 0);
});

test("of outputs plugged in together the one left behind is picked again", async () => {
  const p = new Player([system, other, dac], dac);
  await p.change([system]);
  await p.change([system, other, dac], other, dac);
  assert.equal(p.selected, dac.uid);
  assert.equal(p.starts.length, 2);
});

test("with no output left the one that went stays picked, and no network player stands in", async () => {
  const p = new Player([dac, wiim], dac);
  await p.change([wiim]);
  assert.equal(p.selected, dac.uid);
  assert.equal(p.starts.length, 0);
  assert.ok(!p.playing);
  // The sound server is there again: the track is taken there, still paused.
  await p.change([wiim, system], system);
  assert.equal(p.selected, system.uid);
  assert.deepEqual(p.starts, [{ on: system.uid, position: 77, paused: true }]);
});

test("nothing moves on a network player, listed or not found yet", async () => {
  const p = new Player([system, wiim], wiim);
  await p.change([system, wiim, dac], dac);
  await p.change([system, dac]);
  assert.equal(p.selected, wiim.uid);
  assert.equal(p.starts.length, 0);
  assert.ok(p.playing);
});

test("nothing moves in a channel check", async () => {
  const p = new Player([system], system);
  p.testing = true;
  await p.change([system, dac], dac);
  assert.equal(p.selected, system.uid);
  assert.equal(p.starts.length, 0);
});

test("a DAC back in a channel check is picked again after it", async () => {
  const p = new Player([system, dac], dac);
  await p.change([system]);
  p.testing = true;
  await p.outputs.refresh();
  p.there = listing(system, dac);
  await p.outputs.refresh();
  assert.equal(p.selected, system.uid);
  p.testing = false;
  await p.outputs.refresh();
  await settled();
  assert.equal(p.selected, dac.uid);
});

test("nothing moves in a blind test; pulled out during it, the music waits paused", async () => {
  const p = new Player([system, dac], dac);
  p.outputs.testBegins();
  p.blindTest = true;
  p.track = null;
  await p.change([system]);
  assert.equal(p.selected, dac.uid);
  assert.equal(p.starts.length, 0);
  p.blindTest = false;
  assert.equal(await p.outputs.testEnded(), true);
  assert.equal(p.selected, system.uid);
  assert.equal(p.starts.length, 0, "the page starts what the test interrupted");
});

test("a DAC plugged in during a blind test leaves the music where it was", async () => {
  const p = new Player([system], system);
  p.outputs.testBegins();
  p.blindTest = true;
  p.track = null;
  await p.change([system, dac], dac);
  p.blindTest = false;
  assert.equal(await p.outputs.testEnded(), false);
  assert.equal(p.selected, system.uid);
  assert.ok(p.devices.some((d) => d.uid === dac.uid), "but it is listed");
});

test("a DAC that won't open leaves the music where it was", async () => {
  const p = new Player([system], system);
  p.wontOpen.add(dac.uid);
  await p.change([system, dac], dac);
  assert.equal(p.selected, system.uid);
  assert.ok(p.playing);
  assert.deepEqual(p.starts, [
    { on: dac.uid, position: 77, paused: false },
    { on: system.uid, position: 77, paused: false },
  ]);
});

test("a DAC back but taken leaves the music on the stand-in", async () => {
  const p = new Player([system, dac], dac);
  await p.change([system]);
  p.track.paused = false;
  p.wontOpen.add(dac.uid);
  await p.change([system, dac]);
  assert.equal(p.selected, system.uid);
  assert.ok(p.playing);
});

test("an older list that comes late is left out", async () => {
  const p = new Player([system], system);
  let answer;
  p.hold = new Promise((done) => (answer = done));
  const look = p.outputs.refresh(true);
  p.hold = null;
  await p.change([system, dac], dac);
  assert.equal(p.selected, dac.uid);
  answer();
  await look;
  await settled();
  assert.equal(p.selected, dac.uid);
  assert.ok(p.playing);
  assert.equal(p.starts.length, 1);
});

test("a list that couldn't be read is asked for again", async () => {
  const p = new Player([system, dac], dac);
  p.unreadable = true;
  p.there = listing(system);
  const change = p.outputs.changed([]);
  await null;
  assert.equal(p.selected, dac.uid);
  p.unreadable = false;
  await change;
  await settled();
  assert.equal(p.selected, system.uid);
  assert.ok(!p.playing);
});

test("a DAC plugged in while a track opens takes that track, once it has", async () => {
  const p = new Player([system], system);
  let open;
  p.holdOpening = new Promise((done) => (open = done));
  const starting = p.play({ index: 5, position: 0, paused: false });
  const change = p.change([system, dac], dac);
  await settled();
  assert.equal(p.selected, system.uid);
  open();
  p.holdOpening = null;
  await Promise.all([starting, change]);
  assert.equal(p.selected, dac.uid);
  assert.deepEqual(p.starts.map((s) => s.on), [system.uid, dac.uid]);
  assert.equal(p.track.index, 5);
});

test("pulled out before it was listed: a later plug is the one that counts", async () => {
  const p = new Player([system], system);
  const first = p.outputs.changed([dac.uid]);
  await p.change([system, other], other);
  await first;
  await settled();
  assert.equal(p.selected, other.uid);
  assert.equal(p.starts.length, 1);
});

test("\"Play when headphones are connected\" plays what is paused, on the DAC", async () => {
  const p = new Player([system], system);
  p.playOnPlug = true;
  p.track.paused = true;
  await p.change([system, dac], dac);
  assert.deepEqual(p.starts, [{ on: dac.uid, position: 77, paused: true }]);
  assert.equal(p.resumes, 1);
  assert.ok(p.playing);
  // Pulled out it pauses, whatever the setting; plugged in again it plays on.
  await p.change([system]);
  assert.ok(!p.playing);
  await p.change([system, dac], dac);
  assert.equal(p.selected, dac.uid);
  assert.ok(p.playing);
  // Back after a moment (the computer woke up) is no plug: nothing starts by itself.
  await p.change([system]);
  await p.change([system, dac]);
  assert.equal(p.selected, dac.uid);
  assert.ok(!p.playing);
});

test("one DAC pulled out as another is plugged in: the track moves first, then it plays there", async () => {
  const p = new Player([system, dac], dac);
  p.playOnPlug = true;
  let open;
  p.holdOpening = new Promise((done) => (open = done));
  const change = p.change([system, other], other);
  await settled();
  // (The new one is the stand-in too, and still opening the track.)
  assert.equal(p.selected, other.uid);
  assert.equal(p.resumes, 0);
  open();
  await change;
  assert.deepEqual(p.starts, [{ on: other.uid, position: 77, paused: true }]);
  assert.equal(p.resumes, 1);
  assert.equal(p.track.on, other.uid);
  assert.ok(p.playing);
});

test("plugged in again while the stand-in still tries to open, it plays on all the same", async () => {
  const p = new Player([system, dac, other], dac);
  p.playOnPlug = true;
  p.wontOpen.add(other.uid);
  let open;
  p.holdOpening = new Promise((done) => (open = done));
  const gone = p.change([system, other]);
  await settled();
  assert.equal(p.selected, other.uid);
  const back = p.change([system, dac, other], dac);
  await settled();
  open();
  await Promise.all([gone, back]);
  assert.equal(p.selected, dac.uid);
  assert.equal(p.resumes, 1);
});

test("it plays nowhere else: not where the DAC refused, nor for a display", async () => {
  const p = new Player([system], system);
  p.playOnPlug = true;
  p.track.paused = true;
  p.wontOpen.add(dac.uid);
  await p.change([system, dac], dac);
  assert.equal(p.selected, system.uid);
  assert.equal(p.resumes, 0);
  await p.change([system, dac, display], display);
  assert.equal(p.resumes, 0);
  assert.ok(!p.playing);
});

test("on a Mac of old the default takes over, paused, and that is all", async () => {
  // (This page is the macOS 12 and 13 app too, whose core doesn't tell of outputs.)
  const p = new Player([system, dac], dac);
  p.outputs = new OutputFollower(p, Promise.resolve(), { returns: false, waits: [0] });
  await p.change([system]);
  assert.equal(p.selected, system.uid);
  assert.ok(!p.playing);
  await p.change([system, dac]);
  assert.equal(p.selected, system.uid);
});
