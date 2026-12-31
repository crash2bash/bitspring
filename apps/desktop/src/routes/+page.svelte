<script lang="ts">
  import { onMount, untrack } from "svelte";
  import { trackSafeArea } from "$lib/safeArea";
  import { trackTouch } from "$lib/touch";
  import { api, clock, coverUrl, isNetworkUid, isRemoteTrack, inTauri, listenTo, isMac, isIOS, isAndroid, isLinux, khz, dsdName, artistLabel, errorText, signalNow, systemVolumeAtUnity, ARCHIVE_EXTENSIONS, AUDIO_EXTENSIONS, type Device, type DspSettings, type DsdStep, type FilterStep, type UpsampleFilter, type LibraryGoto, type EqState, type IrInfo, type NowPlaying, type PlaylistEntry, type Status, type StreamingStatus, type RemoteCommand } from "$lib/api";
  import { collator, i18n, sentences, t } from "$lib/i18n.svelte";
  import Settings from "$lib/Settings.svelte";
  import Heart from "$lib/Heart.svelte";
  import Stars from "$lib/Stars.svelte";
  import { loadMarks, markable, marks, marksLoadedOnce, setFavorite, setRating } from "$lib/marks.svelte";
  import { labels, labelOf, labelsOf, remember } from "$lib/labels.svelte";
  import AddToPlaylist from "$lib/AddToPlaylist.svelte";
  import Library from "$lib/Library.svelte";
  import Streaming from "$lib/Streaming.svelte";
  import Network from "$lib/Network.svelte";
  import DevicePicker from "$lib/DevicePicker.svelte";
  import Display from "$lib/Display.svelte";
  import LyricsView from "$lib/Lyrics.svelte";
  import Scrub from "$lib/Scrub.svelte";
  import Enhancers from "$lib/Enhancers.svelte";
  import Equalizer from "$lib/Equalizer.svelte";
  import UpdateNotice from "$lib/UpdateNotice.svelte";
  import CrashNotice from "$lib/CrashNotice.svelte";
  import EqHint from "$lib/EqHint.svelte";
  import RemoteButton from "$lib/RemoteButton.svelte";
  import { loadRemote } from "$lib/remote.svelte";
  import { abx } from "$lib/abx.svelte";
  import AbxDialog from "$lib/AbxDialog.svelte";
  import PlaylistPicker from "$lib/PlaylistPicker.svelte";
  import { picker, say } from "$lib/picker.svelte";
  import { startUpdateChecks, updateNoticeShown } from "$lib/updates.svelte";
  import { look } from "$lib/look.svelte";
  import { backdrop } from "$lib/backdrop";
  import { backCloses } from "$lib/sheet";
  import { liquidPill } from "$lib/liquid";
  import { lens } from "$lib/lens";
  import { fitRow } from "$lib/fitRow";
  import { startGamepad } from "$lib/gamepad";
  import { appendAll, nextRepeat, shuffledOrder, straightOrder, type Repeat } from "$lib/playOrder";
  import { framed, onScrollOrResize, pitchOf, rowsInSight } from "$lib/inSight";
  import { coverPlace, decodePlayedFrom, encodePlayedFrom, type PlayedFrom } from "$lib/playedFrom";
  import { libraryFolderTree } from "$lib/folderTree";
  import { folderSortOf } from "$lib/folderSort";
  import { playOnAfter, playsOn, type PlayOnNext } from "$lib/playOn";
  import PopMenu from "$lib/PopMenu.svelte";
  import { hold } from "$lib/hold";
  import { OutputFollower, type Place } from "$lib/outputFollower";
  import { dropGone, seekWaiting, spotToKeep, stillThere, type SavedPlace, type SavedQueue, type Shown, type Waiting } from "$lib/resume";
  import { databaseShelf, PlaceStore } from "$lib/resumeStore";
  import { ranOut, secondsLeft, sleepFrom, untilNextSecond, type SleepTimer } from "$lib/sleepTimer";
  import SleepMenu from "$lib/SleepMenu.svelte";
  import { bitPerfectOffer, bitPerfectPossible, keptWithoutExclusive, modeNeedsExclusive, offersModeHint, savedBitPerfect, withBitPerfect } from "$lib/bitPerfect";

  // --- persisted preferences (per machine) ---
  function load<T>(key: string, fallback: T): T {
    try {
      const v = localStorage.getItem(key);
      return v === null ? fallback : (JSON.parse(v) as T);
    } catch {
      return fallback;
    }
  }
  function save(key: string, v: unknown) {
    try {
      localStorage.setItem(key, JSON.stringify(v));
    } catch {}
  }

  let devices = $state<Device[]>([]);
  let selected = $state<string>(load("device", ""));
  /** The output that was picked when the app was last left, as saved: whose the EQ of an earlier
   *  version is (see `adoptEq`), even if it isn't connected now. */
  const launchDevice = untrack(() => selected);
  /** The output the listener last picked by hand: a DAC picked so stays when another one is
   *  plugged in (outputPlug.ts). Until this was kept only the listener moved to one: the first
   *  start with it takes the output saved. */
  let deviceByHand = load("deviceByHand", launchDevice);
  save("deviceByHand", untrack(() => deviceByHand));
  // iOS has no shared/exclusive choice: our playback session never mixes with other apps.
  let exclusive = $state<boolean>(isIOS ? true : load("exclusive", true));
  /** The settings key of output `uid` (see `Device.key`): the list's, else the uid itself. */
  function keyOf(uid: string): string {
    return devices.find((d) => d.uid === uid)?.key ?? uid;
  }
  let selectedKey = $derived(keyOf(selected));
  // ---- Bit-perfect mode, per output (bitPerfect.ts) ----
  /** The outputs (settings keys) in Bit-perfect mode, saved as `bitPerfectOutputs`. The core
   *  passes their processing, EQ, crossfade and fades by while they are in it, and keeps them as
   *  they are, for when the mode is off again. (On a Mac or PC an output that needs Exclusive
   *  access, saved in the mode without it, the app stopped between the two, is out of it.) */
  let bitPerfectOutputs = $state<string[]>(
    untrack(() => {
      const saved = savedBitPerfect(load<unknown>("bitPerfectOutputs", []));
      const kept = exclusive ? saved : keptWithoutExclusive(saved, isLinux, isNetworkUid);
      if (kept.length !== saved.length) save("bitPerfectOutputs", kept);
      return kept;
    }),
  );
  /** The output picked, while it is listed: a network player not found yet has none. The mode
   *  goes by it, as the switch where outputs are picked does (not by a stand-in meanwhile). */
  let picked = $derived(devices.find((d) => d.uid === selected) ?? null);
  /** What the mode does on the picked output, or why it can't be had there. */
  let bpOffer = $derived(bitPerfectOffer(picked));
  /** The picked output is in Bit-perfect mode. */
  let bitPerfectMode = $derived(!!picked && bitPerfectOutputs.includes(picked.key));
  /** The access a track is played with. A local output in Bit-perfect mode is the app's alone
   *  whatever the switch says: on a Mac or PC the mode turned the switch on with it; on Linux
   *  the engine opens a sound card for itself anyway, and the switch only tells the core whether
   *  DSD may go as DoP (which the mode, of all things, mustn't turn into PCM). */
  let accessExclusive = $derived(exclusive || (bitPerfectMode && bpOffer === "exclusive"));
  /** The mode's sends to the core, one after another in the order made: a track starts only
   *  after the last of them (see `playIndex`), so never with processing the mode passes by. */
  let bitPerfectSends: Promise<unknown> = Promise.resolve();
  /** The outputs in the mode to the core; what plays restarts there if its output came in or
   *  left (unless `restart` is false: the caller restarts it), and shows its new signal path. A
   *  restart that failed says why, as a processing change does. `then` runs after, either way. */
  function sendBitPerfect(next: string[], restart = true, then?: () => void) {
    const sent = bitPerfectSends.then(() => api.setBitPerfectOutputs(next, restart));
    bitPerfectSends = sent.catch(() => {});
    sent
      .then(
        (signal) => {
          // (Only the latest choice speaks: the core has the one after it by now, or soon.)
          if (next.length !== bitPerfectOutputs.length || next.some((k) => !bitPerfectOutputs.includes(k))) return;
          // (A restart that went well is the news: an earlier one's failure is over.)
          if (!signal) return;
          if (now && !testing) {
            now = { ...now, signal };
            sweepKey++;
          }
          error = null;
        },
        (e) => (error = t("err.dsp", { error: errorText(e) })),
      )
      .finally(() => then?.());
  }
  /**
   * Bit-perfect mode on or off for the picked output, where it can be had. On a Mac or PC it
   * turns Exclusive access on as well (off leaves it be): what plays there restarts once, on the
   * output taken for the app, not first in shared mode. Elsewhere what plays goes on in place
   * without its processing, or with it again.
   */
  function setBitPerfectMode(on: boolean) {
    const d = picked;
    if (!d) return;
    const offer = bitPerfectOffer(d);
    if ((on && !bitPerfectPossible(offer)) || bitPerfectOutputs.includes(d.key) === on) return;
    const next = withBitPerfect(bitPerfectOutputs, d.key, on);
    bitPerfectOutputs = next;
    save("bitPerfectOutputs", next);
    const take = on && modeNeedsExclusive(offer, isLinux) && !exclusive;
    // (A track that played to its end holds the output a while, `active` still: not restarted.)
    const live = () => status.active && !status.finished && !testing && index >= 0;
    const playing = live();
    // Linux with the switch off: the access tracks play with changes with the mode (see
    // `accessExclusive`). Only a new start takes it in, whatever plays now: the core keeps the
    // access a track started with for the ones after it, and a DSD file among them would go as
    // DoP or PCM by it. So that start, with the new access, is the one restart.
    const access = isLinux && !exclusive && offer === "exclusive" && playing;
    // (Not if the mode left it meanwhile: Exclusive access turned off again took it out.)
    sendBitPerfect(next, !((take || access) && playing), () => {
      if (take && bitPerfectOutputs.includes(d.key)) exclusive = true;
      else if (access && live()) playIndex(index, status.position, status.paused);
    });
  }
  /** Exclusive access off (a Mac or PC): the outputs that need it leave the mode. The switch of
   *  access restarts what plays, after this reaches the core. */
  function leaveWithoutExclusive() {
    const next = keptWithoutExclusive(bitPerfectOutputs, isLinux, isNetworkUid);
    if (next.length === bitPerfectOutputs.length) return;
    bitPerfectOutputs = next;
    save("bitPerfectOutputs", next);
    sendBitPerfect(next, false);
  }
  /** Devices the user switched DoP on for (by settings key, which is the UID but on Android):
   *  DSD goes to them as DoP, not PCM. */
  let dopDevices = $state<string[]>(load("dopDevices", []));
  let dop = $derived(dopDevices.includes(selectedKey));
  /** (Mac) The outputs (settings keys) held at full volume while something plays on them: DACs
   *  with a volume control of their own. The core has them at the start and on every change, one
   *  send after another. */
  let fixedVolumeOutputs = $state<string[]>(savedBitPerfect(load<unknown>("fixedVolumeOutputs", [])));
  let fixedVolumeSends: Promise<unknown> = Promise.resolve();
  $effect(() => {
    const keys = $state.snapshot(fixedVolumeOutputs);
    save("fixedVolumeOutputs", keys);
    if (isMac) fixedVolumeSends = fixedVolumeSends.then(() => api.setFixedVolumeOutputs(keys)).catch(() => {});
  });

  let queue = $state<string[]>([]);
  let index = $state(-1);
  /** The queue, plain, as the core gets it and as it is kept: copied only when it changes. */
  let paths = $derived($state.snapshot(queue));
  /** Each queue entry's place in the order the tracks were added in: what shuffle comes back to. */
  let straight: number[] = [];
  let nextPlace = 0;
  /** Shuffle and repeat stay as they were left, from launch to launch. */
  let shuffle = $state<boolean>(load("shuffle", false));
  let repeat = $state<Repeat>(load("repeat", "off"));
  /** Folders played through: a queue started in the Folders section goes on with the next folder (see playOn.ts). */
  let folderPlayOn = $state<boolean>(load("folderPlayOn", true));
  function setFolderPlayOn(on: boolean) {
    folderPlayOn = on;
    save("folderPlayOn", on);
  }
  /** "Play when headphones are connected": paused music also starts playing on a DAC plugged in. */
  let playOnPlug = $state<boolean>(load("playOnPlug", false));
  function setPlayOnPlug(on: boolean) {
    playOnPlug = on;
    save("playOnPlug", on);
  }
  /** The last track a folder put at the end of the queue: while the queue still ends with it, the
   *  next folder follows it (null: the queue came from elsewhere). Saved beside the queue,
   *  which comes back at the next start. */
  let playOnTail = $state<string | null>(load("folderPlayOnTail", "") || null);
  function markPlayOnTail(path: string | null) {
    playOnTail = path;
    save("folderPlayOnTail", path ?? "");
  }
  let canNext = $derived(index < queue.length - 1 || (repeat === "all" && queue.length > 0));
  let now = $state<NowPlaying | null>(null);
  /** The queue's entry waits to resume here, paused, with nothing loaded in the core: Play starts
   *  it (resume.ts). Null: nothing waits. */
  let waiting = $state.raw<Waiting | null>(null);
  /** The track on show: what plays, else the one that waits to resume (which has no signal). */
  let shown = $derived<Shown | null>(now ?? waiting?.track ?? null);
  let status = $state<Status>({ active: false, position: 0, duration: 0, paused: false, finished: false, peakDb: null, underruns: 0, buffering: false, buffered: 0, error: null, queueIndex: null, nowRev: 0, advanceError: null, systemVolume: null, wiredVolume: null, load: null, filterStep: null, dsdStep: null, crossfading: false, volumeDb: null, level: null });
  /** The state on show: the core's, but the place of a track that waits to resume. */
  let seen = $derived(waiting && !now ? { ...status, position: waiting.position, duration: waiting.track.duration } : status);
  /** The backend's nowRev we are showing; when it moves, the queue went on by itself. */
  let knownRev = 0;
  let lastOutputError: string | null = null;
  /** The queue has played to its end, and nothing was started since (the output is let go a few
   *  seconds later: `status` says then only that nothing is loaded). */
  let ended = false;
  // `dsp` is the one set of processing settings of earlier versions (now each output has its
  // own, under `dspByDevice`). Its `eqPath` is their single AutoEQ file: moved into the preset
  // store on start.
  const savedDsp = load<Partial<DspSettings> & { eqPath?: string | null }>("dsp", {});
  const legacyEqPath = savedDsp.eqPath ?? null;
  delete savedDsp.eqPath;
  /** What an output starts with: nothing that changes the signal (the two headroom switches act
   *  only on lossy files, or while other processing runs). The backend has the same. */
  const DSP_DEFAULTS: DspSettings = { upsampleKhz: null, upsampleFilter: null, upsampleTaps: 65536, crossfeed: null, convolution: null, headroom: true, restoreHighs: false, level: null, peakHeadroom: true, dsdOut: null, dsdOrder: 7 };
  type DspEntry = { name: string; settings: DspSettings };
  /** Each output's processing, by settings key, with the output's name as last seen (to offer
   *  the settings of an output that isn't connected now). An output without one has the defaults. */
  const savedByDevice = load<Record<string, DspEntry> | null>("dspByDevice", null);
  let dspByDevice = $state<Record<string, DspEntry>>(savedByDevice ?? {});
  /** The earlier versions' settings, until they become the picked output's (once, when the
   *  device list is in and the picked output is in it). The old item stays as it was. */
  let legacyDsp: DspSettings | null = savedByDevice === null && load<unknown>("dsp", null) !== null ? { ...DSP_DEFAULTS, ...savedDsp } : null;
  // They belong to the output that was picked when they were made, connected now or not (a DAC
  // unplugged at the first start after the update must not lose them to the speakers picked in
  // its place). Its uid is its settings key everywhere but on Android, where the saved uid says
  // nothing after a replug: there they wait for the device list. The name comes with the list.
  function sameDsp(a: DspSettings, b: DspSettings): boolean {
    return (Object.keys(DSP_DEFAULTS) as (keyof DspSettings)[]).every((k) => a[k] === b[k]);
  }
  // (Settings nobody ever changed are nobody's: every output starts with those anyway.)
  if (legacyDsp && sameDsp(legacyDsp, DSP_DEFAULTS)) legacyDsp = null;
  if (legacyDsp && untrack(() => selected) && !untrack(() => selected).startsWith("android:")) {
    dspByDevice[untrack(() => selected)] = { name: untrack(() => selected), settings: legacyDsp };
    legacyDsp = null;
    save("dspByDevice", $state.snapshot(dspByDevice));
  }
  /** The settings of the output with settings key `key`. */
  function dspOf(key: string): DspSettings {
    const e = dspByDevice[key];
    return e ? { ...DSP_DEFAULTS, ...e.settings } : DSP_DEFAULTS;
  }
  /** Keep `settings` as the output `key`'s own. */
  function storeDsp(key: string, settings: DspSettings) {
    const name = devices.find((d) => d.key === key)?.name ?? dspByDevice[key]?.name ?? key;
    dspByDevice[key] = { name, settings: { ...settings } };
    // Settings of their own now: the earlier versions' must not land on top of them.
    legacyDsp = null;
    save("dspByDevice", $state.snapshot(dspByDevice));
  }
  /** What the processing panel shows and edits: the picked output's. */
  let dsp = $derived(dspOf(selectedKey));
  /** The name to show for an output that has settings: as last seen. One that hasn't been
   *  connected since an earlier version's settings became its own has no name yet (those
   *  versions kept none, so its key stands in): a Mac's USB uid carries the product's name
   *  ("AppleUSBAudioEngine:maker:product:serial:n"), anything else is "the output used before". */
  function storedName(key: string, name: string | undefined): string {
    if (name && name !== key) return name;
    const usb = key.startsWith("AppleUSBAudioEngine:") ? key.split(":") : [];
    return (usb.length === 5 && usb[2].trim()) || t("enh.earlierOutput");
  }
  /** The picked output's name, as the list has it or as it was last seen. */
  let dspDeviceName = $derived(devices.find((d) => d.uid === selected)?.name ?? (dspByDevice[selectedKey] ? storedName(selectedKey, dspByDevice[selectedKey].name) : null));
  /** The other outputs with settings of their own, to copy from. */
  let dspOthers = $derived(
    Object.entries(dspByDevice)
      .filter(([k]) => k !== selectedKey)
      .map(([key, e]) => ({ key, name: storedName(key, e.name) }))
      .sort((a, b) => a.name.localeCompare(b.name)),
  );
  /** The settings of the picked output have been sent to the backend since start-up. */
  let dspPushed = false;
  /** The backend's last automatic filter step taken over (its seq). */
  let stepSeen: number | null = null;
  /** The filter that step left on, until the user picks one: the panel says why it changed. */
  let filterStepped = $state<{ filter: UpsampleFilter | null; taps: number | null } | null>(null);
  /** The same for the DSD output: its last automatic step taken over, and what it left on (and
   *  whether it lowered the rate, took the lighter modulator or turned the output off). */
  let dsdStepSeen: number | null = null;
  let dsdStepped = $state<{ dsdOut: number | null; order: number | null; kind: "rate" | "order" | "off" } | null>(null);
  let ir = $state<IrInfo | null>(null);
  let eqState = $state<EqState | null>(null);
  /** The start-up adoption of an earlier version's EQ has run: the EQ screen, if it was up
   *  already, is put up anew so it shows the state after it, not the one it read before. */
  let eqAdopted = $state(false);
  /** The EQ preset that plays on the picked output (null = EQ off there). An output without a
   *  binding plays without, except in an earlier version's state before `adoptEq`. */
  let eqName = $derived.by(() => {
    if (!eqState) return null;
    const b = eqState.devices[selectedKey];
    const id = b ? (b.mode === "preset" ? b.id : null) : !eqState.perDevice && eqState.enabled ? eqState.activeId : null;
    return eqState.presets.find((p) => p.id === id)?.name ?? null;
  });

  // ---- the headphone hint: Bluetooth headphones we have correction profiles for ----
  /** Outputs (by settings key) not to offer headphone profiles for again. */
  const savedHintDismissed = load<unknown>("eqHintDismissed", []);
  let eqHintDismissed = $state<string[]>(Array.isArray(savedHintDismissed) ? savedHintDismissed.filter((k) => typeof k === "string") : []);
  function dismissEqHint(key: string) {
    if (eqHintDismissed.includes(key)) return;
    eqHintDismissed = [...eqHintDismissed, key];
    save("eqHintDismissed", eqHintDismissed);
  }
  /** The picked output, when profiles may be offered for it: in the list, on Bluetooth, its EQ
   *  never set up there (no binding and nothing it last played: an output that was ever switched
   *  on or off has been seen to), and not declined. Only once the EQ state is in and adopted, so
   *  the state of an earlier version isn't taken for an output that never had one. */
  let eqHintFor = $derived.by((): Device | null => {
    if (!eqAdopted || !eqState) return null;
    const d = devices.find((d) => d.uid === selected);
    if (!d || d.transport !== "Bluetooth") return null;
    if (eqState.devices[d.key] || eqState.last[d.key] || eqHintDismissed.includes(d.key)) return null;
    return d;
  });
  /** The backend's answer for an output: the model to search the profiles for, if any. */
  let eqHintAnswer = $state<{ key: string; model: string | null } | null>(null);
  let eqHintAsked = 0;
  $effect(() => {
    const d = eqHintFor;
    // A later question makes the earlier answer stale, whenever it comes.
    const seq = ++eqHintAsked;
    if (!d) return;
    api.eqSuggest(d.name, d.transport).then(
      (model) => {
        if (seq === eqHintAsked) eqHintAnswer = { key: d.key, model };
      },
      () => {},
    );
  });
  /** What the notice offers: shown only while every condition holds, for the output it was asked for. */
  let eqHint = $derived(eqHintFor && eqHintAnswer?.key === eqHintFor.key ? eqHintAnswer.model : null);
  /** The model to open the headphone picker with, on the EQ screen (cleared once it's open). */
  let eqPick = $state<string | null>(null);
  function pickFromHint(model: string) {
    // It has done its job: whatever is picked (or not), it isn't offered here again.
    dismissEqHint(selectedKey);
    eqPick = model;
    screen = "eq";
  }
  /** The crash notice is up (the headphone hint waits for it and for the update notice). */
  let crashShowing = $state(false);

  let error = $state<string | null>(null);
  let loading = $state(false);
  let testing = $state(false);

  /** The glass backdrop's cover: the playing album's (lib/backdrop.ts makes its picture and
   *  fades it in when the album changes). */
  let backdropCover = $derived(look.value === "glass" && !testing ? (shown?.cover ?? null) : null);
  // Desktop: the transport buttons' tooltips name their keyboard shortcuts.
  const modKey = isMac ? "⌘" : "Ctrl+";
  function hint(label: string, keys: string): string | undefined {
    return isIOS || isAndroid ? undefined : `${label} (${keys})`;
  }
  let dragOver = $state(false);
  let sweepKey = $state(0);
  let advancing = false;
  /** How often the player's state is asked for (ms): while music plays and the window is seen,
   *  at rest, and while the window is hidden (see the polling in `onMount`). */
  const POLL_PLAYING = 250;
  const POLL_IDLE = 2000;
  const POLL_HIDDEN = 5000;
  type Screen = "player" | "library" | "queue" | "streaming" | "network" | "eq" | "settings";
  let screen = $state<Screen>(load("screen", "player"));
  /** The settings open over whatever screen was up, and go back to it. */
  let behindSettings: Screen = "player";
  function toggleSettings() {
    if (screen === "settings") screen = behindSettings;
    else {
      behindSettings = screen;
      screen = "settings";
    }
  }
  // Android Back leaves the settings for the screen they opened over.
  const inSettings = $derived(screen === "settings");
  $effect(() => {
    if (inSettings) return backCloses(() => (screen = behindSettings));
  });
  /** Pause, seek and stop fade over a few milliseconds instead of clicking. Off unless the
   *  listener turns them on, as in the native apps: a bit-perfect player changes no sample it
   *  isn't asked to. Only a choice made in Settings was ever saved, so whoever chose keeps it.
   *  (The core's own default stays on: the start below tells it when they are off.) */
  let fades = $state<boolean>(load("fades", false));
  function setFades(on: boolean) {
    fades = on;
    save("fades", on);
    api.setFades(on).catch(() => {});
  }
  /** Tracks of different albums cross into each other over this many seconds; 0 = off. */
  let crossfade = $state<number>(load("crossfade", 0));
  function setCrossfade(secs: number) {
    crossfade = secs;
    save("crossfade", secs);
    api.setCrossfade(secs).catch(() => {});
  }
  /** The lyrics take the stage on the player screen (kept on from track to track). */
  let lyricsOn = $state<boolean>(load("lyrics", false));
  $effect(() => save("lyrics", lyricsOn));
  let showLyrics = $derived(lyricsOn && !!shown && !testing);
  /** An upright phone shows one of three things above the title: the cover, the signal readout
   *  or the words (the lyrics switch is the same one the computer's L key flips). */
  const portraitQuery = typeof window !== "undefined" ? window.matchMedia("(max-width: 700px) and (min-height: 501px)") : null;
  let portrait = $state(portraitQuery?.matches ?? false);
  onMount(() => {
    const fit = () => (portrait = portraitQuery!.matches);
    portraitQuery?.addEventListener("change", fit);
    return () => portraitQuery?.removeEventListener("change", fit);
  });
  type Face = "cover" | "signal" | "lyrics";
  let npFace = $state<"cover" | "signal">(load("npFace", "cover"));
  $effect(() => save("npFace", npFace));
  let face = $derived<Face>(showLyrics ? "lyrics" : npFace);
  function pickFace(f: Face) {
    if (f === "lyrics") {
      lyricsOn = true;
      return;
    }
    lyricsOn = false;
    npFace = f;
  }
  /** Qobuz/TIDAL: null until known; `available` is false in App Store builds. */
  let streaming = $state<StreamingStatus | null>(null);
  async function refreshStreaming() {
    try {
      streaming = await api.streamingStatus();
    } catch {
      streaming = null;
    }
    if (!streaming?.available && screen === "streaming") screen = "library";
  }
  /** The queue as playlist entries (tags come from the library on the Rust side). */
  function queueEntries(): PlaylistEntry[] {
    return queue.map((p) => ({ uri: p, title: labelOf(p), artist: labels[p]?.artist ?? null, album: labels[p]?.album ?? null, duration: labels[p]?.duration ?? null }));
  }
  /** A tap on the tab already open: that screen goes back to its start (out of an album, up to the top). */
  let tabAgain = $state(0);
  function openTab(next: Screen) {
    if (screen === next) tabAgain++;
    else screen = next;
  }
  let libGoto = $state<LibraryGoto | null>(null);
  let gotoCount = 0;
  /** Where in the library the queue was started (null: elsewhere): where a click on the playing
   *  cover leads. It belongs to that queue and is kept with it for the next start; an emptied
   *  queue, or one started afresh by adding to an empty one, came from nowhere in particular. */
  let playedFrom = $state<PlayedFrom | null>(decodePlayedFrom(load("playedFrom", "")));
  $effect(() => save("playedFrom", encodePlayedFrom(playedFrom)));
  /** Open the playing track's artist, album or folder in the library; "here", the cover's click:
   *  back to where the queue was started (its folder, the track list, its playlist; else its album),
   *  or to the Network tab, which opens where it was left. */
  function goToLibrary(kind: LibraryGoto["kind"] | "here") {
    if (!shown) return;
    gotoMenu = null;
    let playlist: string | undefined;
    if (kind === "here") {
      const place = coverPlace(playedFrom, shown.path);
      if (place.kind === "network") {
        screen = "network";
        return;
      }
      kind = place.kind;
      if (place.kind === "playlist") playlist = place.id;
    }
    libGoto = { kind, playlist, path: shown.path, artist: shown.artist, album: shown.album, n: ++gotoCount };
    screen = "library";
  }
  /** The playing cover's menu (a right-click, a long press): its album, artist and folder. */
  let gotoMenu = $state<{ x: number; y: number } | null>(null);
  // (Not the settings: the app opens on a screen with music in it.)
  $effect(() => {
    if (screen !== "settings") save("screen", screen);
  });
  /** The library tab on a phone is the library alone; a desktop window shows the queue beside everything. */
  const phone = typeof window !== "undefined" ? window.matchMedia("(max-width: 700px), (max-height: 500px)") : null;
  onMount(() => trackSafeArea());
  onMount(() => trackTouch());
  onMount(() => {
    const fit = () => {
      if (!phone?.matches && screen === "queue") screen = "player";
    };
    fit();
    phone?.addEventListener("change", fit);
    return () => phone?.removeEventListener("change", fit);
  });

  /** The glass backdrop glows with the signal's colour: brass untouched, violet processed. */
  let exact = $derived(!!now && signalNow(now, status).bitPerfect && status.volumeDb === null && systemVolumeAtUnity(status) && !status.crossfading);
  let signalState = $derived(!now || testing || status.error ? null : exact ? "bp" : "dsp");
  /** What the output runs at for the loaded track, as the display has it (the device list's own
   *  rate is as old as the list, and upsampling or another track has changed it since). */
  let liveRate = $derived.by(() => {
    if (!now || testing) return null;
    const s = now.signal;
    if (s.dop && s.dsdRate) return dsdName(s.dsdRate);
    if (s.dsdOut) return `DSD${s.dsdOut}`;
    return s.deviceRate > 0 ? `${khz(s.deviceRate)} ${t("unit.khz")}` : null;
  });
  // Nothing loaded any more: the picker goes back to the list's rate, so read the list again
  // (the output stays at what the last track set).
  let hadTrack = false;
  $effect(() => {
    const has = now !== null;
    if (hadTrack && !has) untrack(() => void refreshDevices());
    hadTrack = has;
  });
  let deviceName = $derived(devices.find((d) => d.uid === selected)?.name ?? "DAC");
  /** The output picker is open (the signal's way to Bit-perfect mode opens it too). */
  let pickerOpen = $state(false);
  /** The way to Bit-perfect mode under the signal's verdict: something plays, not bit-perfect, on
   *  an output that can have the mode and isn't in it. */
  let modeHint = $derived(offersModeHint({ playing: !!now, testing, exact, inMode: bitPerfectMode, offer: bpOffer }));
  function openBitPerfect() {
    // (After this click has gone by: the picker closes on a click outside it.)
    setTimeout(() => (pickerOpen = true));
  }

  /** The outputs as they come and go (outputFollower.ts, with the page as its player). On the
   *  phones the page leaves pausing to the system. The macOS 12 and 13 app doesn't hear of an
   *  output that is back: only Linux picks it again. */
  let startedUp = () => {};
  const outputs = new OutputFollower(
    {
      get devices() {
        return devices;
      },
      get selected() {
        return selected;
      },
      get byHand() {
        return deviceByHand;
      },
      get live() {
        return trackLive();
      },
      get loading() {
        return loading;
      },
      get testing() {
        return testing;
      },
      get blindTest() {
        return !!abx.request;
      },
      get playOnPlug() {
        return playOnPlug;
      },
      read: (search) =>
        api.listDevices(search).catch((e) => {
          error = t("err.devices", { error: errorText(e) });
          return null;
        }),
      list: listDevices,
      select: selectOutput,
      play: async (at) => void (await playIndex(at.index, at.position, at.paused)),
      async pause() {
        await api.setPaused(true).catch(() => {});
        // (The place the core paused at, before the other output takes the track on from there.)
        await catchUp().catch(() => (status = { ...status, paused: true }));
      },
      async resume() {
        await lookNow();
        if (index >= 0 && index < queue.length && !ended) playOnPaused();
      },
      catchUp: lookNow,
      opened: trackOpened,
    },
    new Promise<void>((done) => (startedUp = done)),
    { pauses: !isIOS && !isAndroid, returns: isLinux },
  );

  async function refreshDevices(search = isNetworkUid(selected)) {
    if (await outputs.refresh(search)) adoptLegacyDsp();
  }

  function listDevices(list: Device[]) {
    devices = list;
    // Settings kept for an output take its name as the list has it now (they may have been
    // stored while it was away, or it was renamed).
    let renamed = false;
    for (const d of list) {
      const e = dspByDevice[d.key];
      if (e && e.name !== d.name) {
        e.name = d.name;
        renamed = true;
      }
    }
    if (renamed) save("dspByDevice", $state.snapshot(dspByDevice));
  }

  /** An update from a version with one set of settings, where they couldn't be given to an output
   *  at once (Android): they become the picked output's. (Sent at once if the start-up has sent
   *  the picked output's settings already.) */
  function adoptLegacyDsp() {
    if (!legacyDsp || !devices.some((d) => d.uid === selected)) return;
    storeDsp(keyOf(selected), legacyDsp);
    if (dspPushed) applyDsp(dspOf(keyOf(selected)));
  }

  /** A track of the queue is loaded and not over: another output takes it along. */
  function trackLive(): boolean {
    return status.active && !status.finished && !testing && index >= 0;
  }

  /** A track being opened goes to the output picked when it started: a switch of output waits for
   *  it, so that it moves that track, not the one before. (10 s at most: on Linux a card that
   *  another app holds is tried for 7.) */
  async function trackOpened() {
    for (let i = 0; i < 200 && loading; i++) await new Promise((done) => setTimeout(done, 50));
  }

  /** The player's state now (with the window hidden the last one can be seconds old). */
  async function lookNow() {
    await catchUp().catch(() => {});
  }

  /** The output and the access the last track started here plays with. */
  let playedOn = "";
  /** Tracks started so far: `loading` lasts until the latest of them is open. */
  let starts = 0;

  /** The latest "couldn't play": it goes once the core could start the track after all. */
  let playError = "";
  const couldNotPlay = (name: string, cause: Parameters<typeof errorText>[0]) => (error = playError = t("err.play", { name, error: errorText(cause) }));

  /** Starts entry `i`; false when it couldn't be. */
  async function playIndex(i: number, startAt = 0, paused = false): Promise<boolean> {
    if (i < 0 || i >= queue.length || !selected) return false;
    const mine = ++starts;
    loading = true;
    testing = false;
    try {
      // Not before the core has the outputs in Bit-perfect mode (see `sendBitPerfect`).
      await bitPerfectSends;
      await fixedVolumeSends;
      await api.setQueue(paths, i, knownRev);
      const [uid, access] = [selected, accessExclusive];
      now = await api.playFile(queue[i], uid, access, startAt, dop, i, paused);
      playedOn = `${uid}|${access}`;
      knownRev = now.rev;
      index = i;
      ended = false;
      waiting = null;
      // (Where it starts, until the next look at the core says more: not where the track before was.)
      status = { ...status, active: true, paused, finished: false, position: startAt, duration: now.duration };
      error = null;
      sweepKey++;
      return true;
    } catch (e) {
      couldNotPlay(labelOf(queue[i]), e);
      // Waiting to resume, the place stays; another entry that didn't start waits in its stead.
      if (waiting && (i !== index || queue[i] !== waiting.track.path)) waitAt(i);
      index = i;
      // The output refused it in mid-track, and the core let the track go for the try: it waits
      // at its place, for Play or for its output to come back.
      if (!waiting && startAt > 0) {
        await lookNow();
        if (mine === starts && !status.active && index === i) {
          waiting = { position: startAt, track: now?.path === queue[i] ? now : trackOf(queue[i]) };
          now = null;
        }
      }
      return false;
    } finally {
      if (mine === starts) loading = false;
    }
  }

  async function addPaths(paths: string[]) {
    const expanded = await api.expandPaths(paths);
    if (!expanded.length) {
      error = t("err.noAudio");
      return;
    }
    // Tracks of an album ripped to one file get their names from its CUE sheet.
    remember(expanded.flatMap((f) => (f.title ? [{ path: f.path, title: f.title, artist: f.artist }] : [])));
    const files = expanded.map((f) => f.path);
    const first = queue.length;
    append(files);
    if (!waiting && (!status.active || status.finished)) await playIndex(first);
  }

  async function pickFiles() {
    if (!inTauri) return addPaths(["/Music/Miles Davis/Kind of Blue/01 So What.flac", "/Music/Miles Davis/Kind of Blue/02 Freddie Freeloader.flac", "/Music/Miles Davis/Kind of Blue/03 Blue in Green.dsf"]);
    const { open } = await import("@tauri-apps/plugin-dialog");
    if (isIOS) {
      // The Files app knows no type for DSF/DFF, so ask for any file and filter afterwards.
      // The picker hands over temporary copies: keep them in the app's music folder.
      const picked = await open({ multiple: true });
      if (!picked) return;
      try {
        await addPaths(await api.importFiles(Array.isArray(picked) ? picked : [picked]));
      } catch (e) {
        error = t("err.addFiles", { error: errorText(e) });
      }
      return;
    }
    const picked = await open({ multiple: true, filters: [{ name: t("dialog.audio"), extensions: [...AUDIO_EXTENSIONS, ...ARCHIVE_EXTENSIONS] }] });
    if (picked) await addPaths(Array.isArray(picked) ? picked : [picked]);
  }

  /** Add to the end of the queue — of a shuffled one too: what was just added plays last. */
  function append(paths: string[]) {
    // (Added to an empty queue: a new one, not the one a library page started.)
    if (!queue.length) playedFrom = null;
    // (Added to, the queue is the listener's: it stops at its end.)
    if (paths.length) markPlayOnTail(null);
    appendAll(queue, paths);
    appendAll(straight, paths.map(() => nextPlace++));
  }

  function replaceQueue(paths: string[]) {
    queue = [...paths];
    straight = paths.map((_, i) => i);
    nextPlace = paths.length;
  }

  /** Put the queue in `order` (indices into the present one); the playing track stays the playing track. */
  function reorder(order: number[]) {
    const [paths, places] = [$state.snapshot(queue), straight];
    queue = order.map((i) => paths[i]);
    straight = order.map((i) => places[i]);
    if (index >= 0) index = order.indexOf(index);
  }

  /** Replace the queue with `paths` and play from `start` (library "Play"). With shuffle on, the rest follows in a random order.
   *  `from`: where in the library it was started (null: elsewhere, streaming say). `playOn`: a
   *  folder's tracks in the order shown, which go on into the next folder; anything else stops at its end. */
  async function playPaths(paths: string[], start: number, from: PlayedFrom | null = null, playOn = false) {
    playedFrom = from;
    markPlayOnTail(playOn ? (paths.at(-1) ?? null) : null);
    replaceQueue(paths);
    if (shuffle) {
      index = -1;
      reorder(shuffledOrder(queue.length, start));
      start = 0;
    }
    await playIndex(start);
  }

  /** Replace the queue with `paths` in a random order and play it (library "Shuffle"): shuffle switches on. */
  async function playShuffled(paths: string[], from: PlayedFrom | null = null) {
    if (!paths.length) return;
    playedFrom = from;
    markPlayOnTail(null);
    shuffle = true;
    replaceQueue(paths);
    index = -1;
    reorder(shuffledOrder(queue.length, -1));
    // Before the first track opens: volume levelling treats a shuffled queue track by track.
    await api.setPlayModes(true, repeat).catch(() => {});
    await playIndex(0);
  }

  /** Shuffle the queue around the playing track, or put it back in the order it was added in. Playback goes on. */
  async function setShuffle(on: boolean) {
    if (on === shuffle) return;
    // The backend may have moved on to the next track a moment ago: go by what plays now.
    await catchUp();
    shuffle = on;
    reorder(on ? shuffledOrder(queue.length, index) : straightOrder(straight));
  }

  /** Append to the queue; start playing if nothing is (and no track waits to resume: what is added
   *  waits behind it). */
  async function enqueue(paths: string[]) {
    const first = queue.length;
    append(paths);
    if (!waiting && (!status.active || status.finished)) await playIndex(first);
  }

  function removeAt(i: number) {
    queue.splice(i, 1);
    straight.splice(i, 1);
    if (!queue.length) playedFrom = null;
    if (i < index) index--;
    else if (i !== index) return;
    else if (waiting && queue.length) {
      // The next one waits in its place (the one before, when it was the last).
      waitAt(Math.min(i, queue.length - 1));
    } else {
      if (!waiting) api.stop();
      waiting = null;
      now = null;
      index = -1;
    }
  }

  function clearQueue() {
    api.stop();
    emptyQueue();
    now = null;
  }

  function emptyQueue() {
    replaceQueue([]);
    playedFrom = null;
    markPlayOnTail(null);
    index = -1;
    waiting = null;
  }

  // ---- where listening stopped, kept for the next start (resume.ts) ------------------------------
  /** What the queue knows of the track at `path`: nothing is opened for it. */
  function trackOf(path: string): Shown {
    const l = labels[path];
    return { path, title: labelOf(path), artist: l?.artist ?? null, album: l?.album ?? null, year: null, cover: null, duration: l?.duration ?? 0 };
  }

  /** The queue's entry `i` waits to resume now, from its start. */
  function waitAt(i: number) {
    index = i;
    waiting = { position: 0, track: trackOf(queue[i]) };
    void describeWaiting();
  }

  /** The names and the cover of the track that waits, from the library, when its cover wasn't kept
   *  with it. */
  async function describeWaiting() {
    const path = waiting?.track.path;
    if (!path || waiting?.track.cover || isRemoteTrack(path)) return;
    try {
      const found = (await api.libraryTracks()).find((t) => t.path === path);
      const album = found && (await api.libraryAlbums()).find((a) => a.id === found.albumId);
      if (!found || waiting?.track.path !== path) return;
      const { title, artist, year } = found;
      waiting = { ...waiting, track: { path, title, artist, album: found.album, year, cover: album?.hasCover ? coverUrl(album.id) : null, duration: found.duration || waiting.track.duration } };
    } catch {
      // (It keeps the queue's name.)
    }
  }

  const places = new PlaceStore(databaseShelf());
  /** How often the place is kept while music plays (ms): the app can be ended without a word. */
  const KEEP_EVERY = 10_000;
  /** Not before the last start's place was looked for: this start would overwrite it. */
  let keeping = false;
  /** A blind test has the player, until what it interrupted plays on. */
  let blindTest = false;
  let keptQueue: SavedQueue | null = null;

  /** Keep the place as it stands. Not while a track starts, nor while the channel check or a blind
   *  test has the player: the state is then not the queue's track's (the place was kept as the
   *  test took over, and stays so). */
  function keep() {
    if (keeping && !loading && !testing && !advancing && !blindTest) places.save(placeNow());
  }

  function placeNow(): SavedPlace | null {
    const loaded = now && status.active && !status.finished ? now.path : null;
    const spot = spotToKeep(paths, index, { waiting, loaded, ended, position: status.position, duration: status.duration || now?.duration });
    if (!spot) return null;
    if (keptQueue?.paths !== paths) keptQueue = { paths, straight: [...straight], nextPlace, labels: labelsOf(paths) };
    const path = paths[spot.index];
    const { title, artist, album, year, cover, duration } = [now, waiting?.track].find((t) => t?.path === path) ?? trackOf(path);
    return { queue: keptQueue, index: spot.index, position: spot.position, track: { path, title, artist, album, year, cover, duration: spot.duration || duration } };
  }

  /** What the place is kept again for when it changes, with the queue and the place waited at: not
   *  the position, which moves at every look at the core (a seek keeps it itself). */
  let placeKey = $derived([index, now?.rev, status.active, status.paused, status.finished, loading, testing].join());
  $effect(() => {
    void [paths, waiting, placeKey];
    untrack(keep);
  });
  let playing = $derived(status.active && !status.paused && !testing);
  $effect(() => {
    if (!playing) return;
    const timer = setInterval(async () => {
      // (With the window hidden the last look at the core can be seconds old.)
      if (document.visibilityState === "hidden") await lookNow();
      keep();
    }, KEEP_EVERY);
    return () => clearInterval(timer);
  });

  /** At the start: the queue left last time comes back, its track waiting at its place, and from
   *  then on the place is kept as it changes. Nothing is opened. What was queued or started
   *  meanwhile wins, and so does a core that plays something else; one that plays this very track
   *  (the page was loaded again) gets its queue back, and nothing waits. */
  async function comeBack() {
    const [saved, core] = await Promise.all([places.load(), api.status().catch(() => null)]);
    const live = core?.active ? await api.nowPlaying().catch(() => null) : null;
    if (saved && !queue.length && !loading && (!core?.active || live?.path === saved.queue.paths[saved.index])) {
      const { paths, labels } = saved.queue;
      remember(Object.entries(labels).map(([path, l]) => ({ ...l, path })));
      queue = [...paths];
      ({ straight, nextPlace } = saved.queue);
      index = saved.index;
      if (live) [now, knownRev] = [live, live.rev];
      else waiting = { position: saved.position, track: saved.track ?? trackOf(paths[index]) };
    }
    keeping = true;
    keep();
    await describeWaiting();
    await dropGoneEntries();
  }

  /** The library has looked through its folders at this start, and the queue gone by it. */
  let libraryLooked = false;
  /** Once it has, the queue that waits to resume loses the entries whose files are gone, quietly.
   *  Only while it waits: once something plays, the queue is the listener's, and a track that can't
   *  be found says so when it comes. */
  async function dropGoneEntries() {
    if (libraryLooked || !waiting) return;
    const before = paths;
    try {
      const { folders, skipped, scanning } = await api.libraryStatus();
      // (Asked again when the scan is over: the "library" event.)
      if (scanning) return;
      const tracks = await api.libraryTracks();
      // (Changed meanwhile: looked at as it is now.)
      if (paths !== before) return await dropGoneEntries();
      if (libraryLooked || !waiting || loading) return;
      libraryLooked = true;
      const left = dropGone(before, straight, index, stillThere(folders, skipped, tracks.map((t) => t.path)));
      if (!left) return emptyQueue();
      if (left.paths.length === before.length) return;
      queue = left.paths;
      straight = left.straight;
      if (left.same) index = left.index;
      else waitAt(left.index);
    } catch {
      // (Nothing is known to be gone.)
    }
  }

  // ---- folders played through (playOn.ts) ------------------------------------------------------
  /** The queue goes on into the next folder now: its last track plays, as a folder put it there.
   *  (Not while a track starts: a queue just replaced still has the old one's index until the new
   *  one plays, and that may point at the new queue's last entry.) */
  let playOnNow = $derived(
    playsOn(folderPlayOn, index, queue, playOnTail, repeat, shuffle) &&
      !loading && !testing && !abx.request && (waiting ? !status.active : status.active && !status.finished && now?.path === queue[index]),
  );
  $effect(() => {
    // (Asked again if the queue changes while the next folder is looked for.)
    void queue.length;
    if (playOnNow) untrack(() => void playOn());
  });
  let playOnAsks = 0;
  /** The next folder after the queue's last track, added as that track starts: the engine has it
   *  to open ahead, with no gap. One folder at a time, and only if the queue is still as it was
   *  when the next one was looked for. */
  async function playOn() {
    const mine = ++playOnAsks;
    const [last, length] = [playOnTail, queue.length];
    if (last === null) return;
    const next = await folderAfter(last).catch(() => null);
    if (!next || mine !== playOnAsks || !playOnNow || playOnTail !== last || queue.length !== length) return;
    append(next.paths);
    markPlayOnTail(next.paths.at(-1) ?? null);
    // (Its tracks' covers lead into the Folders section; the earlier folders' to their albums, as
    // anything else in the queue does.)
    playedFrom = { kind: "folder", value: next.folder };
  }
  /** The folder after the track at `last`, by the tree the Folders section shows: the library as
   *  it stands, with the section's filters and order (Library.svelte's `lib.*` keys), in the
   *  app's language. Asked of the core each time: the library's screen may be closed, and a
   *  second copy of a big library isn't worth keeping for the one question an album. */
  async function folderAfter(last: string): Promise<PlayOnNext | null> {
    const [library, tracks] = await Promise.all([api.libraryStatus(), api.libraryTracks()]);
    const compare = collator().compare;
    const fav = load<unknown>("lib.favOnly", false) === true ? marks.fav : null;
    // (The queue kept can come back before the marks do: with the favourites alone shown, none
    // would follow.)
    if (fav) await marksLoadedOnce();
    const tree = libraryFolderTree(tracks, library.folders, load<unknown>("lib.hiResOnly", false) === true, fav, compare, () => false);
    return playOnAfter(tree, last, folderSortOf(load<unknown>("lib.folderSort", null)), compare);
  }

  // ---- a long queue is drawn through a window (see inSight.ts) ---------------------------------
  // "Play" on a row of the Tracks tab puts the whole library in the queue, and on a desktop
  // the queue is on screen all the time. Drawn whole, each entry cost some 20 KB (measured:
  // 30,000 tracks, 620 MB), whatever screen was open, until the queue was cleared. Only the
  // entries in sight are drawn, with a few more on either side; two empty ones hold the height
  // of the rest. A short queue is drawn whole.
  const Q_WINDOW_FROM = 200;
  /** Entries drawn beyond each edge of the screen, and the step the window moves by. */
  const Q_MARGIN = 40;
  const Q_STEP = 20;
  let queueEl = $state<HTMLOListElement>();
  let qHeight = $state(33);
  let qSpan = $state({ from: 0, to: 3 * Q_MARGIN });
  let qWindowed = $derived(queue.length > Q_WINDOW_FROM);
  let qFrom = $derived(qWindowed ? Math.max(0, Math.min(qSpan.from, queue.length - Q_STEP)) : 0);
  let qTo = $derived(qWindowed ? Math.min(Math.max(qSpan.to, qFrom + Q_STEP), queue.length) : queue.length);
  let qDrawn = $derived(qWindowed ? queue.slice(qFrom, qTo) : queue);

  /** Move the queue's window to the entries that are on screen now. */
  function placeQueue() {
    if (!queueEl || !qWindowed) return;
    // (The list scrolls within itself: its first entry starts that far above its own top.)
    const sight = rowsInSight(queueEl.getBoundingClientRect().top - queueEl.scrollTop, qHeight, Q_MARGIN, Q_STEP);
    if (sight.from !== qSpan.from || sight.to !== qSpan.to) qSpan = sight;
  }
  const placeQueueSoon = framed(placeQueue);

  $effect(() => {
    if (!qWindowed) return;
    const stop = onScrollOrResize(placeQueueSoon);
    return () => {
      stop();
      placeQueueSoon.cancel();
    };
  });

  // The queue changed, or came on screen (a phone shows it as a screen of its own): look
  // again where it stands.
  $effect(() => {
    void queue.length;
    void qHeight;
    void screen;
    if (qWindowed) placeQueueSoon();
  });

  $effect(() => {
    void screen;
    if (!qWindowed || !queueEl || !qDrawn.length) return;
    const h = pitchOf(queueEl.querySelectorAll(":scope > li:not(.rest)"));
    if (h > 0 && Math.abs(h - untrack(() => qHeight)) > 0.01) qHeight = h;
  });

  async function togglePause() {
    if (!status.active) {
      // (Waiting to resume, at its place.)
      if (queue.length) await playIndex(Math.max(index, 0), waiting?.position);
      return;
    }
    await api.setPaused(!status.paused);
  }
  /** Plays on what is paused or stopped; what plays plays on. */
  function playOnPaused() {
    if (!status.active) togglePause();
    else if (status.paused) api.setPaused(false);
  }

  /** To `seconds` into the track. Waiting to resume, the place moves, and no more: no sound. */
  function seek(seconds: number) {
    if (waiting && !status.active) waiting = seekWaiting(waiting, seconds);
    else api.seek(seconds).then(lookNow).then(keep, () => {});
  }
  function seekBy(seconds: number) {
    if (status.active || waiting) seek(Math.min(Math.max(seen.position + seconds, 0), seen.duration || Infinity));
  }

  /** With the queue on repeat its ends meet: next from the last track is the first, and back. */
  async function next() {
    if (index < queue.length - 1) await playIndex(index + 1);
    else if (repeat === "all" && queue.length) await playIndex(0);
  }

  async function prev() {
    if (status.position > 3 || (index <= 0 && repeat !== "all")) seek(0);
    else await playIndex(index > 0 ? index - 1 : queue.length - 1);
  }

  /** What a blind test interrupted: it plays on from there when the test is closed. */
  let interrupted: { path: string; index: number; position: number; paused: boolean; sleep: Status["sleep"] } | null = null;
  $effect(() => {
    if (!abx.request) return;
    untrack(() => {
      keep();
      blindTest = true;
      const playing = status.active && !status.finished && !testing && index >= 0 && index < queue.length;
      interrupted = playing ? { path: queue[index], index, position: status.position, paused: status.paused, sleep: status.sleep } : null;
      outputs.testBegins();
    });
  });

  async function endAbx() {
    const was = interrupted;
    interrupted = null;
    abx.request = null;
    try {
      await api.abxStop().catch(() => {});
      // (Its output went meanwhile: it waits, paused, on the one that took its place.)
      const outputGone = await outputs.testEnded();
      // (Closed before the test had taken the output: the music never stopped.)
      if (!was || queue[was.index] !== was.path) return;
      const s = await api.status();
      if (s.active) return;
      // (The sleep timer's time came during the test: the music doesn't start again after it.)
      await playIndex(was.index, was.position, was.paused || outputGone || ranOut(was.sleep, s.sleep));
    } finally {
      blindTest = false;
    }
  }

  async function channelTest() {
    try {
      await bitPerfectSends;
      await fixedVolumeSends;
      keep();
      const signal = await api.channelTest(selected);
      testing = true;
      error = null;
      sweepKey++;
      now = {
        path: "", title: t("test.title"), artist: t("test.subtitle"),
        album: null, year: null, cover: null, channels: 2, duration: 3, deviceName, signal, rev: knownRev,
      };
    } catch (e) {
      error = t("err.test", { error: errorText(e) });
    }
  }

  /** Apply processing settings to output `uid` (the picked one unless said) and keep them as
   *  its own; a track playing there continues in place with the new chain. */
  async function applyDsp(next: DspSettings, uid = selected) {
    // No output at all: nothing to apply them to.
    if (!uid) return;
    const key = keyOf(uid);
    const before = dspOf(key);
    if (key === selectedKey) {
      if (next.upsampleFilter !== before.upsampleFilter || next.upsampleTaps !== before.upsampleTaps) filterStepped = null;
      if (next.dsdOut !== before.dsdOut || next.dsdOrder !== before.dsdOrder) dsdStepped = null;
    }
    try {
      const res = await api.setDsp(uid, next);
      // An output that has only ever had the defaults gets no entry: nothing to copy from it.
      if (dspByDevice[key] || !sameDsp(next, DSP_DEFAULTS)) storeDsp(key, next);
      // The impulse response shown is the picked output's (it may have changed meanwhile).
      if (keyOf(selected) === key) ir = res.convolution;
      if (res.signal && now && !testing) {
        now = { ...now, signal: res.signal };
        sweepKey++;
      }
      error = null;
    } catch (e) {
      error = t("err.dsp", { error: errorText(e) });
      // An unreadable impulse response shouldn't take the rest of the settings down with it.
      if (next.convolution && next.convolution !== before.convolution) return;
      if (next.convolution) await applyDsp({ ...next, convolution: null }, uid);
    }
  }

  /** Copy another output's processing (not its EQ) to the picked one. */
  function copyDspFrom(key: string) {
    const from = dspByDevice[key];
    if (from) applyDsp({ ...DSP_DEFAULTS, ...$state.snapshot(from.settings) });
  }

  async function pickIr() {
    if (!inTauri) return applyDsp({ ...dsp, convolution: "/Users/me/REW/Room correction 48k.wav" });
    const { open } = await import("@tauri-apps/plugin-dialog");
    const picked = await open({ multiple: false, ...(isIOS ? {} : { filters: [{ name: t("dialog.ir"), extensions: ["wav", "flac", "aif", "aiff", "caf"] }] }) });
    if (typeof picked === "string") await applyDsp({ ...dsp, convolution: picked });
  }

  /** The EQ changed playback (restarted it): show the new signal path. */
  function eqSignal(signal: import("$lib/api").Signal) {
    if (now && !testing) {
      now = { ...now, signal };
      sweepKey++;
    }
  }

  /** Earlier versions had one EQ for every output: it becomes the EQ of the output that was picked
   *  when it was set up, connected now or not, as the processing settings do (see `legacyDsp`).
   *  On Android the saved uid says nothing after a replug: there it goes to the output picked now.
   *  The backend does this once; every later start it does nothing. Call with the device list in.
   *  Returns the output it went to (null: no output at all, nothing done). */
  async function adoptEq(): Promise<string | null> {
    const uid = launchDevice && !launchDevice.startsWith("android:") ? launchDevice : selected;
    if (!uid) return null;
    try {
      eqState = (await api.eqAdopt(uid)).state;
    } catch {}
    return uid;
  }

  /** The EQ state for the summaries; `owner` is the output `adoptEq` gave the earlier EQ to. */
  async function loadEq(owner: string | null) {
    try {
      // The versions before those kept one AutoEQ file: it becomes the first preset, playing on
      // the same output.
      if (legacyEqPath && inTauri) {
        const s = await api.eqState();
        if (!s.presets.length) await api.eqImportFile(legacyEqPath, owner).catch(() => null);
        // The old settings as they were, without the file: imported once.
        save("dsp", savedDsp);
      }
      eqState = await api.eqState();
    } catch {
      eqState = null;
    }
  }

  // The macOS menu bar follows the UI language.
  const MENU_KEYS = ["about", "services", "hide", "hideOthers", "showAll", "quit", "edit", "undo", "redo", "cut", "copy", "paste", "selectAll", "view", "fullscreen", "window", "minimize", "zoom", "close"];
  $effect(() => {
    void i18n.locale;
    if (!isMac || !inTauri) return;
    const labels = Object.fromEntries(MENU_KEYS.map((k) => [`menu.${k}`, t(`menu.${k}`, { app: "BitSpring" })]));
    api.setMenuLabels(labels).catch(() => {});
  });

  // Mirror the queue to the backend, which starts the next track by itself.
  $effect(() => {
    api.setQueue(paths, index < 0 ? null : index, knownRev);
  });

  // The backend decides what follows a track that ends, so it knows how the keys stand.
  $effect(() => {
    save("shuffle", shuffle);
    save("repeat", repeat);
    api.setPlayModes(shuffle, repeat).catch(() => {});
  });

  /** The processor couldn't keep up and the backend moved to a cheaper upsampling filter, already
   *  playing: take it into the settings of the output it played on, as they are kept (not sent
   *  back: nothing to restart). The panel says why only if that output is the picked one. */
  function adoptFilterStep(step: FilterStep | null) {
    if (!step || step.seq === stepSeen) return;
    stepSeen = step.seq;
    const cur = dspOf(step.deviceKey);
    const next: DspSettings = { ...cur, upsampleFilter: step.filter, upsampleTaps: step.taps === 1048576 ? 1048576 : step.taps === 65536 ? 65536 : cur.upsampleTaps };
    storeDsp(step.deviceKey, next);
    if (step.deviceKey === selectedKey) filterStepped = { filter: step.filter, taps: step.taps };
    // The track restarted with it: show its new signal path.
    api
      .nowPlaying()
      .then((n) => {
        if (n && now && !testing && n.path === now.path) now = { ...now, signal: n.signal };
      })
      .catch(() => {});
  }

  /** The same for the DSD output: the backend went to a lower rate, the 5th-order modulator, or
   *  PCM, already playing. */
  function adoptDsdStep(step: DsdStep | null) {
    if (!step || step.seq === dsdStepSeen) return;
    dsdStepSeen = step.seq;
    const cur = dspOf(step.deviceKey);
    // A lower rate keeps the modulator, so a change of order means the order was the step. What
    // played before tells it (with the setting for a step taken while no page was there).
    const before = now?.signal.dsdOutOrder ?? cur.dsdOrder;
    const kind = step.dsdOut === null ? "off" : step.order !== null && step.order !== before ? "order" : "rate";
    const dsdOut = step.dsdOut === 64 || step.dsdOut === 128 || step.dsdOut === 256 ? step.dsdOut : null;
    const next: DspSettings = { ...cur, dsdOut, dsdOrder: step.order === 5 ? 5 : step.order === 7 ? 7 : cur.dsdOrder };
    storeDsp(step.deviceKey, next);
    if (step.deviceKey === selectedKey) dsdStepped = { dsdOut, order: step.order, kind };
    api
      .nowPlaying()
      .then((n) => {
        if (n && now && !testing && n.path === now.path) now = { ...now, signal: n.signal };
      })
      .catch(() => {});
  }

  /** Fetch the status; when the backend has moved on to another track by itself, show it. */
  async function catchUp() {
    status = await api.status();
    sleep = sleepFrom(status.sleep, performance.now(), sleep);
    if (!testing) ended = status.finished || (ended && !status.active);
    adoptFilterStep(status.filterStep);
    adoptDsdStep(status.dsdStep);
    if (status.nowRev === knownRev || loading) return;
    knownRev = status.nowRev;
    const n = await api.nowPlaying();
    if (n && !testing) {
      now = n;
      waiting = null;
      sweepKey++;
    }
    if (status.queueIndex !== null) index = status.queueIndex;
    if (status.advanceError) couldNotPlay(status.advanceError.name, status.advanceError.error);
    // (Refused before, after a long pause say: Play pressed again, and the core could start it.)
    else if (status.active && n && !testing && error === playError) error = null;
  }

  // Switching device or access mode mid-track: continue the same track on the new output.
  let lastOutput = untrack(() => `${selected}|${exclusive}`);
  let lastSelected = untrack(() => selected);
  $effect(() => {
    save("device", selected);
    save("exclusive", exclusive);
    untrack(outputChanged);
  });
  /** The output or the access mode may have changed: what plays follows, once for each change.
   *  The answer as `OutputHost.select` has it. */
  function outputChanged(): Promise<Place | null> {
    const key = `${selected}|${exclusive}`;
    if (key === lastOutput) return Promise.resolve(null);
    lastOutput = key;
    const moved = selected !== lastSelected;
    lastSelected = selected;
    adoptLegacyDsp();
    if (!exclusive) leaveWithoutExclusive();
    return switchOutput(selected, moved);
  }
  function selectOutput(uid: string): Promise<Place | null> {
    selected = uid;
    return outputChanged();
  }
  /** The output picked by hand: it stays the listener's choice (outputPlug.ts). */
  function pickDevice(uid: string) {
    outputs.picked(uid);
    deviceByHand = uid;
    save("deviceByHand", uid);
    selectOutput(uid);
  }
  /** Bumped on every switch of output: only the latest one goes on to restart the track. */
  let switches = 0;
  /** Another output (`moved`) or access mode: on another output, its own processing goes in
   *  first (the old output plays on meanwhile, untouched); then the track continues there. */
  async function switchOutput(uid: string, moved: boolean): Promise<Place | null> {
    const mine = ++switches;
    if (moved) {
      filterStepped = null;
      dsdStepped = null;
      await applyDsp(dspOf(keyOf(uid)), uid);
    }
    if (mine === switches) await trackOpened();
    if (mine === switches) await lookNow();
    // (It plays there already: opened there since, or never left, picked away and back at once.
    // A blind test begun meanwhile has the player.)
    if (mine !== switches || loading || abx.request || !trackLive() || playedOn === `${uid}|${accessExclusive}`) return null;
    // Same position, same pause state: switching outputs while paused stays paused.
    const at = { index, position: status.position, paused: status.paused };
    return (await playIndex(at.index, at.position, at.paused)) ? null : at;
  }

  // DoP switched for the current device: only a DSD track needs to restart, or any track while
  // DSD output is chosen (it goes as DoP too). Not on a switch of output, which restarts the
  // track itself once that output's settings are in.
  let lastDop = untrack(() => dop);
  let lastDopDevice = untrack(() => selected);
  $effect(() => {
    save("dopDevices", dopDevices);
    const sameDevice = selected === lastDopDevice;
    lastDopDevice = selected;
    if (dop !== lastDop) {
      lastDop = dop;
      if (sameDevice && untrack(() => status.active && !testing && index >= 0 && (now?.signal.dsdRate !== null || dsp.dsdOut !== null)))
        playIndex(index, untrack(() => status.position), untrack(() => status.paused));
    }
  });

  // ---- the sleep timer (sleepTimer.ts; it runs in the core) ----
  let sleep = $state.raw<SleepTimer | null>(null);
  /** The time left, counted down on the page's own clock: only what shows it is drawn again. */
  let sleepLeft = $state<string | null>(null);
  $effect(() => {
    const ends = sleep?.ends ?? null;
    if (ends === null) {
      sleepLeft = null;
      return;
    }
    let timer: ReturnType<typeof setTimeout> | undefined;
    const count = () => {
      const now = performance.now();
      const secs = secondsLeft(ends, now);
      sleepLeft = clock(secs);
      if (secs > 0) timer = setTimeout(count, untilNextSecond(ends, now));
    };
    count();
    return () => clearTimeout(timer);
  });
  /** What the timer is about to do, in words; null: none is set. */
  let sleepSays = $derived(sleep?.ends === null ? t("sleep.leftTrack") : sleepLeft === null ? null : t("sleep.left", { time: sleepLeft }));
  let sleepMenu = $state<{ x: number; y: number } | null>(null);
  function openSleepMenu(e: MouseEvent) {
    const r = (e.currentTarget as HTMLElement).getBoundingClientRect();
    sleepMenu = { x: r.left, y: r.top - 8 };
  }
  async function setSleep(minutes: number | null, endOfTrack = false) {
    sleepMenu = null;
    await api.setSleepTimer(minutes, endOfTrack).catch(() => {});
    await lookNow();
  }

  function onKey(e: KeyboardEvent) {
    // A blind test is open: the keys are its own.
    if (abx.request) return;
    const t = e.target as HTMLElement;
    // Handled already (an EQ band moved by the arrow keys), or typing in a field.
    if (e.defaultPrevented || t.tagName === "SELECT" || t.tagName === "TEXTAREA") return;
    // A menu's keys are its own (Space presses the item there, not pause).
    if (t.closest?.('[role="menu"]')) return;
    if (t.tagName === "INPUT" && (t as HTMLInputElement).type !== "range") return;
    // ⌘ on the Mac, Ctrl elsewhere — as in Music and most players.
    const mod = isMac ? e.metaKey && !e.ctrlKey : e.ctrlKey && !e.metaKey;
    if (e.code === "Space") {
      e.preventDefault();
      // Held down, the key repeats: one press, one toggle.
      if (!e.repeat) togglePause();
    } else if (mod && !e.altKey && (e.key === "ArrowRight" || e.key === "ArrowLeft")) {
      // Next / previous track (the buttons' own rules: previous restarts past 3 s).
      e.preventDefault();
      if (e.repeat || testing) return;
      if (e.key === "ArrowRight") next();
      else if (shown) prev();
    } else if (e.metaKey || e.ctrlKey) {
      // Leave the system's and the menu's shortcuts alone.
      return;
    } else if (e.key === "ArrowRight" && (status.active || waiting)) {
      seekBy(10);
    } else if (e.key === "ArrowLeft" && (status.active || waiting)) {
      seekBy(-10);
    } else if (e.altKey || e.repeat) {
      return;
    } else if (letter(e, "l") && shown && !testing) {
      lyricsOn = !lyricsOn;
      screen = "player";
    } else if (letter(e, "f") && canMark) {
      toggleFavorite();
    } else if (letter(e, "s")) {
      setShuffle(!shuffle);
    } else if (letter(e, "r")) {
      repeat = nextRepeat(repeat);
    }
  }
  /** The track on show can carry the listener's heart (a file; not the channel test, not a
   *  streaming track). */
  let canMark = $derived(!!shown && !testing && markable(shown.path));
  let isFavorite = $derived(canMark && marks.fav(shown!.path));
  function toggleFavorite() {
    if (canMark) setFavorite(shown!.path, !isFavorite);
  }
  /** A one-letter shortcut: the letter typed, or its key where the keyboard types another script (Cyrillic, Greek…). */
  function letter(e: KeyboardEvent, l: string): boolean {
    return /^[a-z]$/i.test(e.key) ? e.key.toLowerCase() === l : e.code === `Key${l.toUpperCase()}`;
  }

  onMount(() => {
    // First, before anything can start a track: the outputs in Bit-perfect mode (a track can't
    // start with their processing). A failure leaves the core's default, none.
    sendBitPerfect($state.snapshot(bitPerfectOutputs));
    // Restore last session's processing (also loads and validates the impulse response): the
    // devices first, so the picked output and whose settings to send are known (and the
    // earlier versions' settings have become its own), and with a step down the backend took
    // while no page was there to see it.
    (async () => {
      await refreshDevices();
      // The EQ of an earlier version needs the device list too; nothing here waits for it.
      void adoptEq()
        .then(loadEq)
        .finally(() => (eqAdopted = true));
      const s = await api.status().catch(() => null);
      if (s) {
        adoptFilterStep(s.filterStep);
        adoptDsdStep(s.dsdStep);
      }
      await applyDsp(untrack(() => dsp));
      dspPushed = true;
      startedUp();
    })();
    void comeBack();
    refreshStreaming();
    if (!untrack(() => fades)) api.setFades(false).catch(() => {});
    if (untrack(() => crossfade) > 0) api.setCrossfade(untrack(() => crossfade)).catch(() => {});
    loadRemote();
    loadMarks();
    const stopUpdateChecks = startUpdateChecks();
    // The player's state is asked for often only while music plays and the window is seen (the
    // position, the lamp); at rest every few seconds, and seldom while the window is hidden.
    // What the player changes by itself (the next track, the end of the queue, a device gone)
    // comes at once as a "player" event in between. Asking four times a second at rest kept the
    // web view busy for nothing (issue 48: steady traffic between the app and its web view).
    const pollEvery = () =>
      document.visibilityState === "hidden"
        ? POLL_HIDDEN
        : loading || testing || advancing || (status.active && (!status.paused || status.buffering))
          ? POLL_PLAYING
          : POLL_IDLE;
    let pollTimer: ReturnType<typeof setTimeout> | undefined;
    let polling = false;
    let pollAgain = false;
    let stopped = false;
    async function poll() {
      clearTimeout(pollTimer);
      // (One at a time: asked for while one runs, another follows it at once.)
      if (polling) {
        pollAgain = true;
        return;
      }
      polling = true;
      try {
        // The backend moved on to the next track (or stopped at one it couldn't play).
        await catchUp();
        // The output is gone (a DAC unplugged, the iPhone's route changed): the one that takes
        // its place is picked, and the track waits there, paused.
        const outputError = status.error && JSON.stringify(status.error);
        if (outputError && outputError !== lastOutputError) void outputs.changed([], status.error?.code === "deviceUnplugged");
        lastOutputError = outputError;
        if (status.finished && testing && !advancing) {
          advancing = true;
          testing = false;
          await api.stop();
          now = null;
          // (What waits to resume waits on.)
          if (index >= 0 && !waiting) await playIndex(index);
          advancing = false;
        }
      } catch {
        // (Asked again at the next turn.)
      } finally {
        polling = false;
      }
      if (stopped) return;
      if (pollAgain) {
        pollAgain = false;
        poll();
      } else pollTimer = setTimeout(poll, pollEvery());
    }
    poll();
    // Back in sight: the state at once, not at the end of the slow wait.
    const onVisibility = () => document.visibilityState === "visible" && poll();
    document.addEventListener("visibilitychange", onVisibility);

    let unlisten: (() => void) | undefined;
    /** What the core tells of (and a browser's stand-in: mock.ts). */
    const heard = [
      // A mark made without the window (the phone remote, the API, a scan): show it.
      listenTo("marks", () => loadMarks()),
      // A scan of the library is over (or began).
      listenTo("library", () => dropGoneEntries()),
      // The player changed by itself: its state now (see the polling above).
      listenTo("player", () => poll()),
      // A DAC plugged in or pulled out.
      listenTo<{ arrived: string[] }>("outputs", ({ arrived }) => outputs.changed(arrived)),
      // The phone remote and the system's player: their commands, carried out like the window's
      // own buttons.
      listenTo<RemoteCommand>("remote", (c) => {
        if (c.kind === "toggle") togglePause();
        // (The API's own: play and pause that say which, and stop.)
        else if (c.kind === "resume") playOnPaused();
        else if (c.kind === "pause") {
          if (status.active && !status.paused) api.setPaused(true);
        } else if (c.kind === "stop") {
          api.stop();
          now = null;
        } else if (c.kind === "next") next();
        else if (c.kind === "prev") prev();
        else if (c.kind === "shuffle") setShuffle(c.on ?? !shuffle);
        else if (c.kind === "repeat") repeat = c.mode ?? nextRepeat(repeat);
        else if (c.kind === "seek") seek(c.secs);
        else if (c.kind === "jump") playIndex(c.index);
        else if (c.kind === "play") playPaths(c.paths, c.index);
        else if (c.kind === "enqueue") enqueue(c.paths);
      }),
    ];
    let stopGamepad: (() => void) | undefined;
    // Linux: a game controller drives the window.
    if (inTauri && isLinux) {
      startGamepad({
        toggle: () => togglePause(),
        next: () => next(),
        prev: () => {
          if (shown) prev();
        },
        seekBy,
      }).then((stop) => (stopGamepad = stop));
    }
    if (inTauri) {
      import("@tauri-apps/api/webview").then(async ({ getCurrentWebview }) => {
        unlisten = await getCurrentWebview().onDragDropEvent((ev) => {
          const p = ev.payload;
          if (p.type === "enter" || p.type === "over") dragOver = true;
          else if (p.type === "leave") dragOver = false;
          else if (p.type === "drop") {
            dragOver = false;
            addPaths(p.paths);
          }
        });
      });
    }
    return () => {
      stopped = true;
      clearTimeout(pollTimer);
      document.removeEventListener("visibilitychange", onVisibility);
      stopUpdateChecks();
      unlisten?.();
      for (const h of heard) h.then((stop) => stop());
      stopGamepad?.();
    };
  });
</script>

<svelte:window onkeydown={onKey} />

{#if look.value === "glass"}
  <!-- The glass look's backdrop: the playing album's cover, blurred down to its colours. -->
  <div class="ambient" aria-hidden="true" use:backdrop={backdropCover}>
    <i class="halo bp" class:on={signalState === "bp"}></i>
    <i class="halo dsp" class:on={signalState === "dsp"}></i>
  </div>
{/if}

<div class="app" class:drag-over={dragOver} class:sig-bp={signalState === "bp"} class:sig-dsp={signalState === "dsp"}>
  <!-- Translations differ by up to ~150px here: when the row doesn't fit, the wordmark goes
       first, then the enhancers' state; the device name ellipsizes last. -->
  <header data-tauri-drag-region class:mac={isMac} class:chrome-right={isMac && i18n.system.dir === "rtl"} use:fitRow={["no-wordmark", "no-enh-state"]}>
    <span class="wordmark" data-tauri-drag-region>BitSpring</span>
    <nav class="tabs" aria-label={t("nav.screens")} use:liquidPill={screen}>
      <!-- data-label: the same words in the chosen tab's bold, to keep each tab's width (see .tabs button::after) -->
      <button class:sel={screen === "player"} aria-current={screen === "player" ? "page" : undefined} data-label={t("nav.player")} onclick={() => openTab("player")}>{t("nav.player")}</button>
      <button class:sel={screen === "library"} aria-current={screen === "library" ? "page" : undefined} data-label={t("nav.library")} onclick={() => openTab("library")}>{t("nav.library")}</button>
      {#if streaming?.available}
        <button class:sel={screen === "streaming"} aria-current={screen === "streaming" ? "page" : undefined} data-label={t("nav.streaming")} onclick={() => openTab("streaming")}>{t("nav.streaming")}</button>
      {/if}
      <!-- (media servers and shared folders: in every build, store builds too) -->
      <button class:sel={screen === "network"} aria-current={screen === "network" ? "page" : undefined} data-label={t("nav.network")} onclick={() => openTab("network")}>{t("nav.network")}</button>
      <button class:sel={screen === "eq"} aria-current={screen === "eq" ? "page" : undefined} data-label={t("nav.eq")} onclick={() => openTab("eq")}>{t("nav.eq")}</button>
    </nav>
    <div class="controls">
      <Enhancers settings={dsp} bypassed={bitPerfectMode} onbypassoff={() => setBitPerfectMode(false)} {eqName} {ir} track={now && !testing ? { path: now.path, title: now.title } : null} signal={now && !testing ? now.signal : null} load={status.load} stepped={filterStepped} {dsdStepped} device={dspDeviceName} others={dspOthers} onchange={(s) => applyDsp(s)} oncopy={copyDspFrom} onopeneq={() => (screen = "eq")} />
      <DevicePicker {devices} {selected} onpick={pickDevice} bind:exclusive bind:dopDevices bind:fixedVolumeOutputs bind:open={pickerOpen} bitPerfect={{ offer: bpOffer, on: bitPerfectMode }} onbitperfect={setBitPerfectMode} playing={liveRate} dsdEncoded={!!now?.signal.dsdOut} onrefresh={() => refreshDevices(true)} onchanneltest={channelTest} />
      <RemoteButton />
      <button class="trigger gear" class:open={screen === "settings"} onclick={toggleSettings} aria-pressed={screen === "settings"} aria-label={t("settings.label")} title={t("settings.label")}>
        <svg width="16" height="16" viewBox="0 0 16 16" aria-hidden="true">
          <path
            d="M6.9 1.5h2.2l.4 1.8 1.2.5 1.6-1 1.5 1.5-1 1.6.5 1.2 1.8.4v2.2l-1.8.4-.5 1.2 1 1.6-1.5 1.5-1.6-1-1.2.5-.4 1.8H6.9l-.4-1.8-1.2-.5-1.6 1-1.5-1.5 1-1.6-.5-1.2-1.8-.4V6.9l1.8-.4.5-1.2-1-1.6 1.5-1.5 1.6 1 1.2-.5z"
            fill="none"
            stroke="currentColor"
            stroke-width="1.3"
            stroke-linejoin="round"
          />
          <circle cx="8" cy="8" r="2.2" fill="none" stroke="currentColor" stroke-width="1.3" />
        </svg>
      </button>
    </div>
  </header>

  <aside class="queue" class:show={screen === "queue"} aria-label={t("nav.queue")}>
    <div class="q-head">
      <h2>{t("nav.queue")}</h2>
      {#if queue.length}
        <span class="q-tools">
          <AddToPlaylist compact label={t("pl.saveQueue")} entries={queueEntries} />
          <button class="q-clear" onclick={clearQueue}>{t("queue.clear")}</button>
        </span>
      {/if}
    </div>

    {#if queue.length}
      <ol class="q-list" bind:this={queueEl} style:--q-digits={String(queue.length).length}>
        {#if qFrom > 0}<li class="rest" aria-hidden="true" style:height="{qFrom * qHeight}px"></li>{/if}
        {#each qDrawn as path, k (path + (qFrom + k))}
          {@const i = qFrom + k}
          <li class:current={i === index} aria-setsize={qWindowed ? queue.length : undefined} aria-posinset={qWindowed ? i + 1 : undefined}>
            <button class="q-item" onclick={() => playIndex(i)} title={labels[path]?.artist ? `${labels[path].artist} — ${labelOf(path)}` : path}>
              <span class="q-n num">{i + 1}</span>
              <span class="q-name">{labelOf(path)}</span>
            </button>
            <button class="q-remove" onclick={() => removeAt(i)} aria-label={t("queue.remove", { name: labelOf(path) })}>
              <svg width="10" height="10" viewBox="0 0 10 10" aria-hidden="true"><path d="M1 1l8 8M9 1l-8 8" stroke="currentColor" stroke-width="1.5" /></svg>
            </button>
          </li>
        {/each}
        {#if qTo < queue.length}<li class="rest" aria-hidden="true" style:height="{(queue.length - qTo) * qHeight}px"></li>{/if}
      </ol>
    {:else}
      <p class="q-empty">{t(isAndroid ? "queue.emptyAndroid" : isIOS ? "queue.emptyIos" : "queue.empty")}</p>
    {/if}

    <!-- Android's file picker hands out content:// links, not files: music comes via the Music folder. -->
    {#if !isAndroid}<button class="q-add" onclick={pickFiles}>{t("common.addFiles")}</button>{/if}
  </aside>

  {#snippet transport()}
    <!-- transport keys keep their tape direction in right-to-left languages -->
    <div class="keys" dir="ltr">
      <button class="key mode fav-key" class:on={isFavorite} onclick={toggleFavorite} aria-pressed={isFavorite} aria-label={t(isFavorite ? "fav.remove" : "fav.add")} title={hint(t(isFavorite ? "fav.remove" : "fav.add"), "F") ?? t(isFavorite ? "fav.remove" : "fav.add")} disabled={!canMark}>
        {#key shown?.path}<Heart on={isFavorite} size={18} beats />{/key}
      </button>
      <button class="key mode shuffle-key" class:on={shuffle} onclick={() => setShuffle(!shuffle)} aria-pressed={shuffle} aria-label={t("common.shuffle")} title={hint(t("common.shuffle"), "S") ?? t("common.shuffle")} disabled={testing}>
        <!-- two lines that trade places -->
        <svg width="18" height="18" viewBox="0 0 22 22" aria-hidden="true"><path d="M3 6.5h3.2c1.6 0 2.7.7 3.6 2.1l2.4 3.8c.9 1.4 2 2.1 3.6 2.1H19M3 14.5h3.2c1.2 0 2.1-.4 2.9-1.4M12.9 7.9c.8-1 1.7-1.4 2.9-1.4H19M16.5 4L19 6.5 16.5 9M16.5 12l2.5 2.5-2.5 2.5" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round" /></svg>
      </button>
      <button class="key" onclick={prev} aria-label={t("common.prev")} title={hint(t("common.prev"), `${modKey}←`)} disabled={!shown || testing}>
        <svg width="18" height="18" viewBox="0 0 22 22" aria-hidden="true"><path d="M6 4v14M18 4L8 11l10 7z" fill="currentColor" stroke="currentColor" stroke-width="1.5" stroke-linejoin="round" /></svg>
      </button>
      <button class="play" onclick={togglePause} aria-label={t(status.active && !status.paused ? "common.pause" : "common.play")} title={hint(t(status.active && !status.paused ? "common.pause" : "common.play"), t("keys.space"))} disabled={loading || (!now && !queue.length)}>
        {#if status.active && !status.paused}
          <svg width="24" height="24" viewBox="0 0 26 26" aria-hidden="true"><rect x="6" y="5" width="5" height="16" rx="1" fill="currentColor" /><rect x="15" y="5" width="5" height="16" rx="1" fill="currentColor" /></svg>
        {:else}
          <svg width="24" height="24" viewBox="0 0 26 26" aria-hidden="true"><path d="M8 4.5v17l14-8.5z" fill="currentColor" /></svg>
        {/if}
      </button>
      <button class="key" onclick={next} aria-label={t("common.next")} title={hint(t("common.next"), `${modKey}→`)} disabled={testing || !canNext}>
        <svg width="18" height="18" viewBox="0 0 22 22" aria-hidden="true"><path d="M16 4v14M4 4l10 7-10 7z" fill="currentColor" stroke="currentColor" stroke-width="1.5" stroke-linejoin="round" /></svg>
      </button>
      <button class="key mode repeat-key" class:on={repeat !== "off"} onclick={() => (repeat = nextRepeat(repeat))} aria-label={t(`repeat.${repeat}`)} title={hint(t(`repeat.${repeat}`), "R") ?? t(`repeat.${repeat}`)} disabled={testing}>
        <!-- a loop; with a 1 inside when it is the one track that repeats -->
        <svg width="18" height="18" viewBox="0 0 22 22" aria-hidden="true"><path d="M4 10V8.5a3 3 0 0 1 3-3h10M14.5 3L17 5.5 14.5 8M18 12v1.5a3 3 0 0 1-3 3H5M7.5 14L5 16.5 7.5 19" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round" />{#if repeat === "one"}<path d="M9.9 9.4l1.7-1.2v5.7" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round" />{/if}</svg>
      </button>
      <span class="end-keys">
        <button
          class="key mode lyr-key"
          class:on={showLyrics}
          onclick={() => (lyricsOn = !lyricsOn)}
          aria-pressed={showLyrics}
          aria-label={t(showLyrics ? "lyrics.hide" : "lyrics.show")}
          title={`${t(showLyrics ? "lyrics.hide" : "lyrics.show")} (L)`}
          disabled={!shown || testing}
        >
          <!-- a speech bubble with a quotation mark: the words of the song -->
          <svg width="18" height="18" viewBox="0 0 22 22" aria-hidden="true"><path d="M4 4.5h14a1.5 1.5 0 0 1 1.5 1.5v9a1.5 1.5 0 0 1-1.5 1.5h-7.5L6 20v-3.5H4A1.5 1.5 0 0 1 2.5 15V6A1.5 1.5 0 0 1 4 4.5z" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linejoin="round" /><path d="M8 9.2h2.2v2.1c0 1-.5 1.7-1.6 2M12.4 9.2h2.2v2.1c0 1-.5 1.7-1.6 2" fill="none" stroke="currentColor" stroke-width="1.4" stroke-linecap="round" /></svg>
        </button>
        <button class="key mode sleep-key" class:on={!!sleep} onclick={openSleepMenu} aria-haspopup="menu" aria-expanded={!!sleepMenu} aria-label={t("sleep.title")} title={sleepSays ?? t("sleep.title")} disabled={testing}>
          <!-- a moon, with the time left beside it while the timer runs -->
          <svg viewBox="0 0 22 22" aria-hidden="true"><path d="M18.65 11.67a7.65 7.65 0 1 1-8.32-8.32 5.95 5.95 0 0 0 8.32 8.32z" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linejoin="round" /></svg>
          {#if sleepLeft}<span class="num">{sleepLeft}</span>{/if}
        </button>
      </span>
    </div>
  {/snippet}
  {#if (screen === "player" || screen === "queue") && portrait}
  <!-- an upright phone: what to show above the title (cover, readout, words), then the same
       title, slider and keys whichever it is, all on one screen -->
  <main class="panel phone-np" class:phone-hidden={screen === "queue"}>
    <div class="faces seg" role="tablist" aria-label={t("np.faces")} use:liquidPill={face}>
      {#each ["cover", "signal", "lyrics"] as const as f (f)}
        <button role="tab" aria-selected={face === f} class:sel={face === f} disabled={f === "lyrics" && (!shown || testing)} data-label={t(`np.face.${f}`)} onclick={() => pickFace(f)}>{t(`np.face.${f}`)}</button>
      {/each}
    </div>
    <div class="face">
      {#if face === "lyrics" && shown}
        <LyricsView now={shown} status={seen} onseek={seek} />
      {:else if face === "signal"}
        <Display {now} status={seen} waiting={now ? null : shown?.title} {testing} error={error ?? (status.error && errorText(status.error))} {deviceName} {sweepKey} part="readout" {modeHint} onmode={openBitPerfect} onseek={seek} />
      {:else if shown && !testing}
        <button class="cover" onclick={() => goToLibrary("here")} use:hold={(x, y) => (gotoMenu = { x, y })} title={t("np.openSource")} aria-haspopup="menu">
          {#if shown.cover}
            <img src={shown.cover} alt={t("common.cover", { album: shown.album ?? shown.title })} />
          {:else}
            <span class="cover-initial" aria-hidden="true">{(shown.album ?? shown.title).slice(0, 1)}</span>
          {/if}
        </button>
      {:else}
        <div class="cover" class:test={testing}>
          {#if shown}<span class="cover-initial" aria-hidden="true">{(shown.album ?? shown.title).slice(0, 1)}</span>{/if}
        </div>
      {/if}
    </div>
    <div class="np-title">
      {#if shown}
        <div class="np-names">
          <h1>{shown.title}</h1>
          <p class="sub">
            {#if shown.artist}{#if testing}{shown.artist}{:else}<button class="link" onclick={() => goToLibrary("artist")} title={t("np.openArtist")}>{artistLabel(shown.artist)}</button>{/if}{/if}{#if shown.artist && shown.album}<span class="dot" aria-hidden="true">{" · "}</span>{/if}{#if shown.album}{#if testing}{shown.album}{:else}<button class="link" onclick={() => goToLibrary("album")} title={t("np.openAlbum")}><bdi>{shown.album}</bdi></button>{/if}{/if}
          </p>
          {#if marks.ratings && canMark}
            <p class="np-stars"><Stars value={marks.rating(shown.path)} label={t("rate.of", { title: shown.title })} onchange={(n) => setRating(shown!.path, n)} /></p>
          {/if}
        </div>
        <button class="heart" class:on={isFavorite} onclick={toggleFavorite} aria-pressed={isFavorite} aria-label={t(isFavorite ? "fav.remove" : "fav.add")} disabled={!canMark}>
          {#key shown.path}<Heart on={isFavorite} size={22} beats />{/key}
        </button>
      {:else}
        <div class="np-names">
          <h1 class="idle">{t("np.idle")}</h1>
          <p class="sub">{sentences([t(isAndroid ? "np.hintAndroid" : isIOS ? "np.hintIos" : "np.hint"), t("np.promise")])}</p>
          {#if !isAndroid}<button class="primary" onclick={pickFiles}>{t("common.addFiles")}</button>{/if}
        </div>
      {/if}
    </div>
    <Scrub large position={seen.position} duration={seen.duration || shown?.duration || 0} disabled={!(now ?? shown?.duration) || testing} onseek={seek} />
    {@render transport()}
    <!-- (kept the strip's height while the readout is up, so the title and keys stay put) -->
    <div class="strip-slot">
      {#if face !== "signal"}
        <Display {now} status={seen} waiting={now ? null : shown?.title} {testing} error={error ?? (status.error && errorText(status.error))} {deviceName} part="strip" onseek={seek} onopen={() => pickFace("signal")} />
      {/if}
    </div>
  </main>
  {:else if screen === "player" || screen === "queue"}
  <main class="panel" class:phone-hidden={screen === "queue"} class:with-lyrics={showLyrics}>
    <div class="np">
      {#if shown && !testing}
        <button class="cover" onclick={() => goToLibrary("here")} use:hold={(x, y) => (gotoMenu = { x, y })} title={t("np.openSource")} aria-haspopup="menu">
          {#if shown.cover}
            <img src={shown.cover} alt={t("common.cover", { album: shown.album ?? shown.title })} />
          {:else}
            <span class="cover-initial" aria-hidden="true">{(shown.album ?? shown.title).slice(0, 1)}</span>
          {/if}
        </button>
      {:else}
        <div class="cover" class:test={testing}>
          {#if shown}
            <span class="cover-initial" aria-hidden="true">{(shown.album ?? shown.title).slice(0, 1)}</span>
          {/if}
        </div>
      {/if}
      <div class="np-info">
        {#if shown}
          <h1>{shown.title}</h1>
          {#if shown.artist}
            <p class="artist">
              {#if testing}{shown.artist}{:else}<button class="link" onclick={() => goToLibrary("artist")} title={t("np.openArtist")}>{artistLabel(shown.artist)}</button>{/if}
            </p>
          {/if}
          {#if shown.album}
            <p class="album">
              {#if testing}{shown.album}{:else}<button class="link" onclick={() => goToLibrary("album")} title={t("np.openAlbum")}><bdi>{shown.album}</bdi></button>{/if}{shown.year ? `${t("list.sep")}${shown.year}` : ""}
            </p>
          {/if}
          <!-- the stars of what plays, where they are switched on: the one place a phone has for them -->
          {#if marks.ratings && canMark}
            <p class="np-stars"><Stars large value={marks.rating(shown.path)} label={t("rate.of", { title: shown.title })} onchange={(n) => setRating(shown!.path, n)} /></p>
          {/if}
        {:else}
          <h1 class="idle">{t("np.idle")}</h1>
          <p class="album">{sentences([t(isAndroid ? "np.hintAndroid" : isIOS ? "np.hintIos" : "np.hint"), t("np.promise")])}</p>
          {#if !isAndroid}<button class="primary" onclick={pickFiles}>{t("common.addFiles")}</button>{/if}
        {/if}
      </div>
    </div>

    {#if showLyrics && shown}
      <LyricsView now={shown} status={seen} onseek={seek} />
      <!-- phones: the readout makes way for the words; where the track is stays in view -->
      <div class="lyr-time num" style={`--p: ${seen.duration ? (seen.position / seen.duration) * 100 : 0}%`} aria-hidden="true">
        <span>{clock(seen.position)}</span><i></i><span>{clock(seen.duration)}</span>
      </div>
    {/if}

    <Display {now} status={seen} waiting={now ? null : shown?.title} {testing} error={error ?? (status.error && errorText(status.error))} {deviceName} {sweepKey} {modeHint} onmode={openBitPerfect} onseek={seek} />

    {@render transport()}
  </main>
  {:else if screen === "eq"}
    <main class="lib">
      {#key eqAdopted}
        <Equalizer {devices} device={selected} deviceName={dspDeviceName} convolution={ir} bitPerfect={bitPerfectMode} pick={eqPick} onpickopened={() => (eqPick = null)} onsignal={eqSignal} onstate={(s) => (eqState = s)} onpickir={pickIr} onclearir={() => applyDsp({ ...dsp, convolution: null })} />
      {/key}
    </main>
  {:else if screen === "settings"}
    <main class="lib">
      <Settings {fades} onfades={setFades} {crossfade} oncrossfade={setCrossfade} {folderPlayOn} onfolderplayon={setFolderPlayOn} {playOnPlug} onplayonplug={setPlayOnPlug} onclose={toggleSettings} />
    </main>
  {:else if screen === "streaming" && streaming?.available}
    <main class="lib">
      <Streaming status={streaming} home={tabAgain} currentPath={testing ? null : (shown?.path ?? null)} onstatus={refreshStreaming} onplay={playPaths} onshuffle={playShuffled} onenqueue={enqueue} />
    </main>
  {:else if screen === "network"}
    <main class="lib">
      <Network home={tabAgain} currentPath={testing ? null : (shown?.path ?? null)} onplay={playPaths} onshuffle={playShuffled} onenqueue={enqueue} />
    </main>
  {:else}
    <main class="lib">
      <Library currentPath={testing ? null : (shown?.path ?? null)} playing={!!now && !testing && status.active && !status.paused} goto={libGoto} ongoto={(n) => libGoto?.n === n && (libGoto = null)} home={tabAgain} {streaming} onplay={playPaths} onshuffle={playShuffled} onenqueue={enqueue} />
    </main>
  {/if}

  {#if shown && screen !== "player"}
    <div class="mini" style={`--p: ${seen.duration ? (seen.position / seen.duration) * 100 : 0}%`}>
      <div class="mini-np">
        <button class="mini-art" onclick={() => goToLibrary("here")} use:hold={(x, y) => (gotoMenu = { x, y })} title={t("np.openSource")} aria-label={t("np.openSource")} aria-haspopup="menu">
          {#if shown.cover}<img src={shown.cover} alt="" />{/if}
        </button>
        <span class="mini-text">
          <button class="mini-title" onclick={() => (screen = "player")} title={t("mini.openPlayer")}>{shown.title}</button>
          {#if shown.artist}<button class="mini-artist" onclick={() => goToLibrary("artist")} title={t("mini.openArtist")}>{artistLabel(shown.artist)}</button>{/if}
        </span>
      </div>
      <!-- (Nothing reaches the DAC while the output has an error: no signal label then.) -->
      {#if !now}
      <span class="mini-sig off"><i aria-hidden="true"></i>{t("signal.resumeReady")}</span>
      {:else if !status.error}
      <span class="mini-sig" class:ok={exact}>
        <i aria-hidden="true"></i>{t(exact ? "signal.bitPerfect" : "signal.processing")}{t("list.sep")}{#if now.signal.dop && now.signal.dsdRate}{dsdName(now.signal.dsdRate)} DoP{:else if now.signal.dsdOut}DSD{now.signal.dsdOut} DoP{:else}{khz(now.signal.deviceRate)} {t("unit.khz")}{/if}
      </span>
      {/if}
      <div class="mini-keys" dir="ltr">
        <button onclick={prev} aria-label={t("common.prev")} title={hint(t("common.prev"), `${modKey}←`)} disabled={testing}>
          <svg width="14" height="14" viewBox="0 0 22 22" aria-hidden="true"><path d="M6 4v14M18 4L8 11l10 7z" fill="currentColor" stroke="currentColor" stroke-width="1.5" stroke-linejoin="round" /></svg>
        </button>
        <button class="mini-play" onclick={togglePause} aria-label={t(status.active && !status.paused ? "common.pause" : "common.play")} title={hint(t(status.active && !status.paused ? "common.pause" : "common.play"), t("keys.space"))}>
          {#if status.active && !status.paused}
            <svg width="16" height="16" viewBox="0 0 26 26" aria-hidden="true"><rect x="6" y="5" width="5" height="16" rx="1" fill="currentColor" /><rect x="15" y="5" width="5" height="16" rx="1" fill="currentColor" /></svg>
          {:else}
            <svg width="16" height="16" viewBox="0 0 26 26" aria-hidden="true"><path d="M8 4.5v17l14-8.5z" fill="currentColor" /></svg>
          {/if}
        </button>
        <button onclick={next} aria-label={t("common.next")} title={hint(t("common.next"), `${modKey}→`)} disabled={testing || !canNext}>
          <svg width="14" height="14" viewBox="0 0 22 22" aria-hidden="true"><path d="M16 4v14M4 4l10 7-10 7z" fill="currentColor" stroke="currentColor" stroke-width="1.5" stroke-linejoin="round" /></svg>
        </button>
      </div>
    </div>
  {/if}

  <nav class="tabbar" aria-label={t("nav.screens")} use:lens={screen}>
    <button class:sel={screen === "player"} aria-current={screen === "player" ? "page" : undefined} onclick={() => openTab("player")}>
      <svg class="ti ti-player" width="22" height="22" viewBox="0 0 22 22" aria-hidden="true"><circle class="ring" cx="11" cy="11" r="8.5" fill="none" stroke="currentColor" stroke-width="1.6" /><circle class="dot" cx="11" cy="11" r="2.2" fill="currentColor" /></svg>
      <span class="tl" data-label={t("tab.player")} title={t("nav.player")}>{t("tab.player")}</span>
    </button>
    <button class:sel={screen === "library"} aria-current={screen === "library" ? "page" : undefined} onclick={() => openTab("library")}>
      <svg class="ti ti-library" width="22" height="22" viewBox="0 0 22 22" aria-hidden="true"><rect style="--i: 0" x="3" y="3" width="7" height="7" rx="1.5" fill="none" stroke="currentColor" stroke-width="1.6" /><rect style="--i: 1" x="12" y="3" width="7" height="7" rx="1.5" fill="none" stroke="currentColor" stroke-width="1.6" /><rect style="--i: 2" x="3" y="12" width="7" height="7" rx="1.5" fill="none" stroke="currentColor" stroke-width="1.6" /><rect style="--i: 3" x="12" y="12" width="7" height="7" rx="1.5" fill="none" stroke="currentColor" stroke-width="1.6" /></svg>
      <span class="tl" data-label={t("tab.library")} title={t("nav.library")}>{t("tab.library")}</span>
    </button>
    {#if streaming?.available}
      <button class:sel={screen === "streaming"} aria-current={screen === "streaming" ? "page" : undefined} onclick={() => openTab("streaming")}>
        <svg class="ti ti-streaming" width="22" height="22" viewBox="0 0 22 22" aria-hidden="true"><path class="wave" style="--i: 1" d="M3 13a8 8 0 0 1 16 0" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" /><path class="wave" style="--i: 0" d="M6.5 13a4.5 4.5 0 0 1 9 0" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" /><circle class="dot" cx="11" cy="14.5" r="1.8" fill="currentColor" /></svg>
        <span class="tl" data-label={t("tab.streaming")} title={t("nav.streaming")}>{t("tab.streaming")}</span>
      </button>
    {/if}
    <button class:sel={screen === "network"} aria-current={screen === "network" ? "page" : undefined} onclick={() => openTab("network")}>
      <svg class="ti ti-network" width="22" height="22" viewBox="0 0 22 22" aria-hidden="true"><rect class="box" style="--i: 0" x="3" y="3" width="16" height="6" rx="1.5" fill="none" stroke="currentColor" stroke-width="1.6" /><rect class="box" style="--i: 1" x="3" y="12" width="16" height="6" rx="1.5" fill="none" stroke="currentColor" stroke-width="1.6" /><circle class="dot" style="--i: 0" cx="15.5" cy="6" r="1.1" fill="currentColor" /><circle class="dot" style="--i: 1" cx="15.5" cy="15" r="1.1" fill="currentColor" /></svg>
      <span class="tl" data-label={t("tab.network")} title={t("nav.network")}>{t("tab.network")}</span>
    </button>
    <button class:sel={screen === "eq"} aria-current={screen === "eq" ? "page" : undefined} onclick={() => openTab("eq")}>
      <svg class="ti ti-eq" width="22" height="22" viewBox="0 0 22 22" aria-hidden="true"><path d="M5 3v16M11 3v16M17 3v16" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" /><rect class="knob" style="--d: -5px; --i: 0" x="2.5" y="12" width="5" height="3" rx="1.5" fill="var(--ink)" stroke="currentColor" stroke-width="1.6" /><rect class="knob" style="--d: 6px; --i: 1" x="8.5" y="6" width="5" height="3" rx="1.5" fill="var(--ink)" stroke="currentColor" stroke-width="1.6" /><rect class="knob" style="--d: -4px; --i: 2" x="14.5" y="10" width="5" height="3" rx="1.5" fill="var(--ink)" stroke="currentColor" stroke-width="1.6" /></svg>
      <span class="tl" data-label={t("tab.eq")} title={t("nav.eq")}>{t("tab.eq")}</span>
    </button>
    <button class:sel={screen === "queue"} aria-current={screen === "queue" ? "page" : undefined} onclick={() => openTab("queue")}>
      <svg class="ti ti-queue" width="22" height="22" viewBox="0 0 22 22" aria-hidden="true"><path style="--i: 0" d="M3 5h16" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" /><path style="--i: 1" d="M3 11h16" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" /><path style="--i: 2" d="M3 17h10" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" /></svg>
      <span class="tl" data-label={t("tab.queue")} title={t("nav.queue")}>{t("tab.queue")}</span>{#if queue.length}<span class="badge num">{queue.length}</span>{/if}
    </button>
  </nav>

  <UpdateNotice playing={status.active && !status.paused} />
  {#if abx.request}
    <AbxDialog request={abx.request} device={selected} exclusive={accessExclusive} onclose={endAbx} />
  {/if}
  <CrashNotice bind:showing={crashShowing} />
  {#if gotoMenu && shown && !testing}
    <PopMenu at={gotoMenu} label={t("np.gotoMenu")} onclose={() => (gotoMenu = null)}>
      <button role="menuitem" onclick={() => goToLibrary("album")}>{t("mini.openAlbum")}</button>
      {#if shown.artist}<button role="menuitem" onclick={() => goToLibrary("artist")}>{t("mini.openArtist")}</button>{/if}
      <!-- (a streaming or network track is in no library folder) -->
      {#if !isRemoteTrack(shown.path)}<button role="menuitem" onclick={() => goToLibrary("folder")}>{t("mini.openFolder")}</button>{/if}
    </PopMenu>
  {/if}
  {#if sleepMenu}
    <SleepMenu at={sleepMenu} {sleep} says={sleepSays} canWaitForTrack={!!now && !testing && status.active && !status.finished} onpick={setSleep} onclose={() => (sleepMenu = null)} />
  {/if}
  {#if picker.entries}
    <!-- a picker per track (or folder): what it knows of the playlists is that track's -->
    {#key picker.entries}
      <PlaylistPicker entries={picker.entries} title={picker.title} sub={picker.sub} onclose={() => (picker.entries = null)} ondone={say} />
    {/key}
  {/if}
  {#if picker.said}<p class="said" role="status">{picker.said}</p>{/if}
  <!-- One offer at a time, after the notices that matter more: so none covers another. -->
  {#if eqHint && !crashShowing && !updateNoticeShown()}
    {@const model = eqHint}
    <EqHint {model} onpick={() => pickFromHint(model)} ondismiss={() => dismissEqHint(selectedKey)} />
  {/if}

  {#if dragOver}
    <div class="drop-hint" aria-hidden="true"><p>{t("queue.drop")}</p></div>
  {/if}
</div>

<style>
  .app {
    display: grid;
    grid-template-columns: 260px minmax(0, 1fr);
    grid-template-rows: 52px minmax(0, 1fr) auto;
    height: 100vh;
  }
  .queue {
    grid-row: 2 / 4;
  }
  .mini {
    grid-column: 2;
  }
  .tabbar {
    display: none;
  }

  header {
    grid-column: 1 / -1;
    display: flex;
    align-items: center;
    padding: 0 16px;
    border-bottom: 1px solid var(--slate-600);
    background: var(--slate-900);
  }
  /* room for the macOS traffic lights of the overlay title bar (Windows has its own bar) */
  header.mac {
    padding-left: 88px;
  }
  /* macOS in a right-to-left language puts the traffic lights on the right */
  header.mac.chrome-right {
    padding-left: 16px;
    padding-right: 88px;
  }
  .wordmark {
    flex: none;
    font-family: var(--font-display);
    font-weight: 600;
    font-size: var(--t-lg);
    letter-spacing: 0.04em;
  }
  .tabs {
    flex: none;
    display: flex;
    gap: 4px;
    margin-inline-start: 28px;
    margin-inline-end: auto;
  }
  .tabs button {
    display: inline-flex;
    flex-direction: column;
    align-items: center;
    white-space: nowrap;
    padding: 6px 12px;
    border-radius: var(--r-md);
    font-size: var(--t-sm);
    color: var(--mist);
  }
  /* Every tab is as wide as its label set bold, chosen or not: the row keeps its width
     whichever tab is chosen, and when none is (the settings screen). */
  .tabs button::after {
    content: attr(data-label);
    height: 0;
    overflow: hidden;
    visibility: hidden;
    font-weight: 600;
    pointer-events: none;
  }
  .tabs button:hover {
    color: var(--porcelain);
  }
  .tabs button.sel {
    color: var(--porcelain);
    font-weight: 600;
    background: var(--slate-700);
  }

  /* --- library screen --- */
  .lib {
    min-height: 0;
    display: flex;
    flex-direction: column;
    background: var(--slate-800);
  }
  .lib > :global(.library) {
    flex: 1;
    min-height: 0;
  }
  .mini {
    position: relative;
    display: grid;
    grid-template-columns: minmax(0, 1fr) auto auto;
    align-items: center;
    gap: 20px;
    padding: 10px 20px;
    background: var(--slate-900);
    border-top: 1px solid var(--slate-600);
  }
  /* progress as a hairline along the top edge */
  .mini::before {
    content: "";
    position: absolute;
    top: -1px;
    left: 0;
    height: 2px;
    width: var(--p);
    background: var(--porcelain);
  }
  .mini-np {
    display: flex;
    align-items: center;
    gap: 12px;
    min-width: 0;
    text-align: start;
  }
  .mini-art {
    width: 40px;
    height: 40px;
    border-radius: var(--r-sm);
    overflow: hidden;
    /* a long press opens the cover's own menu, not the system's for the picture */
    -webkit-touch-callout: none;
    flex: none;
    background:
      repeating-linear-gradient(90deg, rgba(232, 237, 234, 0.05) 0 2px, transparent 2px 6px),
      var(--slate-700);
  }
  .mini-art img {
    width: 100%;
    height: 100%;
    object-fit: cover;
  }
  .mini-text {
    display: flex;
    flex-direction: column;
    min-width: 0;
    font-size: var(--t-sm);
  }
  .mini-text {
    align-items: flex-start;
  }
  .mini-text button {
    max-width: 100%;
    text-align: start;
    white-space: nowrap;
    overflow: hidden;
    text-overflow: ellipsis;
  }
  .mini-title {
    font-weight: 600;
  }
  .mini-artist {
    color: var(--mist);
  }
  .mini-text button:hover {
    color: var(--porcelain);
    text-decoration: underline;
    text-underline-offset: 3px;
  }
  .mini-art:hover {
    outline: 1px solid var(--mist);
    outline-offset: 1px;
  }
  .mini-sig {
    display: flex;
    align-items: center;
    gap: 7px;
    font-size: var(--t-sm);
    color: var(--violet);
    white-space: nowrap;
  }
  .mini-sig i {
    width: 7px;
    height: 7px;
    border-radius: 50%;
    background: currentColor;
  }
  .mini-sig.ok {
    color: var(--brass);
  }
  .mini-sig.off {
    color: var(--mist);
  }
  .mini-keys {
    display: flex;
    align-items: center;
    gap: 14px;
  }
  .mini-keys button {
    display: grid;
    place-items: center;
    color: var(--porcelain);
  }
  .mini-keys button:disabled {
    color: var(--slate-500);
  }
  .mini-play {
    width: 36px;
    height: 36px;
    border-radius: 50%;
    border: 1.5px solid var(--live);
    color: var(--live) !important;
  }

  .controls {
    display: flex;
    gap: 10px;
    align-items: center;
    min-width: 0;
  }
  /* Settings: a screen of its own, opened and closed by the gear. */
  .gear {
    flex: none;
    display: grid;
    place-items: center;
    width: 32px;
    height: 32px;
    border-radius: var(--r-md);
    border: 1px solid var(--slate-600);
    color: var(--mist);
  }
  .gear:hover,
  .gear.open {
    color: var(--porcelain);
    border-color: var(--slate-500);
  }
  .gear.open {
    background: var(--slate-600);
  }
  /* What the row still lacks after fitRow comes out of the device name (it ellipsizes). */
  header :global(.picker),
  header :global(.picker .trigger) {
    min-width: 0;
  }
  /* (classes set by fitRow, hence :global) */
  header:global(.no-wordmark) .wordmark {
    display: none;
  }
  header:global(.no-wordmark) .tabs {
    margin-inline-start: 0;
  }
  header:global(.no-enh-state) :global(.enh .state) {
    display: none;
  }
  /* fitRow measures the row at its natural width: nothing shrinks while it does. */
  header:global(.fit-measure) :global(*) {
    flex-shrink: 0 !important;
  }

  /* --- queue --- */
  .queue {
    display: flex;
    flex-direction: column;
    min-height: 0;
    border-inline-end: 1px solid var(--slate-600);
    background: var(--slate-900);
  }
  .q-head {
    display: flex;
    align-items: baseline;
    justify-content: space-between;
    padding: 18px 20px 8px;
  }
  h2 {
    margin: 0;
    font-size: var(--t-md);
    font-weight: 600;
  }
  .q-tools {
    display: inline-flex;
    align-items: center;
    gap: 8px;
  }
  .q-clear {
    color: var(--mist);
    font-size: var(--t-sm);
  }
  .q-clear:hover {
    color: var(--porcelain);
  }
  .q-list {
    list-style: none;
    margin: 0;
    padding: 0 8px;
    overflow-y: auto;
    flex: 1;
  }
  .q-list li {
    display: flex;
    align-items: center;
    border-radius: var(--r-md);
  }
  .q-list li:hover {
    background: var(--slate-800);
  }
  .q-list li.current {
    background: var(--slate-700);
  }
  /* (What holds the place of the entries that aren't drawn: nothing to point at.) */
  .q-list li.rest {
    pointer-events: none;
  }
  .q-item {
    flex: 1;
    min-width: 0;
    display: flex;
    gap: 10px;
    align-items: baseline;
    text-align: start;
    padding-block: 8px;
    padding-inline: 10px 4px;
  }
  .q-n {
    color: var(--mist-dim);
    font-size: var(--t-sm);
    /* Room for the longest number in the queue: in a long one they ran into the names. */
    width: max(1.4em, calc(var(--q-digits, 2) * 1ch));
    text-align: end;
    flex: none;
  }
  .current .q-n {
    color: var(--live);
  }
  .q-name {
    white-space: nowrap;
    overflow: hidden;
    text-overflow: ellipsis;
    font-size: var(--t-sm);
  }
  .current .q-name {
    font-weight: 600;
  }
  .q-remove {
    padding: 8px 10px;
    color: var(--mist-dim);
    opacity: 0;
  }
  .q-list li:hover .q-remove,
  .q-remove:focus-visible {
    opacity: 1;
  }
  .q-remove:hover {
    color: var(--porcelain);
  }
  .q-empty {
    flex: 1;
    margin: 0;
    padding: 4px 20px;
    color: var(--mist);
    font-size: var(--t-sm);
    max-width: 26ch;
  }
  .q-add {
    margin: 12px;
    padding: 9px;
    border-radius: var(--r-md);
    border: 1px dashed var(--slate-500);
    color: var(--mist);
    font-size: var(--t-sm);
  }
  .q-add:hover {
    color: var(--porcelain);
    border-color: var(--mist);
  }

  /* --- faceplate --- */
  .panel {
    min-height: 0;
    overflow: auto;
    display: flex;
    flex-direction: column;
    gap: 22px;
    padding: 28px 40px 32px;
    /* brushed anodised finish, barely there */
    background:
      repeating-linear-gradient(90deg, rgba(232, 237, 234, 0.012) 0 1px, transparent 1px 3px),
      linear-gradient(180deg, #1a2930, var(--slate-800));
  }
  .panel > :global(*) {
    width: 100%;
    max-width: 900px;
    margin-inline: auto;
  }
  /* Centre vertically, but never push content above the scroll origin when it doesn't fit
     (justify-content: center would clip the cover off the top). */
  .panel > :global(:first-child) {
    margin-top: auto;
  }
  .panel > :global(:last-child) {
    margin-bottom: auto;
  }

  .np {
    display: grid;
    grid-template-columns: 148px minmax(0, 1fr);
    gap: 24px;
    align-items: end;
  }
  .cover {
    aspect-ratio: 1;
    border-radius: var(--r-md);
    overflow: hidden;
    -webkit-touch-callout: none;
    background:
      repeating-linear-gradient(90deg, rgba(232, 237, 234, 0.05) 0 2px, transparent 2px 8px),
      var(--slate-700);
    display: grid;
    place-items: center;
    box-shadow: 0 14px 30px rgba(5, 12, 15, 0.5);
  }
  button.cover {
    padding: 0;
    width: 100%;
    cursor: pointer;
  }
  button.cover:hover {
    outline: 1px solid var(--mist);
    outline-offset: 2px;
  }
  .cover img {
    width: 100%;
    height: 100%;
    object-fit: cover;
  }
  .cover-initial {
    font-family: var(--font-display);
    font-weight: 600;
    font-size: 4rem;
    color: var(--slate-500);
  }
  .cover.test .cover-initial {
    color: var(--porcelain);
  }
  .np-info {
    min-width: 0;
    padding-bottom: 4px;
  }
  h1 {
    margin: 0 0 4px;
    font-family: var(--font-display);
    font-weight: 600;
    font-size: var(--t-2xl);
    line-height: 1.05;
    letter-spacing: -0.01em;
    overflow-wrap: anywhere;
  }
  h1.idle {
    color: var(--mist);
  }
  .artist {
    margin: 0;
    font-size: var(--t-lg);
    font-weight: 500;
  }
  .link {
    text-align: start;
    font: inherit;
    color: inherit;
  }
  .link:hover {
    color: var(--porcelain);
    text-decoration: underline;
    text-underline-offset: 3px;
  }
  .album {
    margin: 2px 0 0;
    color: var(--mist);
    max-width: 60ch;
  }
  /* (the first star stands under the first letter of the lines above it) */
  .np-stars {
    margin: 6px 0 0;
    margin-inline-start: -6px;
    line-height: 0;
  }
  .primary {
    margin-top: 14px;
    padding: 9px 16px;
    border-radius: var(--r-md);
    background: var(--porcelain);
    color: var(--ink);
    font-weight: 600;
  }
  .primary:hover {
    filter: brightness(1.08);
  }

  /* hardware keys */
  /* prev / play / next in the middle, shuffle and repeat on either side of them; the heart
     stands beside those on one side, the lyrics key and the sleep timer on the other, and don't
     move the middle */
  .keys {
    display: grid;
    grid-template-columns: minmax(0, 1fr) repeat(5, auto) minmax(0, 1fr);
    align-items: center;
    gap: 18px;
  }
  .keys > .fav-key {
    justify-self: end;
  }
  .end-keys {
    display: flex;
    align-items: center;
    gap: 8px;
    min-width: 0;
  }
  .end-keys > .lyr-key {
    flex: none;
  }
  .key {
    width: 52px;
    height: 38px;
    border-radius: var(--r-md);
    display: grid;
    place-items: center;
    color: var(--porcelain);
    background: linear-gradient(180deg, #25383f, var(--slate-700));
    box-shadow:
      inset 0 1px 0 rgba(232, 237, 234, 0.08),
      0 2px 0 #0c1418,
      0 3px 8px rgba(0, 0, 0, 0.35);
  }
  .key:active:not(:disabled) {
    transform: translateY(1px);
    box-shadow:
      inset 0 1px 0 rgba(232, 237, 234, 0.05),
      0 1px 0 #0c1418;
  }
  .key:disabled {
    color: var(--slate-500);
    cursor: default;
  }
  .play {
    width: 64px;
    height: 64px;
    border-radius: 50%;
    display: grid;
    place-items: center;
    color: var(--live);
    border: 2px solid var(--live);
    background: radial-gradient(circle at 50% 35%, #22343b, var(--slate-800));
    box-shadow: 0 3px 10px rgba(0, 0, 0, 0.4);
  }
  .play:hover:not(:disabled) {
    background: radial-gradient(circle at 50% 35%, #2a3f47, var(--slate-800));
  }
  .play:disabled {
    color: var(--slate-500);
    border-color: var(--slate-500);
    cursor: default;
  }

  .drop-hint {
    position: fixed;
    inset: 8px;
    border: 2px dashed var(--porcelain);
    border-radius: var(--r-lg);
    background: rgba(18, 29, 35, 0.82);
    display: grid;
    place-items: center;
    pointer-events: none;
    z-index: 50;
  }
  .drop-hint p {
    font-family: var(--font-display);
    font-size: var(--t-xl);
    font-weight: 600;
    color: var(--porcelain);
  }

  /* touch screens have no hover to reveal controls */
  @media (hover: none) {
    .q-remove {
      opacity: 1;
    }
  }

  /* --- phone: one screen at a time, tab bar at the bottom --- */
  @media (max-width: 700px), (max-height: 500px) {
    .app {
      grid-template-columns: minmax(0, 1fr);
      grid-template-rows: auto minmax(0, 1fr) auto auto;
      height: 100dvh;
    }
    header {
      gap: 10px;
      padding: var(--safe-top, env(safe-area-inset-top)) 12px 0;
      min-height: calc(54px + var(--safe-top, env(safe-area-inset-top)));
    }
    header .tabs {
      display: none;
    }
    .controls {
      margin-inline-start: auto;
      min-width: 0;
      gap: 8px;
    }
    /* a bare icon: the header is tight */
    .gear {
      width: 26px;
      border-color: transparent;
    }
    header :global(.enh .state) {
      display: none;
    }
    header :global(.picker),
    header :global(.picker .trigger) {
      min-width: 0;
    }
  }
  /* The narrowest phones (iPhone Duo folded, mini): the device's name matters more than its rate,
     which the now-playing card shows in large anyway. */
  @media (max-width: 420px) {
    header :global(.picker .rate) {
      display: none;
    }
  }
  @media (max-width: 700px), (max-height: 500px) {
    main,
    .queue {
      grid-row: 2;
      grid-column: 1;
    }
    .queue {
      display: none;
      border-inline-end: 0;
    }
    .queue.show {
      display: flex;
    }
    .phone-hidden {
      display: none !important;
    }
    .q-item {
      padding-block: 12px;
    }
    .mini {
      grid-column: 1;
      grid-row: 3;
      grid-template-columns: minmax(0, 1fr) auto;
      gap: 12px;
      padding: 8px 12px;
    }
    .mini-sig {
      display: none;
    }
    .tabbar {
      grid-row: 4;
      display: flex;
      background: var(--slate-900);
      border-top: 1px solid var(--slate-600);
      padding-bottom: var(--safe-bottom, env(safe-area-inset-bottom));
    }
    /* Android, keyboard up (safeArea.ts): the bar would ride on top of the keys and take a third
       of what's left of the screen */
    :global(:root[data-keyboard]) .app > .tabbar {
      display: none;
    }
    .tabbar button {
      position: relative;
      /* all tabs one width, so the lens under the chosen one is the same capsule wherever it is
         (following the labels made "Player" a near-circle and "Equalizer" a long bar); a name
         that doesn't fit (long translations on the narrowest phones) ends in an ellipsis */
      flex: 1 1 0;
      min-width: 0;
      padding-inline: 3px;
      display: flex;
      flex-direction: column;
      align-items: center;
      gap: 3px;
      padding: 8px 0 6px;
      font-size: var(--t-xs);
      color: var(--mist);
    }
    .tabbar {
      position: relative;
    }
    .tabbar button {
      z-index: 1;
    }
    /* the chosen tab reads as chosen in its name too, not only its icon: bright and semibold on
       the lens (lens.ts), the others quieter */
    .tabbar button.sel {
      color: var(--porcelain);
    }
    .tabbar button.sel .tl {
      font-weight: 650;
    }
    /* the bar's own short names (tab.* in the locales: "EQ", "Sonando", …) at a size that fits
       inside the lens with room on both sides in all 24 languages; a longer one ends in "…" */
    .tl {
      max-width: 100%;
      overflow: hidden;
      text-overflow: ellipsis;
      white-space: nowrap;
      font-size: 11px;
      font-weight: 500;
      letter-spacing: 0.01em;
    }
    /* each name keeps room for its semibold self, so tabs don't shift as the choice moves */
    .tl::after {
      content: attr(data-label);
      display: block;
      height: 0;
      overflow: hidden;
      visibility: hidden;
      font-weight: 650;
    }
    /* the lens (lens.ts): two round ends that only slide and a middle that stretches, so the
       ends stay round however it moves. The classic look: a flat rounded box. */
    .tabbar :global(.lens) {
      --lens-r: 14px;
      --lens-inset: 5px;
      position: absolute;
      left: 0;
      z-index: 0;
      pointer-events: none;
      /* let go: it springs back from the press */
      transition: transform 460ms var(--spring-bouncy, cubic-bezier(0.34, 1.45, 0.64, 1));
    }
    .tabbar :global(.lens.pressed) {
      transition-duration: 160ms;
      transition-timing-function: cubic-bezier(0.2, 0.8, 0.3, 1);
    }
    .tabbar :global(.lens > i) {
      position: absolute;
      top: 0;
      left: 0;
      height: 100%;
      transform-origin: 0 50%;
      will-change: transform;
      background: var(--slate-600);
    }
    .tabbar :global(.lens-l) {
      border-radius: var(--lens-r) 0 0 var(--lens-r);
    }
    .tabbar :global(.lens-m) {
      width: 1px;
    }
    .tabbar :global(.lens-r) {
      border-radius: 0 var(--lens-r) var(--lens-r) 0;
    }
    .badge {
      position: absolute;
      top: 3px;
      inset-inline-start: calc(50% + 8px);
      min-width: 18px;
      padding: 0 5px;
      border-radius: 999px;
      background: var(--slate-600);
      color: var(--porcelain);
      font-size: 11px;
      line-height: 18px;
    }
    .panel {
      gap: 18px;
      padding: 20px 20px 24px;
    }
    .np {
      grid-template-columns: minmax(0, 1fr);
      justify-items: center;
      text-align: center;
      gap: 18px;
    }
    .np .cover {
      width: min(100%, 280px, 34dvh);
    }
    /* transport right under the title, within thumb reach; the signal readout below */
    .keys {
      order: 1;
    }
    .panel:not(.phone-np) > :global(:not(.np):not(.keys)) {
      order: 2;
    }
    .np-info {
      width: 100%;
    }
    .link {
      text-align: center;
    }
    .np-stars {
      margin-inline-start: 0;
    }
    h1 {
      font-size: var(--t-xl);
    }
    .album {
      margin-inline: auto;
    }
  }

  /* --- the wide layout on a big phone screen (the unfolded iPhone Duo): keep clear of the
     status bar, camera and home indicator too. On a computer every inset is 0, so nothing moves. --- */
  @media (min-width: 701px) and (min-height: 501px) {
    .app {
      grid-template-rows: calc(52px + var(--safe-top, env(safe-area-inset-top))) minmax(0, 1fr) auto;
      box-sizing: border-box;
      padding: 0 var(--safe-right, env(safe-area-inset-right)) var(--safe-bottom, env(safe-area-inset-bottom))
        var(--safe-left, env(safe-area-inset-left));
    }
    header {
      padding-top: var(--safe-top, env(safe-area-inset-top));
    }
  }
  /* --- any phone screen: keep clear of what the system puts at the sides (the Dynamic Island
     when held sideways; the iPhone Duo's status bar and camera, which sit on the right) --- */
  @media (max-width: 700px), (max-height: 500px) {
    header,
    .mini,
    .tabbar {
      padding-inline: max(12px, var(--safe-left, env(safe-area-inset-left))) max(12px, var(--safe-right, env(safe-area-inset-right)));
    }
    .panel,
    .queue {
      padding-inline: max(20px, var(--safe-left, env(safe-area-inset-left))) max(20px, var(--safe-right, env(safe-area-inset-right)));
    }
  }
  /* --- phone held sideways: the cover beside the title, so the transport fits without
     scrolling --- */
  @media (max-height: 500px) and (min-width: 600px) {
    .np {
      grid-template-columns: auto minmax(0, 1fr);
      justify-items: start;
      align-items: center;
      text-align: start;
      gap: 22px;
    }
    .np .cover {
      width: min(150px, 34dvh);
    }
    .album {
      margin-inline: 0;
    }
    .link {
      text-align: start;
    }
    /* sideways the height is what's short: each tab's icon beside its name, so the bar takes
       one row instead of two and leaves the screen to the content */
    .tabbar button {
      flex-direction: row;
      justify-content: center;
      gap: 8px;
      padding-block: 4px;
    }
  }

  @media (min-width: 701px) and (max-width: 1000px) and (min-height: 501px) {
    .app {
      grid-template-columns: 220px minmax(0, 1fr);
    }
    .panel {
      padding: 22px 24px;
    }
  }
  @media (min-width: 701px) and (min-height: 501px) and (max-height: 700px) {
    .panel {
      gap: 14px;
      padding-block: 18px;
    }
    .np {
      grid-template-columns: 104px minmax(0, 1fr);
      gap: 18px;
    }
    h1 {
      font-size: var(--t-xl);
    }
  }
  /* --- the keys that stay down: shuffle, repeat, lyrics --- */
  .keys .key.mode {
    width: 38px;
    height: 38px;
    border-radius: 50%;
    color: var(--mist);
  }
  .keys .key.mode:hover:not(:disabled) {
    color: var(--porcelain);
  }
  /* (lit under the pointer too: a key just clicked shows what the click did) */
  .keys .key.mode.on,
  .keys .key.mode.on:hover:not(:disabled) {
    color: var(--ink);
    background: var(--porcelain);
  }
  .keys .key.mode:disabled {
    color: var(--slate-500);
  }
  .keys .key.lyr-key {
    margin-inline-start: 6px;
  }
  .keys .key.fav-key {
    margin-inline-end: 6px;
  }
  /* The sleep timer: a round key, wider by the time left while it runs. Where the time doesn't
     fit whole it drops to a second line, out of sight: cut short it would read as another. */
  .keys .key.sleep-key {
    display: flex;
    flex-wrap: wrap;
    align-content: flex-start;
    justify-content: center;
    column-gap: 4px;
    width: auto;
    min-width: 38px;
    padding: 0 8px;
    border-radius: 24px;
    overflow: hidden;
  }
  .sleep-key > svg {
    width: 18px;
    height: 100%;
  }
  .sleep-key > .num {
    display: flex;
    align-items: center;
    height: 100%;
    font-size: var(--t-xs);
    font-weight: 600;
  }
  /* a window made narrower than the app asks for (a tiling desktop): the row closes up */
  @media (min-width: 701px) and (max-width: 800px) {
    .keys {
      gap: 10px;
    }
    .end-keys {
      gap: 4px;
    }
    .keys .key.lyr-key {
      margin-inline-start: 0;
    }
  }
  /* narrow phones: the five of them in a row of their own under the transport (glass.css has
     the same width) */
  @media (max-width: 600px) {
    .keys {
      display: flex;
      flex-wrap: wrap;
      justify-content: center;
      /* (twice over: the break between the rows is a row of no height) */
      row-gap: 5px;
    }
    .keys::before {
      content: "";
      flex-basis: 100%;
      order: 1;
    }
    .keys .key.mode {
      order: 2;
      width: 44px;
      height: 44px;
    }
    .end-keys {
      display: contents;
    }
    .keys .key.sleep-key {
      width: auto;
      min-width: 44px;
    }
    .keys .key.lyr-key {
      margin-inline-start: 0;
    }
    .keys .key.fav-key {
      margin-inline-end: 0;
    }
  }
  /* --- lyrics --- */
  /* Most windows: the title in brief, the words, where the track is, the keys. The readout
     makes way (the header still names the output and its rate). */
  .panel.with-lyrics {
    gap: 16px;
  }
  @media (max-width: 1199px), (max-height: 599px) {
    .panel.with-lyrics > :global(.display) {
      display: none;
    }
  }
  .panel.with-lyrics > :global(.lyrics) {
    flex: 1 1 0;
    min-height: 160px;
  }
  .panel.with-lyrics .np {
    grid-template-columns: 64px minmax(0, 1fr);
    gap: 16px;
    align-items: center;
  }
  .panel.with-lyrics .np-info {
    padding-bottom: 0;
  }
  .panel.with-lyrics h1 {
    font-size: var(--t-xl);
  }
  .panel.with-lyrics .artist {
    font-size: var(--t-md);
  }
  .panel.with-lyrics .cover-initial {
    font-size: 2rem;
  }
  .lyr-time {
    display: flex;
    flex: none;
    align-items: center;
    gap: 10px;
    font-size: var(--t-xs);
    color: var(--mist);
  }
  .lyr-time i {
    flex: 1;
    height: 3px;
    border-radius: 2px;
    background: linear-gradient(90deg, var(--porcelain) var(--p), rgba(232, 237, 234, 0.16) var(--p));
  }
  :global([dir="rtl"]) .lyr-time i {
    background: linear-gradient(270deg, var(--porcelain) var(--p), rgba(232, 237, 234, 0.16) var(--p));
  }
  /* A wide window: the player as it is on the left, the words beside it. */
  @media (min-width: 1200px) and (min-height: 600px) {
    .panel.with-lyrics {
      display: grid;
      grid-template-columns: minmax(0, 560px) minmax(0, 1fr);
      grid-template-rows: minmax(0, 1fr) auto auto auto minmax(0, 1fr);
      column-gap: clamp(32px, 4vw, 72px);
      row-gap: 22px;
      overflow: hidden;
    }
    .panel.with-lyrics > :global(*) {
      margin: 0;
      max-width: none;
    }
    .panel.with-lyrics > .lyr-time {
      display: none;
    }
    .panel.with-lyrics .np {
      grid-column: 1;
      grid-row: 2;
      grid-template-columns: 120px minmax(0, 1fr);
      gap: 24px;
      align-items: end;
    }
    .panel.with-lyrics h1 {
      font-size: var(--t-2xl);
    }
    .panel.with-lyrics .artist {
      font-size: var(--t-lg);
    }
    .panel.with-lyrics .cover-initial {
      font-size: 4rem;
    }
    .panel.with-lyrics > :global(.display) {
      grid-column: 1;
      grid-row: 3;
    }
    .panel.with-lyrics > .keys {
      grid-column: 1;
      grid-row: 4;
      /* (closer together: with room for the time the sleep timer has left) */
      gap: 12px;
    }
    .panel.with-lyrics > :global(.lyrics) {
      grid-column: 2;
      grid-row: 1 / -1;
      max-width: 760px;
      min-height: 0;
    }
  }
  /* phones: the cover and title in a row, then the words */
  @media (max-width: 700px), (max-height: 500px) {
    .panel.with-lyrics {
      overflow: hidden;
      gap: 14px;
    }
    .panel.with-lyrics .np {
      grid-template-columns: 56px minmax(0, 1fr);
      justify-items: start;
      text-align: start;
      gap: 14px;
    }
    .panel.with-lyrics .np .cover {
      width: 56px;
      border-radius: var(--r-sm);
    }
    .panel.with-lyrics .link {
      text-align: start;
    }
    .panel.with-lyrics h1 {
      font-size: var(--t-lg);
      margin-bottom: 0;
    }
    .panel.with-lyrics .artist {
      font-size: var(--t-sm);
    }
    .panel.with-lyrics .album {
      display: none;
    }
    .panel.with-lyrics > :global(.lyrics) {
      order: 1;
      min-height: 0;
    }
    .panel.with-lyrics > .lyr-time {
      order: 2;
    }
    .panel.with-lyrics > .keys {
      order: 3;
    }
  }
  /* a phone held sideways: title and keys on the left, the words on the right */
  @media (max-height: 500px) and (min-width: 600px) {
    .panel.with-lyrics {
      display: grid;
      grid-template-columns: minmax(0, 1fr) minmax(0, 1.3fr);
      grid-template-rows: minmax(0, 1fr) auto auto auto minmax(0, 1fr);
      column-gap: 28px;
    }
    .panel.with-lyrics > :global(*) {
      margin: 0;
    }
    .panel.with-lyrics .np {
      grid-column: 1;
      grid-row: 2;
    }
    .panel.with-lyrics > .lyr-time {
      grid-column: 1;
      grid-row: 3;
    }
    .panel.with-lyrics > .keys {
      grid-column: 1;
      grid-row: 4;
    }
    .panel.with-lyrics > :global(.lyrics) {
      grid-column: 2;
      grid-row: 1 / -1;
    }
  }

  /* --- an upright phone's player: the switch, what it shows (filling what's left), the title,
     the slider, the keys and the signal strip, on one screen with no scrolling --- */
  @media (max-width: 700px) and (min-height: 501px) {
    .panel.phone-np {
      overflow: hidden;
      gap: 14px;
      padding-top: 10px;
      padding-bottom: 14px;
    }
    /* (in the order written: the phone rules above lift the keys over the readout) */
    .panel.phone-np > :global(*),
    .panel.phone-np > .keys {
      order: 0;
      margin: 0;
      max-width: none;
    }
    /* three equal segments, each as wide as the longest name: the middle one sits on the
       screen's centre line whatever the words are */
    .panel.phone-np > .faces {
      align-self: center;
      width: auto;
      flex: none;
      display: grid;
      grid-template-columns: repeat(3, 1fr);
      gap: 2px;
      padding: 3px;
    }
    .faces button {
      padding: 6px 18px;
      font-size: var(--t-sm);
      color: var(--mist);
      text-align: center;
    }
    /* room for the name in bold, so choosing it changes no width */
    .faces button::after {
      content: attr(data-label);
      display: block;
      height: 0;
      overflow: hidden;
      visibility: hidden;
      font-weight: 600;
    }
    .faces button.sel {
      color: var(--porcelain);
      font-weight: 600;
    }
    .faces button:disabled {
      color: var(--slate-500);
    }
    /* the classic look's segments (the glass look draws its own: glass.css) */
    :global(html:not([data-look="glass"])) .faces {
      border-radius: var(--r-md);
      background: var(--slate-900);
    }
    :global(html:not([data-look="glass"])) .faces button {
      border-radius: var(--r-md);
    }
    :global(html:not([data-look="glass"])) .faces button.sel {
      background: var(--slate-600);
    }
    /* takes the height the rest leaves; the cover is the biggest square that fits in it */
    .panel.phone-np > .face {
      flex: 1 1 0;
      min-height: 0;
      display: flex;
      align-items: center;
      justify-content: center;
      container-type: size;
    }
    .face .cover {
      width: min(100cqw, 100cqh);
      flex: none;
      border-radius: var(--r-lg);
      box-shadow:
        0 0 0 1px rgba(255, 255, 255, 0.08),
        0 18px 40px rgba(0, 0, 0, 0.45);
    }
    .face .cover-initial {
      font-size: 5rem;
    }
    .face > :global(.display) {
      width: 100%;
      max-height: 100%;
      overflow-y: auto;
      overscroll-behavior: contain;
    }
    .face > :global(.lyrics) {
      width: 100%;
      height: 100%;
      min-height: 0;
    }
    .strip-slot {
      flex: none;
      min-height: 44px;
    }
    .np-title {
      flex: none;
      display: flex;
      align-items: flex-start;
      gap: 8px;
    }
    .np-names {
      flex: 1;
      min-width: 0;
    }
    .np-title h1 {
      margin: 0;
      font-size: var(--t-xl);
      white-space: nowrap;
      overflow: hidden;
      text-overflow: ellipsis;
    }
    .np-title .sub {
      margin: 2px 0 0;
      color: var(--mist);
      white-space: nowrap;
      overflow: hidden;
      text-overflow: ellipsis;
    }
    .np-title h1.idle + .sub {
      white-space: normal;
    }
    .np-title .link {
      text-align: start;
    }
    .np-title .np-stars {
      margin: 4px 0 0;
      margin-inline-start: -6px;
    }
    .heart {
      flex: none;
      display: grid;
      place-items: center;
      width: 44px;
      height: 44px;
      margin: -6px -10px 0 0;
      border-radius: 50%;
      color: var(--mist);
    }
    .heart.on {
      color: var(--porcelain);
    }
    .heart:disabled {
      color: var(--slate-500);
    }
    /* the heart is in the title row, the words in the switch: the keys are the five of the
       transport and the sleep timer, in one row across */
    .phone-np .keys {
      display: flex;
      justify-content: space-between;
      align-items: center;
      padding-inline: 4px;
    }
    .phone-np .keys::before {
      content: none;
    }
    .phone-np .end-keys {
      display: contents;
    }
    .phone-np .keys > .fav-key,
    .phone-np .end-keys > .lyr-key {
      display: none;
    }
    .phone-np .keys .key.mode {
      order: 0;
    }
  }

  /* --- the phone tab bar: the chosen tab's icon and name come alive when it is chosen, each
     icon in its own way (the ring opens out, the tiles land one by one, the waves go out, the
     servers stack up and light, the sliders move, the lines fill in), as Telegram's iOS tab bar
     does. Only transforms and opacity, once per choice; nothing loops, and no part ever
     vanishes (the icon stays readable through it). `.live` (lens.ts) keeps the first screen still. --- */
  @media (max-width: 700px), (max-height: 500px) {
    .tabbar :global(.ti *) {
      transform-box: fill-box;
      transform-origin: center;
    }
    .tabbar:global(.live) button.sel .ti {
      animation: tab-pop 520ms linear both;
    }
    .tabbar:global(.live) button.sel .tl {
      animation: tab-name 420ms cubic-bezier(0.2, 0.9, 0.3, 1.2) both;
    }
    .tabbar:global(.live) button.sel .ti-player .ring {
      animation: tab-turn 520ms cubic-bezier(0.3, 1.5, 0.5, 1) both;
    }
    .tabbar:global(.live) button.sel .ti-player .dot,
    .tabbar:global(.live) button.sel .ti-streaming .dot {
      animation: tab-dot 480ms cubic-bezier(0.3, 1.6, 0.5, 1) 60ms both;
    }
    .tabbar:global(.live) button.sel .ti-library rect {
      animation: tab-tile 460ms cubic-bezier(0.3, 1.5, 0.5, 1) calc(var(--i) * 55ms) both;
    }
    .tabbar:global(.live) button.sel .ti-streaming .wave {
      transform-origin: center bottom;
      animation: tab-wave 520ms cubic-bezier(0.2, 1.3, 0.4, 1) calc(80ms + var(--i) * 90ms) both;
    }
    .tabbar:global(.live) button.sel .ti-network .box {
      animation: tab-tile 460ms cubic-bezier(0.3, 1.5, 0.5, 1) calc(var(--i) * 70ms) both;
    }
    .tabbar:global(.live) button.sel .ti-network .dot {
      animation: tab-dot 480ms cubic-bezier(0.3, 1.6, 0.5, 1) calc(140ms + var(--i) * 70ms) both;
    }
    .tabbar:global(.live) button.sel .ti-eq .knob {
      animation: tab-knob 620ms cubic-bezier(0.4, 0, 0.2, 1) calc(var(--i) * 60ms) both;
    }
    .tabbar:global(.live) button.sel .ti-queue path {
      transform-origin: left center;
      animation: tab-line 420ms cubic-bezier(0.2, 1.2, 0.4, 1) calc(var(--i) * 70ms) both;
    }
  }
  /* a damped spring: squeezed as the finger lands, over-full, settling */
  @keyframes tab-pop {
    0% { transform: scale(1); }
    18% { transform: scale(0.82); }
    46% { transform: scale(1.14) translateY(-1px); }
    68% { transform: scale(0.97); }
    84% { transform: scale(1.02); }
    100% { transform: scale(1); }
  }
  @keyframes tab-name {
    from { transform: translateY(3px) scale(0.94); }
    to { transform: none; }
  }
  @keyframes tab-turn {
    0% { transform: scale(0.7); opacity: 0.5; }
    100% { transform: scale(1); opacity: 1; }
  }
  @keyframes tab-dot {
    0% { transform: scale(0.45); }
    100% { transform: scale(1); }
  }
  @keyframes tab-tile {
    0% { transform: scale(0.55); opacity: 0.4; }
    100% { transform: scale(1); opacity: 1; }
  }
  @keyframes tab-wave {
    0% { transform: scale(0.6); opacity: 0.35; }
    100% { transform: scale(1); opacity: 1; }
  }
  @keyframes tab-knob {
    0%, 100% { transform: none; }
    45% { transform: translateY(var(--d)); }
  }
  @keyframes tab-line {
    0% { transform: scaleX(0.35); opacity: 0.45; }
    100% { transform: scaleX(1); opacity: 1; }
  }
  @media (prefers-reduced-motion: reduce) {
    .tabbar :global(.ti),
    .tabbar :global(.ti *),
    .tabbar :global(.tl) {
      animation: none !important;
    }
  }
  /* what a swipe or the playlist picker just did: a short line above the player bar */
  .said {
    position: fixed;
    left: 50%;
    bottom: calc(var(--safe-bottom, env(safe-area-inset-bottom)) + 170px);
    transform: translateX(-50%);
    z-index: 90;
    max-width: calc(100vw - 32px);
    margin: 0;
    padding: 10px 16px;
    border-radius: var(--r-lg);
    background: var(--porcelain);
    color: var(--ink);
    font-size: var(--t-sm);
    font-weight: 600;
    white-space: nowrap;
    overflow: hidden;
    text-overflow: ellipsis;
    box-shadow: 0 10px 30px rgba(5, 12, 15, 0.5);
    animation: said-in 180ms cubic-bezier(0.2, 0.8, 0.2, 1) both;
  }
  @media (min-width: 701px) and (min-height: 501px) {
    .said {
      bottom: 110px;
    }
  }
  @keyframes said-in {
    from {
      opacity: 0;
      transform: translate(-50%, 8px);
    }
  }
  @media (prefers-reduced-motion: reduce) {
    .said {
      animation: none;
    }
  }
</style>
