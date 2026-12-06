<script lang="ts">
  // Which playlist a track goes into, opened by swiping its row to the left on a touch screen
  // (or a whole folder, from its menu). A playlist that holds the one track already says so and
  // takes it out instead: a track is in a playlist once.
  import { onMount } from "svelte";
  import { api, errorText, type PlaylistEntry, type PlaylistSummary } from "./api";
  import { t, tn } from "./i18n.svelte";
  import { sheet } from "./sheet";
  import SheetBar from "./SheetBar.svelte";

  let {
    entries,
    title,
    sub = null,
    onclose,
    ondone,
  }: {
    /** The tracks (each with its file path or stream id as `uri`): one, or a folder's. */
    entries: PlaylistEntry[];
    /** What is added, in the head: the track's title, or the folder's name. */
    title: string;
    /** Under it: the artist. */
    sub?: string | null;
    onclose: () => void;
    /** What was done, in words, for the page to show. */
    ondone: (said: string) => void;
  } = $props();

  let lists = $state<PlaylistSummary[] | null>(null);
  let having = $state<Set<string>>(new Set());
  let naming = $state(false);
  let name = $state("");
  let busy = $state(false);
  let failed = $state<string | null>(null);

  /** The one track's file or stream id, when one track is added (a playlist that has it already can take it out). */
  const single = $derived(entries.length === 1 ? (entries[0].uri ?? null) : null);

  onMount(async () => {
    try {
      const [all, with_] = await Promise.all([api.playlists(), single ? api.playlistsWith(single) : Promise.resolve([])]);
      // A smart playlist picks its own tracks.
      lists = all.filter((l) => !l.smart);
      having = new Set(with_);
      if (!lists.length) naming = true;
    } catch (e) {
      failed = errorText(e);
      lists = [];
    }
  });

  async function act(p: PlaylistSummary) {
    if (busy || !entries.some((e) => e.uri)) return;
    busy = true;
    try {
      if (single && having.has(p.id)) {
        await api.playlistRemoveUri(p.id, single);
        ondone(t("pl.removedFrom", { name: p.name }));
      } else {
        const s = await api.playlistAdd(p.id, entries);
        // Everything was there already (a folder added twice): nothing new went in.
        ondone(s.count === p.count ? t("pl.alreadyIn", { name: p.name }) : t("pl.added", { name: p.name }));
      }
      onclose();
    } catch (e) {
      failed = errorText(e);
    } finally {
      busy = false;
    }
  }

  async function create() {
    if (busy) return;
    busy = true;
    try {
      const s = await api.playlistCreate(name.trim() || t("pl.defaultName"), entries);
      ondone(t("pl.created", { name: s.name }));
      onclose();
    } catch (e) {
      failed = errorText(e);
    } finally {
      busy = false;
    }
  }
</script>

<div class="picker sheet" role="dialog" aria-modal="true" aria-labelledby="pp-title" tabindex="-1" use:sheet={onclose} onkeydown={(e) => e.key === "Escape" && onclose()}>
  <SheetBar title={t("pl.addDialog")} {onclose} />
  <h2 id="pp-title" class="desk-title">{t("pl.addDialog")}</h2>
  <p class="track"><span class="ttl">{title}</span>{#if sub}<span class="by">{sub}</span>{/if}</p>

  {#if naming}
    <form class="new-form" onsubmit={(e) => (e.preventDefault(), create())}>
      <!-- svelte-ignore a11y_autofocus -->
      <input bind:value={name} placeholder={t("pl.name")} aria-label={t("pl.newName")} autofocus enterkeyhint="done" />
      <button type="submit" class="primary" disabled={busy}>{t("pl.create")}</button>
    </form>
  {:else}
    <button class="row new" onclick={() => (naming = true)}>
      <span class="mark" aria-hidden="true"><svg width="16" height="16" viewBox="0 0 16 16"><path d="M8 2v12M2 8h12" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" /></svg></span>
      <span class="name">{t("pl.newEllipsis")}</span>
    </button>
  {/if}

  {#if lists?.length}
    <ul>
      {#each lists as p (p.id)}
        {@const here = !!single && having.has(p.id)}
        <li>
          <button class="row" class:here disabled={busy} onclick={() => act(p)} aria-label={here ? t("pl.removeFrom", { name: p.name }) : t("pl.addTo", { name: p.name })}>
            <span class="mark" aria-hidden="true">
              {#if here}<svg width="16" height="16" viewBox="0 0 16 16"><path d="M3 8.5l3.2 3.2L13 4.8" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" /></svg>{/if}
            </span>
            <span class="name">{p.name}<span class="count">{tn("lib.nTracks", p.count)}</span></span>
            <span class="verb">{here ? t("pl.removeShort") : t("pl.addShort")}</span>
          </button>
        </li>
      {/each}
    </ul>
  {/if}
  {#if failed}<p class="err" role="alert">{failed}</p>{/if}
</div>

<style>
  /* Bigger screens: a centred panel (the phone gets the full-screen sheet from sheet.css). */
  .picker {
    position: fixed;
    inset: 0;
    margin: auto;
    width: min(420px, calc(100vw - 32px));
    height: fit-content;
    max-height: min(560px, calc(100vh - 64px));
    overflow-y: auto;
    z-index: 100;
    padding: 18px;
    border-radius: var(--r-lg);
    background: var(--slate-700);
    border: 1px solid var(--slate-500);
    box-shadow: 0 24px 60px rgba(5, 12, 15, 0.6);
  }
  .desk-title {
    margin: 0 0 4px;
    font-family: var(--font-display);
    font-weight: 600;
    font-size: var(--t-lg);
  }
  .track {
    margin: 0 0 14px;
    display: flex;
    flex-direction: column;
    gap: 2px;
    min-width: 0;
  }
  .track .ttl,
  .track .by {
    overflow: hidden;
    text-overflow: ellipsis;
    white-space: nowrap;
  }
  .track .ttl {
    font-weight: 600;
    color: var(--porcelain);
  }
  .track .by {
    color: var(--mist);
    font-size: var(--t-sm);
  }
  ul {
    list-style: none;
    margin: 0;
    padding: 0;
  }
  .row {
    width: 100%;
    display: flex;
    align-items: center;
    gap: 12px;
    min-height: 56px;
    padding-inline: 4px;
    text-align: start;
    border-bottom: 1px solid rgba(43, 65, 76, 0.5);
  }
  .row:disabled {
    opacity: 0.6;
  }
  .mark {
    flex: none;
    width: 28px;
    height: 28px;
    display: grid;
    place-items: center;
    border-radius: 50%;
    border: 1px solid var(--slate-500);
    color: var(--mist);
  }
  /* a playlist that holds the track already: the circle filled, the word says what a tap does */
  .here .mark {
    background: var(--porcelain);
    border-color: var(--porcelain);
    color: var(--ink);
  }
  .new .mark {
    border-style: dashed;
    color: var(--porcelain);
  }
  .name {
    flex: 1;
    min-width: 0;
    display: flex;
    flex-direction: column;
    gap: 2px;
    font-weight: 500;
    color: var(--porcelain);
    overflow: hidden;
  }
  .new .name {
    font-weight: 600;
  }
  .count {
    font-size: var(--t-xs);
    font-weight: 400;
    color: var(--mist-dim);
  }
  .verb {
    flex: none;
    font-size: var(--t-sm);
    color: var(--mist);
  }
  .here .verb {
    color: var(--alarm);
  }
  .new-form {
    display: flex;
    gap: 10px;
    margin-bottom: 8px;
  }
  input {
    flex: 1;
    min-width: 0;
    padding: 10px 12px;
    border-radius: var(--r-md);
    border: 1px solid var(--slate-500);
    background: var(--slate-900);
    color: var(--porcelain);
    font: inherit;
    user-select: text;
    -webkit-user-select: text;
  }
  .primary {
    padding: 10px 16px;
    border-radius: var(--r-md);
    background: var(--porcelain);
    color: var(--ink);
    font-weight: 600;
  }
  .err {
    color: var(--alarm);
    font-size: var(--t-sm);
  }
  .row:focus-visible,
  .primary:focus-visible {
    outline: 2px solid var(--porcelain);
    outline-offset: -2px;
    border-radius: var(--r-md);
  }

  @media (max-width: 700px), (max-height: 500px) {
    .desk-title {
      display: none;
    }
  }
</style>
