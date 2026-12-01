<script lang="ts">
  // Where the track is, and a slider to move there: under the readout on a computer, under the
  // title on a phone (Display's own copy steps aside there).
  import { clock } from "./api";
  import { t } from "./i18n.svelte";

  let {
    position,
    duration,
    disabled = false,
    large = false,
    onseek,
  }: {
    position: number;
    duration: number;
    disabled?: boolean;
    /** A phone: a taller touch area and the knob always shown. */
    large?: boolean;
    onseek: (seconds: number) => void;
  } = $props();

  let scrubbing = $state<number | null>(null);
  let shown = $derived(scrubbing ?? position);
</script>

<!-- media time runs left to right in every language (like the transport keys) -->
<div class="scrub" class:large dir="ltr">
  <span class="t num">{clock(shown)}</span>
  <input
    type="range"
    min="0"
    max={duration || 1}
    step="0.1"
    value={shown}
    style={`--p: ${duration ? (shown / duration) * 100 : 0}%`}
    aria-label={t("display.scrub")}
    {disabled}
    oninput={(e) => (scrubbing = +(e.target as HTMLInputElement).value)}
    onchange={(e) => {
      onseek(+(e.target as HTMLInputElement).value);
      scrubbing = null;
    }}
  />
  <span class="t num">{clock(duration)}</span>
</div>

<style>
  .scrub {
    display: grid;
    grid-template-columns: 44px 1fr 44px;
    align-items: center;
    gap: 10px;
    margin-top: 14px;
  }
  .t {
    font-size: var(--t-sm);
    color: var(--mist);
  }
  .t:last-child {
    text-align: end;
  }
  input {
    -webkit-appearance: none;
    appearance: none;
    width: 100%;
    height: 18px;
    background: transparent;
    cursor: pointer;
    margin: 0;
  }
  input:disabled {
    cursor: default;
  }
  input::-webkit-slider-runnable-track {
    height: 4px;
    border-radius: 2px;
    background: linear-gradient(90deg, var(--porcelain) var(--p), #1f3039 var(--p));
  }
  input::-webkit-slider-thumb {
    -webkit-appearance: none;
    width: 12px;
    height: 12px;
    margin-top: -4px;
    border-radius: 50%;
    background: var(--porcelain);
    opacity: 0;
  }
  .scrub:hover input:not(:disabled)::-webkit-slider-thumb,
  input:focus-visible::-webkit-slider-thumb {
    opacity: 1;
  }

  /* A phone: the bar spans the width, the two times sit under its ends, and the whole 44px
     row takes the thumb. */
  .scrub.large {
    grid-template-columns: 1fr 1fr;
    grid-template-areas: "bar bar" "now end";
    row-gap: 0;
    margin-top: 0;
  }
  .large input {
    grid-area: bar;
    height: 32px;
  }
  .large .t {
    font-size: var(--t-xs);
  }
  .large .t:first-child {
    grid-area: now;
  }
  .large .t:last-child {
    grid-area: end;
  }
  .large input::-webkit-slider-thumb {
    width: 14px;
    height: 14px;
    margin-top: -5px;
    opacity: 1;
  }
  .large input:disabled::-webkit-slider-thumb {
    opacity: 0;
  }
</style>
