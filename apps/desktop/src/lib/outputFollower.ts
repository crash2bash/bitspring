// The music follows the outputs as they come and go (the rules are outputPlug.ts's): it moves to a
// DAC plugged in, at its place, paused if it was; it pauses when its output goes, and the output
// is picked again once it is back. Every change starts the track at most once. Nothing moves
// during a blind test, a channel check, or on a network player.
// (Windows' PlayerStore.Outputs.cs and the Mac's PlayerStore.swift, "Outputs", do the same.)
//
// Free of the UI and of Tauri, so node can test it: the page is its `OutputHost`.

import type { Device } from "./api.ts";
import { gone, isDac, isNetworkUid, plugged, standInFor } from "./outputPlug.ts";

/** Where the music was: the queue's entry, the seconds into it, paused or not. */
export interface Place {
  index: number;
  position: number;
  paused: boolean;
}

/** The player as the follower sees it and steers it. */
export interface OutputHost {
  readonly devices: readonly Device[];
  /** The output picked, by uid ("": none yet). */
  readonly selected: string;
  /** The output the listener last picked by hand. */
  readonly byHand: string;
  /** A track of the queue is loaded and not over (playing or paused). */
  readonly live: boolean;
  /** A track is being opened. */
  readonly loading: boolean;
  /** The channel check plays. */
  readonly testing: boolean;
  /** A blind test has the player. */
  readonly blindTest: boolean;
  /** "Play when headphones are connected" is on. */
  readonly playOnPlug: boolean;
  /** The outputs as they are now (`search`: network players too); null when they couldn't be read. */
  read(search: boolean): Promise<Device[] | null>;
  /** Takes the list over as `devices`. */
  list(devices: Device[]): void;
  /** Picks output `uid`, and what is loaded goes on there. Done once it does; the answer is its
   *  place when the output refused it. */
  select(uid: string): Promise<Place | null>;
  /** Starts the track at `place` on the output picked. */
  play(place: Place): Promise<void>;
  /** Pauses what plays. */
  pause(): Promise<void>;
  /** Plays on what is paused or stopped (not a queue that has played out). */
  resume(): Promise<void>;
  /** Asks the core for its state now. */
  catchUp(): Promise<void>;
  /** Waits for a track being opened (not for ever). */
  opened(): Promise<void>;
}

/** How long to wait for an output plugged in to be listed, before each look (ms). */
const PLUG_WAITS = [0, 500, 1000, 2000];

const after = (ms: number) => new Promise<void>((done) => setTimeout(done, ms));

export class OutputFollower {
  private readonly host: OutputHost;
  /** The start-up is over: the outputs are read and the picked one has its settings. */
  private readonly started: Promise<unknown>;
  /** What plays pauses when its output goes. */
  private readonly pauses: boolean;
  /** An output that went is picked again when it is back. */
  private readonly returns: boolean;
  private readonly waits: readonly number[];

  /** The picked output that went away: listed again, it is picked again, while `standIn` (the
   *  default that took its place) is still the one picked. */
  private leftBehind: string | null = null;
  private standIn = "";
  /** The pause of what played on an output that went. */
  private pausing: Promise<void> = Promise.resolve();
  /** The latest move made here, until it is over. */
  private moving: Promise<void> = Promise.resolve();
  /** The stand-in that couldn't open the track, the last time one was picked. */
  private refusedOn: string | null = null;
  /** Bumped on every plug and every output picked by hand: a plug still waiting for its output
   *  gives way to whatever came after it. */
  private plugs = 0;
  /** The outputs changed during a blind test: looked at once it is over. */
  private missed = false;
  /** The output a blind test took the player on. */
  private testedOn = "";
  /** Reads of the outputs asked for so far, and the one the list came from. */
  private asks = 0;
  private listedFrom = 0;

  constructor(host: OutputHost, started: Promise<unknown>, { pauses = true, returns = true, waits = PLUG_WAITS as readonly number[] } = {}) {
    this.host = host;
    this.started = started;
    this.pauses = pauses;
    this.returns = returns;
    this.waits = waits;
  }

  /** Reads the outputs again; the picked one gone, what plays there pauses and the system's
   *  default takes its place, until it is back (`leftBehind`). False when they couldn't be read. */
  async refresh(search = isNetworkUid(this.host.selected)): Promise<boolean> {
    const h = this.host;
    const mine = ++this.asks;
    const list = await h.read(search);
    if (!list) return false;
    // (A list asked for before the one we have: an output plugged in since would seem gone.)
    if (mine < this.listedFrom) return true;
    this.listedFrom = mine;
    const went = gone(h.devices, list, h.selected);
    h.list(list);
    if (went) {
      // (A stand-in gone in turn leaves the first one awaited, not itself.)
      if (this.returns && (this.leftBehind === null || h.selected !== this.standIn)) this.leftBehind = h.selected;
      if (this.pauses) this.pausing = this.pauseForGone();
    }
    // (Another look at the outputs, meanwhile, waits for the pause too: the default must not take
    // over what still plays.)
    await this.pausing;
    const { selected } = h;
    if (h.devices.some((d) => d.uid === selected)) {
      this.pickAgain();
    } else if (!isNetworkUid(selected)) {
      // (A network player answers a few seconds after start-up: it isn't given up on. And with
      // nothing of this computer's left, the output that went stays picked until there is.)
      const local = standInFor(h.devices);
      if (local) {
        if (this.leftBehind !== null) this.standIn = local.uid;
        // (What follows waits for it: a DAC just plugged in may be the one that stands in.)
        this.moving = h.select(local.uid).then((refused) => {
          this.refusedOn = refused ? local.uid : null;
        });
      }
    }
    return true;
  }

  /** The system's outputs changed (the core's `outputs` event): the list follows at once, and what
   *  plays moves to a DAC among the `arrived` (`plugged`). `lost`: the core says that what plays
   *  lost its output, which the list may not know yet. */
  async changed(arrived: readonly string[], lost = false): Promise<void> {
    const h = this.host;
    if (arrived.length) this.plugs++;
    const mine = this.plugs;
    this.refusedOn = null;
    await this.started;
    const before = h.selected;
    // (An output left behind may be on its way back, listed a little later: looked for as one
    // plugged in is.)
    for (const wait of this.waits) {
      if (wait) await after(wait);
      await h.opened();
      if (h.blindTest) {
        this.missed = true;
        return;
      }
      const read = await this.refresh();
      if (!arrived.length) {
        if (read && this.leftBehind === null && !(lost && h.selected === before)) return;
        continue;
      }
      if (mine !== this.plugs) return;
      if (arrived.every((uid) => h.devices.some((d) => d.uid === uid))) break;
    }
    if (!arrived.length) return;
    // (The one picked among them: it was left behind, and is back. That is the choice, whatever
    // other outputs came with it.)
    if (!arrived.includes(h.selected)) {
      await h.opened();
      if (mine !== this.plugs || h.loading || h.testing || h.blindTest) return;
      const d = plugged(arrived, h.devices, h.selected, h.byHand);
      if (!d) return;
      this.leftBehind = null;
      this.moving = this.move(d.uid);
    }
    await this.moving;
    // (Not on an output that refused the track: the music is back where it was.)
    const there = mine === this.plugs && arrived.includes(h.selected) && isDac(h.devices.find((d) => d.uid === h.selected));
    if (there && this.refusedOn !== h.selected && h.playOnPlug && !h.loading && !h.testing && !h.blindTest) await h.resume();
  }

  /** The listener picked output `uid` by hand (said before it is selected). */
  picked(uid: string) {
    this.plugs++;
    this.leftBehind = null;
    this.testedOn = uid;
  }

  /** A blind test takes the player. */
  testBegins() {
    this.testedOn = this.host.selected;
  }

  /** After a blind test, before what it interrupted plays on: outputs that went or came meanwhile.
   *  True when the output picked went: the music must then wait, paused. */
  async testEnded(): Promise<boolean> {
    if (this.missed) {
      this.missed = false;
      // (The test's sound is over: the status still says it plays.)
      await this.host.catchUp();
      await this.refresh();
    }
    // (Any other look at the outputs may have come first and taken the default.)
    return this.host.selected !== this.testedOn;
  }

  /** Pauses what plays: its output went. It stays paused on the output that takes over, and Play
   *  goes on there, as the listener chooses. */
  private async pauseForGone(): Promise<void> {
    if (this.host.live && !this.host.testing && !this.host.blindTest) await this.host.pause();
  }

  /** The outputs were read: the one left behind is back, and the stand-in still picked: picked
   *  again. (Not under a blind test or a channel check, which have the player: the next look does
   *  it.) */
  private pickAgain() {
    const h = this.host;
    const back = this.leftBehind;
    if (back === null) return;
    if (h.selected !== this.standIn) this.leftBehind = null;
    else if (!h.blindTest && !h.testing && h.devices.some((d) => d.uid === back)) {
      this.leftBehind = null;
      this.moving = this.move(back);
    }
  }

  /** Moves to output `uid`, plugged in or back, which nobody asked for by name. Listed, it may
   *  still refuse to open (another app has it, say), and the track had to end for the try: the
   *  music then goes on where it was. */
  private async move(uid: string): Promise<void> {
    const h = this.host;
    const mine = this.plugs;
    const from = h.selected;
    const refused = await h.select(uid);
    const ours = () => h.selected === uid && mine === this.plugs && !h.loading && !h.testing && !h.blindTest;
    if (!refused || !ours()) return;
    await h.catchUp();
    if (!ours()) return;
    await h.select(from);
    if (!h.live && h.selected === from && !h.loading && !h.blindTest) await h.play(refused);
  }
}
