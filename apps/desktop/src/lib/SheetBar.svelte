<script lang="ts">
  // The top of a header panel (Enhancers, output, remote, library folders) when it is a phone
  // sheet: the panel covers the button that opened it, so it names itself and closes here.
  // Bigger screens never show it: there the panel hangs under its button.
  import { t } from "./i18n.svelte";

  let { title, onclose }: { title: string; onclose: () => void } = $props();
</script>

<div class="sheet-bar">
  <h2>{title}</h2>
  <button class="close" onclick={onclose} aria-label={t("q.close")}>
    <svg width="14" height="14" viewBox="0 0 12 12" aria-hidden="true"><path d="M2 2l8 8M10 2l-8 8" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" /></svg>
  </button>
</div>

<style>
  .sheet-bar {
    display: none;
  }
  @media (max-width: 700px), (max-height: 500px) {
    .sheet-bar {
      position: sticky;
      /* Chromium sticks it inside the sheet's top padding, which left a strip where the page
         showed above it: stick at the sheet's very top edge instead */
      top: calc(-1 * var(--safe-top, env(safe-area-inset-top)) - 18px);
      /* above what scrolls under it: the glass look lifts segment buttons to z-index 1 over
         their sliding pill, and those come later in the page */
      z-index: 10;
      display: flex;
      align-items: center;
      justify-content: space-between;
      gap: 12px;
      min-height: 56px;
      /* up over the sheet's top padding (sheet.css: the safe area + 18px): when it sticks, it
         hides what scrolls under the status bar too */
      margin: calc(-1 * var(--safe-top, env(safe-area-inset-top)) - 18px) -18px 10px;
      padding: var(--safe-top, env(safe-area-inset-top)) 6px 0 18px;
      /* what scrolls under it goes under, not through */
      background: var(--sheet-bg);
      border-bottom: 1px solid var(--slate-600);
    }
    h2 {
      margin: 0;
      font-size: var(--t-lg, 1.15rem);
      font-weight: 600;
      color: var(--porcelain);
      overflow-wrap: anywhere;
    }
    .close {
      flex: none;
      display: grid;
      place-items: center;
      width: 44px;
      height: 44px;
      border-radius: 999px;
      color: var(--mist);
    }
    .close:active {
      background: var(--slate-600);
    }
  }
</style>
