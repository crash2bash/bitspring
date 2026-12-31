<script lang="ts">
  import { onMount, untrack } from "svelte";
  import { api, deviceLabel, dsdName, dsdNoteText, dsdOutNoteText, filePath, isAndroid, isIOS, isWindows, khz, layoutName, osMixer, signalNow, systemVolumeAtUnity, transportLabel, truncation, type Level, type NowPlaying, type Status } from "./api";
  import { list, num, sentences, t } from "./i18n.svelte";
  import { sheetCovers } from "./sheet";
  import Scrub from "./Scrub.svelte";

  let {
    now,
    status,
    waiting = null,
    testing = false,
    error = null,
    deviceName,
    sweepKey = 0,
    part = "all",
    modeHint = false,
    onmode,
    onseek,
    onopen,
  }: {
    now: NowPlaying | null;
    status: Status;
    /** The title of the queue's track that waits to resume (nothing plays: `now` is null; the
     *  status has its place). */
    waiting?: string | null;
    testing?: boolean;
    error?: string | null;
    deviceName: string;
    /** Changes on each new track: replays the one "cable lights up" sweep. */
    sweepKey?: number;
    /** "all": the readout with the slider under it. "readout": without the slider (a phone
     *  keeps it under the title). "strip": one line, the lamp and the rates, that opens the
     *  readout (`onopen`); no meters, so nothing ticks. */
    part?: "all" | "readout" | "strip";
    /** Under the verdict, the way to Bit-perfect mode (`onmode`): the signal isn't bit-perfect
     *  and the output can have the mode. */
    modeHint?: boolean;
    onmode?: () => void;
    onseek: (seconds: number) => void;
    onopen?: () => void;
  } = $props();

  let signal = $derived(now?.signal ?? null);
  // (A DTS-CD is what the engine says, not its FLAC or WAV.)
  let format = $derived(now && !testing ? (signal?.sourceFormat ?? filePath(now.path).split(".").pop()?.toUpperCase() ?? null) : null);
  /** The source's channels, when it isn't plain stereo ("5.1", "Mono"). */
  let layout = $derived(signal && signal.layout !== "Stereo" ? layoutName(signal.layout) : null);

  // ---- signal path ---------------------------------------------------------------------------
  /** The gain the track plays at. The signal path has it as it stood when the track started;
   *  a track nobody measured before is measured as it loads, so the status says where it
   *  stands now (once it speaks of this track). */
  let trackLevel = $derived.by((): Level | null => {
    if (!signal) return null;
    if (status.active && now && status.nowRev === now.rev) return status.level;
    return signal.levelBasis !== null && signal.levelDb !== null ? { db: signal.levelDb, basis: signal.levelBasis, limited: signal.levelLimited } : null;
  });
  let processing = $derived.by(() => {
    if (!signal) return [] as string[];
    const steps: string[] = [];
    if (signal.dsdRate !== null && !signal.dop) steps.push(t("step.dsdToPcm", { dsd: dsdName(signal.dsdRate), rate: khz(signal.sourceRate) }));
    if (signal.downmix)
      steps.push(t("step.downmix", { from: layoutName(signal.layout), to: layoutName(signal.downmix.to), db: num(signal.downmix.gainDb) }));
    if (signal.resampled) {
      const rates = { from: khz(signal.sourceRate), to: khz(signal.deviceRate) };
      // A long filter is named, with its length where it has a choice of one.
      const f = signal.upsampleFilter;
      if (f === "apodizing") steps.push(t("step.resampleApodizing", rates));
      else if (f) steps.push(t(f === "linear" ? "step.resampleLinear" : "step.resampleMinimum", { ...rates, length: t(`enh.len.${signal.upsampleTaps}`) }));
      else steps.push(t("step.resample", rates));
    }
    if (signal.eq) steps.push(t(signal.eqLinear ? "step.eqLinear" : "step.eq", { name: signal.eq }));
    if (signal.convolution) steps.push(t("step.convolution", { name: signal.convolution }));
    if (signal.crossfeed) steps.push(t(`step.crossfeed.${signal.crossfeed}`));
    if (signal.headroomDb !== null)
      steps.push(t(signal.headroomMeasured ? "step.headroom" : "step.headroomPending", { db: num(signal.headroomDb) }));
    if (signal.restoreFromHz !== null) steps.push(t("step.restore", { rate: khz(signal.restoreFromHz) }));
    if (trackLevel) {
      // A gain shows its sign: +2.1 dB lifts a quiet track, −6.3 dB tames a loud one.
      const db = (trackLevel.db > 0.05 ? "+" : "") + num(trackLevel.db);
      const limited = trackLevel.limited && trackLevel.basis !== "peak" ? "Limited" : "";
      steps.push(t(`step.level.${trackLevel.basis}${trackLevel.basis === "unknown" ? "" : limited}`, { db }));
    }
    // The last thing done: everything above works on PCM, which is then encoded to DSD.
    if (signal.dsdOut)
      steps.push(t(signal.dsdOutOrder === 5 ? "step.pcmToDsd5" : "step.pcmToDsd7", { dsd: `DSD${signal.dsdOut}`, rate: khz(signal.deviceRate) }));
    // The player's own volume, for a DAC with none: the last thing done to the samples.
    if (status.volumeDb !== null) steps.push(t("step.volume", { db: status.volumeDb <= -120 ? "−∞" : num(status.volumeDb) }));
    return steps;
  });

  let duration = $derived(status.duration || now?.duration || 0);

  /** Bit-perfect, and bits cut on the way in, as they stand now. */
  let bits = $derived(now ? signalNow(now, status) : null);
  /** The path is bit-perfect and no software volume scales the samples now. */
  let exactAtUnity = $derived(!!bits?.bitPerfect && status.volumeDb === null);
  /** …and iOS's own volume doesn't either: the DAC gets the file's own samples. */
  let exact = $derived(exactAtUnity && systemVolumeAtUnity(status));

  let links = $derived.by(() => {
    if (!signal) return null;
    const decode = bits?.sourceTruncated ? truncation(signal) : null;
    const parts = [...processing];
    if (!signal.exclusive) parts.push(osMixer());
    const toDac = parts.length ? list(parts) : null;
    const out =
      signal.transport === "Bluetooth" ? t("step.bluetooth") : signal.transport === "AirPlay" ? t("step.airplay") : null;
    return { decode, toDac, out };
  });

  let clipping = $derived(status.peakDb !== null && status.peakDb > -0.1);

  /** What reaches the DAC as DSD in DoP: a DSD file as it is, or PCM encoded to DSD. */
  let dsdShown = $derived(signal?.dop && signal.dsdRate ? dsdName(signal.dsdRate) : signal?.dsdOut ? `DSD${signal.dsdOut}` : null);

  let lamp = $derived.by(() => {
    if (error) return { tone: "alarm", text: t("lamp.error") };
    if (waiting) return { tone: "off", text: t("signal.resumeReady") };
    if (!signal) return { tone: "off", text: t("lamp.noSignal") };
    if (testing) return { tone: "ok", text: t("test.title") };
    if (clipping) return { tone: "alarm", text: t("lamp.clipping") };
    // For the seconds two tracks overlap, nothing is bit-perfect: the lamp says so.
    if (status.crossfading) return { tone: "dsp", text: t("lamp.crossfade") };
    if (exact) return { tone: "ok", text: t("signal.bitPerfect") };
    if (processing.length) return { tone: "dsp", text: t("signal.processing") };
    if (signal.sourceLossy && signal.exclusive) return { tone: "ok", text: t("lamp.unchanged") };
    return { tone: "dsp", text: t("lamp.altered") };
  });

  let verdict = $derived.by(() => {
    if (error) return error;
    if (waiting) return t("signal.resumeHint");
    if (!signal || !links) return t("verdict.empty");
    if (testing) return t("verdict.test");
    if (status.crossfading)
      return sentences([t("verdict.crossfade"), exact ? t("verdict.crossfadeAfter") : steady()]);
    return steady();
  });

  /** What the path does to the signal outside a crossfade. */
  function steady(): string {
    if (!signal || !links) return t("verdict.empty");
    // Only a DSD file can go bit-perfect as DoP; PCM encoded to DSD is processing.
    if (exact && signal.dop) return t("verdict.dop");
    // DSD output was chosen and PCM plays: said after whatever else is said, bit-perfect or not.
    const noDsdOut = signal.dsdOutNote && t("verdict.noDsdOut", { reason: dsdOutNoteText(signal.dsdOutNote) });
    // iOS may scale the samples by the system volume (unless the DAC takes the volume itself).
    if (exactAtUnity && !systemVolumeAtUnity(status))
      return sentences([t("verdict.iosVolume"), noDsdOut]);
    // A wired DAC on the iPhone with the slider below maximum: iOS may scale the samples if
    // the keys move this DAC's volume (and doesn't if it locks them, as for the FiiO Q7).
    const wiredHint = status.wiredVolume != null && status.wiredVolume < 0.999 && t("verdict.iosVolumeWired");
    if (exact) return sentences([t(signal.transport === "Network" ? "verdict.network" : "verdict.bitPerfect"), wiredHint, noDsdOut]);
    const reasons = list([links.decode, links.toDac, links.out]);
    if (!reasons && signal.sourceLossy) return sentences([t("verdict.lossy"), noDsdOut]);
    return sentences([
      t(processing.length ? "verdict.processed" : "verdict.changed", { reasons }),
      clipping && t("verdict.clip"),
      signal.dsdNote && t("verdict.noDop", { reason: dsdNoteText(signal.dsdNote) }),
      noDsdOut,
    ]);
  }

  // ---- level meters ----------------------------------------------------------------------------
  const FLOOR = -60;
  const SEGMENTS = 30;
  const segDb = (i: number) => FLOOR + ((i + 1) * -FLOOR) / SEGMENTS; // top edge of segment i

  let root: HTMLElement | undefined = $state();
  let level = $state([FLOOR, FLOOR]);
  let hold = $state([FLOOR, FLOOR]);
  let holdAt = [0, 0];

  // The meters move once a frame while music plays, and for as long as they take to fall back
  // after it stops; then the frames stop too, until it plays again (a window at rest draws
  // nothing). Out of sight (the queue screen on a phone hides it; a phone sheet covers it) they
  // neither ask the engine nor repaint: on a phone each repaint also redraws the glass blur
  // behind this pane.
  let playing = $derived(status.active && !status.paused);
  let alive = false;
  let running = false;
  let last = 0;
  let wasHidden = false;
  function startMeters() {
    if (!alive || running || part === "strip") return;
    running = true;
    requestAnimationFrame(tick);
  }
  const atRest = () => level.every((v) => v <= FLOOR) && hold.every((v) => v <= FLOOR);
  async function tick(t: number) {
    if (!alive) {
      running = false;
      return;
    }
    // (checkVisibility: Safari 17.4 on; older iPhones go by offsetParent, null under display: none)
    const hidden = !root || !(root.checkVisibility ? root.checkVisibility() : root.offsetParent !== null) || sheetCovers();
    if (hidden) {
      wasHidden = true;
      // (Nothing playing and nothing to see: the meters are down by the time they show again.)
      if (!playing) {
        level = [FLOOR, FLOOR];
        hold = [FLOOR, FLOOR];
      }
    } else if (t - last >= 40) {
      last = t;
      // the engine keeps the loudest peak since it was last asked: after a pause in asking,
      // that one is old news
      if (playing && wasHidden) await api.meter();
      wasHidden = false;
      const peaks = playing ? await api.meter() : [FLOOR, FLOOR];
      for (const c of [0, 1]) {
        // Instant attack, ~20 dB/s release — the usual peak-meter ballistics.
        level[c] = Math.max(peaks[c], level[c] - 0.8, FLOOR);
        // The peak mark holds for 1.5 s, then sinks at ~10 dB/s until the level meets it:
        // snapping straight down to the level made it jump about.
        if (level[c] >= hold[c]) {
          hold[c] = level[c];
          holdAt[c] = t;
        } else if (t - holdAt[c] > 1500) {
          hold[c] = Math.max(level[c], hold[c] - 0.4);
        }
      }
    }
    if (!playing && atRest()) {
      running = false;
      return;
    }
    requestAnimationFrame(tick);
  }
  onMount(() => {
    alive = true;
    startMeters();
    return () => (alive = false);
  });
  $effect(() => {
    if (playing) untrack(startMeters);
  });

  /** The one segment the held peak falls in (segment i spans (segDb(i) − step, segDb(i)]), or −1. */
  function holdSegment(c: number) {
    if (hold[c] <= FLOOR + 1) return -1;
    return Math.min(SEGMENTS - 1, Math.max(0, Math.ceil(((hold[c] - FLOOR) * SEGMENTS) / -FLOOR) - 1));
  }
  let holdSeg = $derived([holdSegment(0), holdSegment(1)]);

  function segClass(i: number, c: number) {
    const db = segDb(i);
    // Within 2 dB of the hold used to light two neighbours whenever the peak sat between
    // edges, so the mark flickered between one segment and two.
    const lit = level[c] >= db - 0.01 || i === holdSeg[c];
    const zone = db > -1 ? "hot" : db > -12 ? "warm" : "cool";
    return `${zone}${lit ? " lit" : ""}`;
  }

  // ---- the glass look's light under the pointer ----------------------------------------------
  // Moved by transform, at most once a frame: setting custom properties on the pane instead
  // restyled the whole readout on every pointer move.
  let glintBox: DOMRect | null = null;
  let glintAt: [number, number] | null = null;
  function glint(e: PointerEvent) {
    if (e.pointerType !== "mouse" || document.documentElement.dataset.look !== "glass") return;
    const pane = e.currentTarget as HTMLElement;
    glintBox ??= pane.getBoundingClientRect();
    const queued = glintAt !== null;
    glintAt = [e.clientX - glintBox.left, e.clientY - glintBox.top];
    if (queued) return;
    requestAnimationFrame(() => {
      if (!glintAt) return;
      const [x, y] = glintAt;
      glintAt = null;
      for (const i of pane.querySelectorAll<HTMLElement>(".glint > i")) i.style.transform = `translate3d(${x}px, ${y}px, 0)`;
    });
  }

  // ---- the strip: the rates in one line ------------------------------------------------------
  /** "FLAC 192/24 → 48/32", or "FLAC 96/24" when the DAC gets what the file holds. */
  let rates = $derived.by(() => {
    if (!signal || testing) return null;
    const from = signal.dsdRate !== null ? dsdName(signal.dsdRate) : signal.sourceBits === null ? khz(signal.sourceRate) : `${khz(signal.sourceRate)}/${signal.sourceBits}`;
    const to = dsdShown ? `${dsdShown} DoP` : `${khz(signal.deviceRate)}/${signal.dacBits}`;
    // (a DSD file as DoP: "DSF DSD64 DoP", not "DSD64 → DSD64 DoP")
    const same = to === from || to === `${from} DoP`;
    return [format, same ? to : `${from} → ${to}`].filter(Boolean).join(" ");
  });
</script>

{#if part === "strip"}
<button class="strip" onclick={onopen} aria-label={list([t("np.openSignal"), lamp.text, rates ?? ""].filter(Boolean))}>
  <span class="lamp {lamp.tone}"><i aria-hidden="true"></i>{lamp.text}</span>
  {#if rates}<span class="rates num" dir="ltr">{rates}</span>{/if}
  <svg class="up" width="14" height="14" viewBox="0 0 14 14" aria-hidden="true"><path d="M3 9l4-4 4 4" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round" /></svg>
</button>
{:else}

<!-- the glass look lights the pane where the pointer is (glass.css draws the .glint layers) -->
<section class="display" bind:this={root} aria-label={t("display.label")} onpointerenter={() => (glintBox = null)} onpointermove={glint}>
  <span class="glint" aria-hidden="true"><i></i></span>
  <span class="glint rim" aria-hidden="true"><i></i></span>
  <div class="top">
    <span class="lamp {lamp.tone}" role="status"><i aria-hidden="true"></i>{lamp.text}</span>
    {#if signal}
      <span class="where">{list([deviceLabel(deviceName), transportLabel(signal.transport)])}</span>
    {/if}
  </div>

  <div class="readout">
    <div class="digits" class:dim={!signal}>
      <!-- The figures are what the DAC gets, the line under them the file: said, as the two
           differ (a 24-bit file in a DAC's 32-bit words reads "32 bit"); not over Bluetooth or
           AirPlay, nor to a virtual or aggregate device, nor on iOS or through Android's or
           Windows' shared mixer, where only the stream handed to the system is known. -->
      {#if signal && !isIOS && !((isAndroid || isWindows) && !signal.exclusive) && !["Bluetooth", "AirPlay", "Virtual", "Aggregate"].includes(signal.transport)}<p class="at-dac">{t("signal.atDac")}</p>{/if}
      {#if dsdShown}
        <span class="value num">{dsdShown}</span><span class="unit">DoP</span>
      {:else}
        <span class="value num">{signal ? khz(signal.deviceRate) : "– –"}</span><span class="unit">{t("unit.khz")}</span>
        <span class="value num bits">{signal?.dacBits ?? "– –"}</span><span class="unit">{t("unit.bit")}</span>
      {/if}
      <p class="source">
        {#if signal && !testing}
          {#if signal.dsdRate !== null}
            {t("source.file", { details: list([dsdName(signal.dsdRate), `${num(signal.dsdRate / 1e6, { maximumFractionDigits: 2 })} ${t("unit.mhz")}`, format, layout]) })}
          {:else}
            {t("source.file", { details: list([`${khz(signal.sourceRate)} ${t("unit.khz")}`, signal.sourceBits !== null && t("source.bits", { bits: signal.sourceBits }), format, layout]) })}
          {/if}
        {:else if testing}
          {t("source.test")}
        {:else}
          {waiting ?? t("source.waiting")}
        {/if}
      </p>
    </div>

    <!-- a level meter reads left to right in every language, like the scale under it -->
    <div class="meters" aria-hidden="true" dir="ltr">
      {#each ["L", "R"] as ch, c (ch)}
        <div class="meter">
          <span class="ch">{ch}</span>
          <span class="ladder">
            {#each Array(SEGMENTS) as _, i (i)}<b class={segClass(i, c)}></b>{/each}
          </span>
          <span class="db num">{level[c] <= FLOOR ? "−∞" : Math.round(level[c]).toString().replace("-", "−")}</span>
        </div>
      {/each}
      <div class="scale num">
        {#each [-60, -40, -20, -12, -6, 0] as d (d)}
          <span style={`left: ${((d - FLOOR) / -FLOOR) * 100}%`}>{d === 0 ? "0" : String(d).replace("-", "−")}</span>
        {/each}
      </div>
    </div>
  </div>

  {#if signal && links}
    {#key sweepKey}
      <ol class="chain">
        <li class="node">{t("chain.file")}<small>{format ?? t("chain.test")}</small></li>
        <li class="link" class:altered={links.decode} style="--i: 0"><span class="cable"></span></li>
        <li class="node">{t("chain.engine")}<small>{t(processing.length ? "chain.processing" : "chain.unchanged")}</small></li>
        <li class="link" class:altered={links.toDac} style="--i: 1"><span class="cable"></span></li>
        <li class="node">{deviceLabel(deviceName)}<small>{t(signal.integerMode ? "chain.integer" : signal.dacFloat ? "chain.float" : "chain.hal")}</small></li>
        <li class="link" class:altered={links.out} style="--i: 2"><span class="cable"></span></li>
        <li class="node">{t("chain.headphones")}<small>{t(links.out ? "chain.lossy" : "chain.lossless")}</small></li>
      </ol>
    {/key}
  {/if}

  <p class="verdict {lamp.tone}">{verdict}</p>
  {#if modeHint && onmode && !error}
    <!-- (Where the mode is turned on: the output's panel.) -->
    <p class="mode-hint">{t("bp.signalHint")} <button class="mode-link" onclick={onmode}>{t("bp.title")}</button></p>
  {/if}

  {#if part === "all"}
    <Scrub position={status.position} {duration} disabled={!(signal || (waiting && duration)) || testing} {onseek} />
  {/if}
</section>
{/if}

<style>
  .display {
    --glass: #0e181c;
    position: relative;
    background:
      linear-gradient(180deg, rgba(232, 237, 234, 0.035), transparent 38%),
      var(--glass);
    border-radius: var(--r-lg);
    padding: 18px 22px 16px;
    /* recessed into the faceplate */
    box-shadow:
      inset 0 2px 10px rgba(0, 0, 0, 0.55),
      inset 0 0 0 1px rgba(0, 0, 0, 0.6),
      0 1px 0 rgba(232, 237, 234, 0.06);
  }

  .top {
    display: flex;
    justify-content: space-between;
    align-items: center;
    gap: 16px;
    font-size: var(--t-sm);
  }
  .lamp {
    display: inline-flex;
    align-items: center;
    gap: 8px;
    font-weight: 600;
  }
  .lamp i {
    width: 8px;
    height: 8px;
    border-radius: 50%;
    background: var(--slate-600);
  }
  .lamp.ok {
    color: var(--brass);
  }
  .lamp.ok i {
    background: var(--brass);
    box-shadow: 0 0 8px var(--brass-glow);
  }
  .lamp.dsp {
    color: var(--violet);
  }
  .lamp.dsp i {
    background: var(--violet);
    box-shadow: 0 0 8px rgba(140, 122, 230, 0.4);
  }
  .lamp.alarm {
    color: var(--alarm);
  }
  .lamp.alarm i {
    background: var(--alarm);
  }
  .lamp.off {
    color: var(--mist-dim);
  }
  .where {
    color: var(--mist);
    white-space: nowrap;
    overflow: hidden;
    text-overflow: ellipsis;
  }

  .readout {
    display: grid;
    grid-template-columns: auto minmax(220px, 1fr);
    gap: 36px;
    align-items: center;
    margin-top: 6px;
  }
  .digits {
    white-space: nowrap;
  }
  .value {
    font-weight: 600;
    font-size: 4.25rem;
    line-height: 1;
    letter-spacing: -0.02em;
    color: var(--porcelain);
  }
  .value.bits {
    margin-inline-start: 22px;
  }
  .unit {
    font-family: var(--font-display);
    font-size: var(--t-lg);
    color: var(--mist);
    margin-inline-start: 6px;
  }
  .digits.dim .value {
    color: var(--slate-500);
  }
  .at-dac {
    margin: 0 0 2px;
    color: var(--mist);
    font-size: var(--t-sm);
  }
  .source {
    margin: 4px 0 0;
    color: var(--mist);
    font-size: var(--t-sm);
  }

  .meters {
    display: grid;
    gap: 7px;
  }
  .meter {
    display: grid;
    grid-template-columns: 14px 1fr 30px;
    align-items: center;
    gap: 8px;
  }
  .ch,
  .db {
    font-size: var(--t-xs);
    color: var(--mist);
  }
  .db {
    text-align: right;
  }
  .ladder {
    display: grid;
    grid-template-columns: repeat(30, 1fr);
    gap: 2px;
    height: 12px;
  }
  .ladder b {
    border-radius: 1.5px;
    background: #1a272d;
  }
  .ladder b.cool.lit {
    background: #c5cfcb;
  }
  .ladder b.warm.lit {
    background: var(--brass);
  }
  .ladder b.hot.lit {
    background: var(--alarm);
  }
  .scale {
    position: relative;
    height: 12px;
    margin: 0 38px 0 22px;
    font-size: 10px;
    color: var(--mist-dim);
  }
  .scale span {
    position: absolute;
    transform: translateX(-50%);
  }

  .chain {
    list-style: none;
    margin: 20px 0 0;
    padding: 14px 0 0;
    border-top: 1px solid rgba(232, 237, 234, 0.06);
    display: grid;
    grid-template-columns: auto 1fr auto 1fr auto 1fr auto;
    align-items: center;
  }
  .node {
    display: flex;
    flex-direction: column;
    font-size: var(--t-sm);
    font-weight: 600;
    white-space: nowrap;
    max-width: 150px;
    overflow: hidden;
    text-overflow: ellipsis;
  }
  .node small {
    font-weight: 400;
    font-size: var(--t-xs);
    color: var(--mist);
  }
  .link {
    margin: 0 12px;
  }
  .cable {
    display: block;
    height: 3px;
    border-radius: 2px;
    background: var(--brass);
    box-shadow: 0 0 8px var(--brass-glow);
    transform-origin: left center;
  }
  :global([dir="rtl"]) .cable {
    transform-origin: right center;
    animation: light-up 420ms cubic-bezier(0.2, 0.7, 0.2, 1) both;
    animation-delay: calc(var(--i) * 160ms);
  }
  .link.altered .cable {
    background: repeating-linear-gradient(90deg, var(--violet) 0 8px, transparent 8px 13px);
    box-shadow: none;
  }
  @keyframes light-up {
    from {
      transform: scaleX(0);
      opacity: 0.2;
    }
    to {
      transform: scaleX(1);
      opacity: 1;
    }
  }

  .verdict {
    margin: 12px 0 0;
    font-size: var(--t-sm);
    color: var(--mist);
    max-width: 80ch;
  }
  .verdict.ok {
    color: var(--brass);
  }
  .verdict.dsp {
    color: var(--violet);
  }
  .verdict.alarm {
    color: var(--alarm);
  }
  /* The way to Bit-perfect mode: quiet, under the verdict, and the link to the switch. */
  .mode-hint {
    margin: 6px 0 0;
    font-size: var(--t-xs);
    color: var(--mist);
    max-width: 80ch;
  }
  .mode-link {
    padding: 0;
    font: inherit;
    font-weight: 600;
    color: var(--porcelain);
    text-decoration: underline;
    text-decoration-color: var(--slate-500);
    text-underline-offset: 3px;
  }
  .mode-link:hover {
    text-decoration-color: var(--porcelain);
  }

  /* --- the strip (a phone's cover and lyrics views): the lamp, the rates, a way up --- */
  .strip {
    display: flex;
    align-items: center;
    gap: 12px;
    width: 100%;
    min-height: 44px;
    padding: 8px 14px;
    border-radius: var(--r-lg);
    background: var(--slate-900);
    border: 1px solid var(--slate-600);
    font-size: var(--t-sm);
    text-align: start;
  }
  .strip .lamp {
    flex: none;
  }
  .rates {
    min-width: 0;
    flex: 1;
    overflow: hidden;
    white-space: nowrap;
    text-overflow: ellipsis;
    font-family: var(--font-display);
    font-size: var(--t-md);
    color: var(--porcelain);
    text-align: end;
  }
  .up {
    flex: none;
    margin-inline-start: auto;
    color: var(--mist);
  }
  .strip:active {
    background: var(--slate-700);
  }

  @media (max-height: 700px) {
    .value {
      font-size: 3.25rem;
    }
    .chain {
      margin-top: 14px;
      padding-top: 10px;
    }
  }

  @media (max-width: 1040px) {
    .value {
      font-size: 3.25rem;
    }
    .readout {
      grid-template-columns: 1fr;
      gap: 14px;
    }
  }

  /* an upright phone's Signal view: the readout shares the screen with the title and the
     keys, so it is a little tighter (a long verdict, like the iPhone volume one, still fits) */
  @media (max-width: 700px) and (min-height: 501px) {
    .display {
      padding: 14px 16px 12px;
    }
    .value {
      font-size: 2.75rem;
    }
    .readout {
      gap: 10px;
    }
    .chain {
      margin-top: 12px;
      padding-top: 10px;
    }
    .verdict {
      margin-top: 8px;
    }
  }

  @media (max-width: 700px), (max-height: 500px) {
    /* "Hovedtelefoner", "celočíselně, přímo": two short lines (hyphenated in the UI's language)
       rather than a cut word */
    .node {
      max-width: 84px;
      white-space: normal;
      hyphens: auto;
      line-height: 1.25;
    }
    .link {
      margin: 0 6px;
    }
  }
</style>
