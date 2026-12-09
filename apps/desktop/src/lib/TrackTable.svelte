<script lang="ts" module>
  export type SortKey = "number" | "title" | "artist" | "album" | "year" | "duration" | "format" | "dr" | "rating" | "fav";
</script>

<script lang="ts">
  import { untrack, type Snippet } from "svelte";
  import { clock, khz, resolution, type Dynamics, type LibTrack } from "./api";
  import { collator as makeCollator, t } from "./i18n.svelte";
  import { framed, onScrollOrResize, pitchOf, rowsInSight } from "./inSight";
  import Heart from "./Heart.svelte";
  import Stars from "./Stars.svelte";
  import { markable, marks, setFavorite, setRating } from "./marks.svelte";
  import { swipe, swipeBusy, type SwipeOptions, type SwipeSide } from "./swipe";
  import { seen } from "./seen";

  let {
    tracks,
    currentPath = null,
    columns = ["number", "title", "artist", "album", "year", "duration", "format"],
    sortable = true,
    sortKey = $bindable<SortKey>("artist"),
    sortAsc = $bindable(true),
    shown = $bindable<LibTrack[]>([]),
    onplay,
    actions,
    marker,
    dimmed,
    dynamics = {},
    swipeLeft,
    cover,
    coverSeen,
  }: {
    tracks: LibTrack[];
    currentPath?: string | null;
    columns?: SortKey[];
    sortable?: boolean;
    sortKey?: SortKey;
    sortAsc?: boolean;
    /** The tracks in the order the table shows them (for the caller to read). */
    shown?: LibTrack[];
    /** Play `list` starting at `index` (the list as currently shown). */
    onplay: (list: LibTrack[], index: number) => void;
    /** Buttons at the end of each row (index = position in `tracks` as given). */
    actions?: Snippet<[LibTrack, number]>;
    /** Something small after each title (the quality check's badge). */
    marker?: Snippet<[LibTrack]>;
    /** On a touch screen, what swiping a row to the left does (a playlist); swiping right is
     *  always the heart. Given, a phone shows no heart or row buttons: the swipes are them. */
    swipeLeft?: (t: LibTrack) => SwipeSide | null;
    /** Rows that can't be played (missing files): shown greyed, not playable. */
    dimmed?: (t: LibTrack) => boolean;
    /** What was measured of the tracks' dynamics, by path (for the "dr" column). */
    dynamics?: Record<string, Dynamics>;
    /** Given, each row starts with its album's small cover (its URL; null: none), which plays
     *  it as the number does, and whose head sorts by the number (the Tracks section, where
     *  rows of every album meet). */
    cover?: (t: LibTrack) => string | null;
    /** A row's cover came into sight (or near it): for covers fetched one by one (a network
     *  folder's), which `cover` gives once they have come. */
    coverSeen?: (t: LibTrack) => void;
  } = $props();

  const drOf = (t: LibTrack) => dynamics[t.path]?.dr ?? null;

  // The listener's marks close every list of files: the stars (when switched on in Settings)
  // and the heart, next to the row's own buttons. A list of streaming tracks has neither.
  let shownColumns = $derived<SortKey[]>(
    tracks.some((tr) => markable(tr.path)) ? [...columns, ...(marks.ratings ? (["rating", "fav"] as const) : (["fav"] as const))] : columns,
  );

  const collator = $derived(makeCollator());
  const artistOf = (t: LibTrack) => t.albumArtist ?? t.artist ?? "";
  /** Empty values (untagged files) sort last, whichever direction. */
  const filledFirst = (a: string, b: string) => Number(!a) - Number(!b);
  // Within an artist or album, keep album order (disc, track) as the tie-breaker.
  const albumOrder = (a: LibTrack, b: LibTrack) =>
    collator.compare(a.album ?? "", b.album ?? "") ||
    (a.discNumber ?? 1) - (b.discNumber ?? 1) ||
    (a.trackNumber ?? 999) - (b.trackNumber ?? 999) ||
    collator.compare(a.path, b.path);

  let sorted = $derived.by(() => {
    if (!sortable) return tracks;
    const dir = sortAsc ? 1 : -1;
    const by: Record<SortKey, (a: LibTrack, b: LibTrack) => number> = {
      number: (a, b) => (a.trackNumber ?? 999) - (b.trackNumber ?? 999),
      title: (a, b) => collator.compare(a.title, b.title),
      artist: (a, b) => collator.compare(artistOf(a), artistOf(b)) || collator.compare(a.year ?? "", b.year ?? ""),

      album: (a, b) => collator.compare(a.album ?? "", b.album ?? ""),
      year: (a, b) => collator.compare(a.year ?? "", b.year ?? ""),
      duration: (a, b) => a.duration - b.duration,
      format: (a, b) => (a.bits ?? 0) - (b.bits ?? 0) || a.sampleRate - b.sampleRate,
      dr: (a, b) => (drOf(a) ?? 0) - (drOf(b) ?? 0),
      rating: (a, b) => marks.rating(a.path) - marks.rating(b.path),
      // (Favourites together, in the order of the list they came from.)
      fav: () => 0,
    };
    const value: Partial<Record<SortKey, (t: LibTrack) => string>> = {
      artist: artistOf,
      album: (t) => t.album ?? "",
      year: (t) => t.year ?? "",
      // (Not measured yet: last, like an empty tag.)
      dr: (t) => (drOf(t) == null ? "" : "x"),
      // (No stars, no heart: after the ones that have them.)
      rating: (t) => (marks.rating(t.path) ? "x" : ""),
      fav: (t) => (marks.fav(t.path) ? "x" : ""),
    };
    const v = value[sortKey];
    return [...tracks].sort(
      (a, b) => (v ? filledFirst(v(a), v(b)) : 0) || dir * by[sortKey](a, b) || albumOrder(a, b),
    );
  });

  $effect(() => {
    shown = sorted;
  });

  // ---- a long list is drawn through a window (see inSight.ts) -----------------------------------
  // Only the rows in sight are drawn, with a few more on either side; two empty rows hold
  // the height of the rest, and the list scrolls as if it were all there. A short list (an
  // album) is drawn whole.
  const WINDOW_FROM = 200;
  /** Rows drawn beyond each edge of the screen, and the step the window moves by. */
  const MARGIN = 40;
  const STEP = 20;
  let rowsEl = $state<HTMLTableSectionElement>();
  let rowHeight = $state(33);
  let span = $state({ from: 0, to: 3 * MARGIN });
  let windowed = $derived(sorted.length > WINDOW_FROM);
  let from = $derived(windowed ? Math.max(0, Math.min(span.from, sorted.length - STEP)) : 0);
  let to = $derived(windowed ? Math.min(Math.max(span.to, from + STEP), sorted.length) : sorted.length);
  let drawn = $derived(windowed ? sorted.slice(from, to) : sorted);

  /** Move the window to the rows that are on screen now. */
  function place() {
    if (!rowsEl || !windowed) return;
    const now = rowsInSight(rowsEl.getBoundingClientRect().top, rowHeight, MARGIN, STEP);
    if (now.from !== span.from || now.to !== span.to) span = now;
  }
  const placeSoon = framed(place);

  $effect(() => {
    if (!windowed) return;
    const stop = onScrollOrResize(placeSoon);
    return () => {
      stop();
      placeSoon.cancel();
    };
  });

  // The list changed (sorted, filtered, searched) or was first drawn: look again where it stands.
  $effect(() => {
    void sorted;
    void rowHeight;
    if (windowed) placeSoon();
  });

  // A row's height as drawn (it differs between a desktop and a phone, and with the font).
  $effect(() => {
    if (!windowed || !rowsEl || !drawn.length) return;
    const h = pitchOf(rowsEl.querySelectorAll(":scope > tr:not(.rest)"));
    if (h > 0 && Math.abs(h - untrack(() => rowHeight)) > 0.01) rowHeight = h;
  });

  /** A touch screen has no double-click: one tap on a row plays it. */
  const touch = typeof window !== "undefined" && window.matchMedia("(hover: none)").matches;

  /** A row's swipes: right for the heart, left for what the caller gave. */
  function swipesOf(tr: LibTrack): SwipeOptions {
    if (!touch) return {};
    const on = marks.fav(tr.path);
    return {
      right: markable(tr.path) ? { label: t(on ? "swipe.unfav" : "swipe.fav"), icon: on ? "heart-off" : "heart", tone: "on", run: () => setFavorite(tr.path, !on) } : null,
      left: swipeLeft?.(tr) ?? null,
    };
  }

  /** The tap (or double-click) was on something of the row's own to press or type in: a
   *  button, a field, the "Add to playlist" panel that opens inside the row. It is that thing's,
   *  not a "play this row" (on a phone, adding the playing track to a new playlist started it
   *  over: the panel's buttons reached the row). */
  function inControl(e: Event): boolean {
    const el = e.target instanceof Element ? e.target : null;
    return !!el?.closest("button, a, input, select, textarea, label, [role=dialog], [role=menu], [role=slider]");
  }

  function sortBy(k: SortKey) {
    if (!sortable) return;
    if (sortKey === k) sortAsc = !sortAsc;
    else {
      sortKey = k;
      // Numbers start from the top: longest, best, most stars.
      sortAsc = !["duration", "format", "rating"].includes(k);
    }
  }
</script>

{#snippet coverArt(src: string | null)}
  <!-- a note under the picture: a track without artwork, or one whose artwork fails, shows it -->
  <svg class="note" width="14" height="14" viewBox="0 0 16 16" aria-hidden="true"><path d="M6 12.5V3.2l7-1.4v8.7" fill="none" stroke="currentColor" stroke-width="1.4" stroke-linejoin="round" /><circle cx="4.2" cy="12.5" r="1.9" fill="currentColor" /><circle cx="11.2" cy="10.6" r="1.9" fill="currentColor" /></svg>
  {#if src}<img {src} alt="" loading="lazy" decoding="async" onerror={(e) => ((e.currentTarget as HTMLImageElement).hidden = true)} />{/if}
{/snippet}

<table class="tracks" class:swipes={touch && !!swipeLeft} aria-rowcount={windowed ? sorted.length + 1 : undefined}>
  <thead>
    <tr>
      {#if cover}
        <!-- the cover stands where the number was: its head still sorts by the number -->
        <th class="cover" aria-sort={sortable && sortKey === "number" ? (sortAsc ? "ascending" : "descending") : undefined}>
          {#if sortable}
            <button onclick={() => sortBy("number")}>
              {t("col.number")}{#if sortKey === "number"}<span class="arrow" aria-hidden="true">{sortAsc ? "▲" : "▼"}</span>{/if}
            </button>
          {:else}
            <span class="th"></span>
          {/if}
        </th>
      {/if}
      {#each shownColumns as c (c)}
        <th class={c} title={c === "dr" ? t("dyn.help") : undefined} aria-label={c === "fav" ? t("col.fav") : undefined} aria-sort={sortable && sortKey === c ? (sortAsc ? "ascending" : "descending") : undefined}>
          {#if c === "fav"}
            <!-- the heart stands for its name; sorted by it, the favourites come first. A list
                 that can't be sorted has no heart up here: it would look like a button that
                 does nothing (the rows' own hearts say what the column is). -->
            {#if sortable}
              <button onclick={() => ((sortKey = c), (sortAsc = true))} aria-label={t("col.fav")} title={t("col.fav")}><Heart size={13} on={sortKey === c} /></button>
            {:else}
              <span class="th"></span>
            {/if}
          {:else if sortable}
            <button onclick={() => sortBy(c)}>
              {t(`col.${c}`)}{#if sortKey === c}<span class="arrow" aria-hidden="true">{sortAsc ? "▲" : "▼"}</span>{/if}
            </button>
          {:else}
            <span class="th">{t(`col.${c}`)}</span>
          {/if}
        </th>
      {/each}
      {#if actions}<th class="actions"><span class="th"></span></th>{/if}
    </tr>
  </thead>
  <tbody bind:this={rowsEl}>
    {#if from > 0}<tr class="rest" aria-hidden="true" style:height="{from * rowHeight}px"><td></td></tr>{/if}
    {#each drawn as tr, k (tr.path + (from + k))}
      {@const i = from + k}
      {@const off = dimmed?.(tr) ?? false}
      <tr use:swipe={swipesOf(tr)} class:current={tr.path === currentPath} class:off aria-rowindex={windowed ? i + 2 : undefined} ondblclick={(e) => !off && !inControl(e) && onplay(sorted, i)} onclick={(e) => touch && !off && !inControl(e) && !swipeBusy(e.currentTarget) && onplay(sorted, i)}>
        {#if cover}
          {@const src = cover(tr)}
          <td class="cover" use:seen={coverSeen && (() => coverSeen(tr))}>
            {#if tr.path === currentPath}
              <!-- the playing track: its cover darkened under a ring in the signal's colour -->
              <span class="row-cover now">
                {@render coverArt(src)}
                <span class="veil"><svg width="12" height="12" viewBox="0 0 10 10" aria-label={t("common.playing")}><path d="M2 1v8l7-4z" fill="currentColor" /></svg></span>
              </span>
            {:else}
              <button class="row-cover" disabled={off} onclick={(e) => { e.stopPropagation(); onplay(sorted, i); }} aria-label={t("track.play", { title: tr.title })}>
                {@render coverArt(src)}
                <span class="veil p"><svg width="12" height="12" viewBox="0 0 10 10" aria-hidden="true"><path d="M2 1v8l7-4z" fill="currentColor" /></svg></span>
              </button>
            {/if}
          </td>
        {/if}
        {#each shownColumns as c (c)}
          <td class={c}>
            {#if c === "number"}
              {#if tr.path === currentPath}
                <svg width="10" height="10" viewBox="0 0 10 10" aria-label={t("common.playing")}><path d="M2 1v8l7-4z" fill="currentColor" /></svg>
              {:else}
                <button class="play-row" disabled={off} onclick={(e) => { e.stopPropagation(); onplay(sorted, i); }} aria-label={t("track.play", { title: tr.title })}>
                  <span class="n num">{tr.trackNumber ?? "–"}</span>
                  <svg class="p" width="10" height="10" viewBox="0 0 10 10" aria-hidden="true"><path d="M2 1v8l7-4z" fill="currentColor" /></svg>
                </button>
              {/if}
            {:else if c === "title"}
              {#if marker}
                <span class="title-cell"><span class="title-text">{tr.title}</span>{@render marker(tr)}</span>
              {:else}
                {tr.title}
              {/if}
            {:else if c === "artist"}
              {tr.artist ?? "—"}
            {:else if c === "album"}
              {tr.album ?? "—"}
            {:else if c === "year"}
              <span class="num">{tr.year ?? ""}</span>
            {:else if c === "duration"}
              <span class="num">{clock(tr.duration)}</span>
            {:else if c === "dr"}
              {@const dr = drOf(tr)}
              <span class="num" class:none={dr == null}>{dr == null ? "–" : Math.round(dr)}</span>
            {:else if c === "fav"}
              {#if markable(tr.path)}
                {@const on = marks.fav(tr.path)}
                <button
                  class="heart"
                  class:on
                  aria-pressed={on}
                  aria-label={t(on ? "fav.removeNamed" : "fav.addNamed", { title: tr.title })}
                  title={t(on ? "fav.remove" : "fav.add")}
                  onclick={(e) => (e.stopPropagation(), setFavorite(tr.path, !on))}
                  ondblclick={(e) => e.stopPropagation()}
                >
                  <Heart {on} size={15} beats />
                </button>
              {/if}
            {:else if c === "rating"}
              {#if markable(tr.path)}
                <Stars value={marks.rating(tr.path)} label={t("rate.of", { title: tr.title })} onchange={(n) => setRating(tr.path, n)} />
              {/if}
            {:else if c === "format"}
              <span class="fmt" class:hi={tr.hiRes} class:lossy={!tr.lossless}>
                {tr.format}{tr.lossless && tr.sampleRate ? (tr.bits ? ` ${resolution(tr.bits, tr.sampleRate)}` : ` ${khz(tr.sampleRate)} ${t("unit.khz")}`) : ""}
              </span>
            {/if}
          </td>
        {/each}
        {#if actions}<td class="actions">{@render actions(tr, sortable ? tracks.indexOf(tr) : i)}</td>{/if}
      </tr>
    {/each}
    {#if to < sorted.length}<tr class="rest" aria-hidden="true" style:height="{(sorted.length - to) * rowHeight}px"><td></td></tr>{/if}
  </tbody>
</table>

<style>
  .tracks {
    width: 100%;
    border-collapse: collapse;
    font-size: var(--t-sm);
    table-layout: fixed;
  }
  th {
    position: sticky;
    top: 0;
    z-index: 1;
    background: var(--slate-800);
    text-align: start;
    font-weight: 500;
    color: var(--mist);
    padding: 0;
    border-bottom: 1px solid var(--slate-600);
  }
  th button,
  .th {
    display: block;
    width: 100%;
    text-align: inherit;
    padding: 8px 10px;
    color: inherit;
  }
  th button:hover {
    color: var(--porcelain);
  }
  th[aria-sort] {
    color: var(--porcelain);
  }
  .arrow {
    font-size: 8px;
    margin-inline-start: 5px;
    vertical-align: 1px;
  }
  td {
    padding: 7px 10px;
    white-space: nowrap;
    overflow: hidden;
    text-overflow: ellipsis;
    border-bottom: 1px solid rgba(43, 65, 76, 0.5);
  }
  /* the rows of a long list that aren't drawn: an empty row as tall as all of them */
  tr.rest td {
    padding: 0;
    border: 0;
  }
  /* hover only where there is a pointer: on a touch screen it sticks after a tap */
  @media (hover: hover) {
    tbody tr:hover {
      background: var(--slate-700);
    }
    tr:hover .play-row .n {
      opacity: 0;
    }
    tr:hover .play-row .p,
    tr:hover .row-cover .veil.p {
      opacity: 1;
    }
  }
  tr.current td {
    color: var(--live);
  }
  tr.off td {
    color: var(--mist-dim);
  }
  .actions {
    width: 76px;
    text-align: right;
    overflow: visible;
  }
  .number {
    width: 44px;
    text-align: end;
  }
  /* the album's cover at the start of a row (the Tracks section) */
  .cover {
    width: 48px;
  }
  td.cover {
    padding-block: 4px;
    overflow: visible;
  }
  .row-cover {
    position: relative;
    display: grid;
    place-items: center;
    width: 28px;
    height: 28px;
    border-radius: var(--r-sm);
    overflow: hidden;
    background: var(--slate-700);
    color: var(--mist-dim);
  }
  .row-cover > :global(*) {
    grid-area: 1 / 1;
  }
  .row-cover img {
    width: 100%;
    height: 100%;
    object-fit: cover;
  }
  .veil {
    display: grid;
    place-items: center;
    width: 100%;
    height: 100%;
    background: rgba(18, 29, 35, 0.55);
    color: var(--porcelain);
  }
  .veil.p {
    opacity: 0;
  }
  .row-cover.now .veil {
    color: var(--live);
    border-radius: inherit;
    box-shadow: inset 0 0 0 1.5px var(--live);
  }
  .row-cover:focus-visible .veil.p {
    opacity: 1;
  }
  th.number button,
  th.number .th {
    text-align: end;
  }
  .year {
    width: 60px;
  }
  .duration {
    width: 64px;
    text-align: end;
  }
  th.duration button,
  th.duration .th {
    text-align: end;
  }
  .format {
    width: 120px;
  }
  .dr {
    width: 52px;
    text-align: end;
  }
  th.dr button,
  th.dr .th {
    text-align: end;
  }
  td.dr {
    color: var(--mist);
  }
  .none {
    color: var(--mist-dim);
  }
  /* --- the listener's marks: stars, then the heart, beside the row's own buttons --- */
  .rating {
    width: 106px;
  }
  td.rating {
    padding-block: 0;
  }
  .fav {
    width: 34px;
    text-align: center;
  }
  th.fav button,
  th.fav .th {
    display: grid;
    place-items: center;
    padding-inline: 0;
    /* as tall as the headers made of words */
    min-height: 37px;
  }
  td.fav {
    padding: 0;
    overflow: visible;
  }
  .heart {
    display: grid;
    place-items: center;
    width: 34px;
    height: 32px;
    /* not a favourite: the outline is there, faint — a button nobody sees isn't pressed */
    color: var(--slate-500);
  }
  .heart.on {
    color: var(--porcelain);
  }
  .heart:focus-visible {
    color: var(--mist);
    outline: 2px solid var(--porcelain);
    outline-offset: -4px;
    border-radius: var(--r-md);
  }
  .heart.on:focus-visible {
    color: var(--porcelain);
  }
  @media (hover: hover) {
    tr:hover .heart:not(.on) {
      color: var(--mist);
    }
    tr:hover .heart:not(.on):hover {
      color: var(--porcelain);
    }
    /* the stars nobody gave show with the row, like the heart's outline */
    tbody tr:not(:hover) td.rating :global(.stars:not(.rated):not(:focus-within)) {
      visibility: hidden;
    }
  }
  /* the playing row is in the signal's colour; its marks stay the listener's own */
  tr.current td .heart.on {
    color: var(--porcelain);
  }
  td.title {
    font-weight: 500;
  }
  .title-cell {
    display: flex;
    align-items: center;
    gap: 8px;
    min-width: 0;
  }
  .title-text {
    min-width: 0;
    overflow: hidden;
    text-overflow: ellipsis;
  }
  td.artist,
  td.album,
  td.year {
    color: var(--mist);
  }
  .play-row {
    display: inline-grid;
    place-items: center end;
    width: 100%;
  }
  .play-row > * {
    grid-area: 1 / 1;
  }
  .play-row .p {
    opacity: 0;
    color: var(--porcelain);
  }
  .n {
    color: var(--mist-dim);
  }
  .play-row:focus-visible .p {
    opacity: 1;
  }
  .fmt {
    color: var(--mist);
  }
  .fmt.hi {
    color: var(--porcelain);
  }
  .fmt.lossy {
    color: var(--mist-dim);
  }

  /* phone: number, title, length — the rest is on the album page */
  @media (max-width: 700px), (max-height: 500px) {
    .artist,
    .album,
    .year,
    .dr,
    .rating,
    .format {
      display: none;
    }
    td {
      padding-block: 11px;
      padding-inline: 6px;
    }
    td.fav {
      padding-block: 0;
    }
    .heart {
      height: 42px;
    }
    /* the title gets the width: the number, time and buttons only what they need (on a phone
       the title kept about 100px and most names ended in "…") */
    th button,
    .th {
      padding-inline: 6px;
    }
    .number {
      width: 30px;
    }
    .cover {
      width: 52px;
    }
    td.cover {
      padding-block: 2px;
    }
    .swipes td.cover {
      padding-block: 11px;
    }
    .row-cover {
      width: 42px;
      height: 42px;
      border-radius: var(--r-md);
    }
    /* as tall as a playlist's rows (64px; it was 42): a row a finger can take hold of to swipe */
    .swipes td {
      padding-block: 22px;
    }
    /* swiped instead: right for the heart, left for a playlist */
    .swipes .fav,
    .swipes .rating,
    .swipes .actions {
      display: none;
    }
    .duration {
      width: 48px;
    }
    .actions {
      width: 40px;
    }
  }
</style>
