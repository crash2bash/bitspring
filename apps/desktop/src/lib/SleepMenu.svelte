<script lang="ts">
  // The sleep timer's menu, over its key: what it does, or how long it still has; the times to
  // choose from, the end of the track (while there is one), and off. A choice starts it over.
  // (The Android app's SleepSheetContent.)
  import { t } from "./i18n.svelte";
  import PopMenu from "./PopMenu.svelte";
  import { SLEEP_MINUTES, type SleepTimer } from "./sleepTimer";

  let {
    at,
    sleep,
    says,
    canWaitForTrack,
    onpick,
    onclose,
  }: {
    at: { x: number; y: number };
    /** The timer that is set, if one is. */
    sleep: SleepTimer | null;
    /** What it is about to do, in words. */
    says: string | null;
    /** There is a track whose end it can wait for. */
    canWaitForTrack: boolean;
    /** So many minutes, or the end of the track; neither: off. */
    onpick: (minutes: number | null, endOfTrack?: boolean) => void;
    onclose: () => void;
  } = $props();
</script>

<PopMenu {at} above label={t("sleep.title")} {onclose}>
  <div class="head">
    <strong>{t("sleep.title")}</strong>
    <span class="says">{says ?? t("sleep.helpComputer")}</span>
  </div>
  <div class="times" role="group" aria-label={t("sleep.title")}>
    {#each SLEEP_MINUTES as n (n)}
      <button role="menuitem" onclick={() => onpick(n)}>{t("sleep.minutes", { n })}</button>
    {/each}
  </div>
  <button role="menuitem" class:set={sleep?.ends === null} disabled={!canWaitForTrack} onclick={() => onpick(null, true)}>{t("sleep.track")}</button>
  {#if sleep}<button role="menuitem" onclick={() => onpick(null)}>{t("sleep.off")}</button>{/if}
</PopMenu>

<style>
  .head {
    display: flex;
    flex-direction: column;
    gap: 2px;
    padding: 6px 10px 10px;
    margin-bottom: 6px;
    border-bottom: 1px solid var(--slate-600);
  }
  .says {
    color: var(--mist);
    font-size: var(--t-xs);
    /* (the seconds don't shake the line) */
    font-variant-numeric: tabular-nums;
  }
  .times {
    display: grid;
    grid-template-columns: repeat(4, auto);
    gap: 4px;
    margin-bottom: 4px;
  }
  .times > button {
    justify-content: center;
    white-space: nowrap;
    border: 1px solid var(--slate-600);
  }
  .set {
    font-weight: 600;
  }
</style>
