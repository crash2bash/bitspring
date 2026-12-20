<script lang="ts">
  // The library's Folders section: where it is (Up and the path, each folder of it a step back),
  // "Play all" and "Shuffle" for everything below, then the folders (a click opens one, a
  // right-click — a long press on a touch screen — or the "…" button offers its actions) and the
  // files right in it (playing one plays this folder's files from it). A search looks through
  // everything below the open folder. (The Android app's FoldersPage.kt.)
  import { tick, untrack } from "svelte";
  import { framed, onScrollOrResize, pitchOf, rowsInSight } from "./inSight";
  import { coverUrl, entryFromTrack, errorText, isAndroid, longDuration, resolution, type Album, type LibTrack } from "./api";
  import { collator as makeCollator, list, t, tn } from "./i18n.svelte";
  import { folderLabel } from "./folderPlace";
  import type { FolderNode, FolderTree } from "./folderTree";
  import { sortFolderTracks, type FolderSort } from "./folderSort";
  import type { PlayedFrom } from "./playedFrom";
  import TrackTable from "./TrackTable.svelte";
  import AddToPlaylist from "./AddToPlaylist.svelte";
  import PopMenu from "./PopMenu.svelte";
  import { hold } from "./hold";
  import { pickPlaylist, playlistSwipe } from "./picker.svelte";

  let {
    tree,
    node,
    found,
    query,
    currentPath = null,
    playing = false,
    albums,
    nothing,
    sort = "name",
    cover,
    onopen,
    onplay,
    onshuffle,
    onenqueue,
    onalbum,
    onskip,
  }: {
    tree: FolderTree;
    /** The open folder; null: the list of library folders (there are several). */
    node: FolderNode | null;
    /** A search's finds in the open folder and below (null: no search). */
    found: { folders: FolderNode[]; tracks: LibTrack[] } | null;
    /** The search, lower case ("" for none). */
    query: string;
    currentPath?: string | null;
    /** The current track plays (not paused): its folders say "playing", else "paused". */
    playing?: boolean;
    /** The library's albums: a folder of one album offers its page. */
    albums: Album[];
    /** What an empty list says. */
    nothing: string;
    /** The order of a folder's own tracks, in the list and in what Play and the menu take. */
    sort?: FolderSort;
    /** A track row's album cover (its URL; null: none), in the number's place. */
    cover?: (t: LibTrack) => string | null;
    /** Go to the folder at this path (null: where the section starts). */
    onopen: (path: string | null) => void;
    /** `playOn`: at the last of these the next folder follows (not a search's finds). */
    onplay: (paths: string[], start: number, from: PlayedFrom, playOn: boolean) => void;
    onshuffle: (paths: string[], from: PlayedFrom) => void;
    onenqueue: (paths: string[]) => void;
    onalbum: (a: Album) => void;
    /** "Don't show this folder": the scan leaves it out from now on. */
    onskip: (path: string) => Promise<void>;
  } = $props();

  const fromFolder = (path: string): PlayedFrom => ({ kind: "folder", value: path });

  const collator = $derived(makeCollator());
  /** A folder's own tracks (or a search's finds) in the order chosen on the toolbar. */
  const inOrder = (tracks: LibTrack[]) => sortFolderTracks(tracks, sort, collator.compare);
  /** Everything here and below as Play plays it: the folders as shown, each one's tracks in
   *  the order chosen. */
  const allOf = (f: FolderNode) => f.allTracks(inOrder);

  let folders = $derived(found ? found.folders : (node?.folders ?? tree.roots));
  let tracks = $derived(inOrder(found ? found.tracks : (node?.tracks ?? [])));
  /** The folders the playing track is in, by the tree (not by path: a library folder inside
   *  another has its own tracks). */
  let playingChain = $derived(new Set(currentPath ? (tree.folderOf(currentPath)?.chain() ?? []) : []));

  // ---- a long list of folders is drawn through a window (see inSight.ts) -------------------------
  // A flat library (a folder per album, thousands of them) or a search that finds thousands:
  // only the rows in sight are drawn, with a few more on either side; two empty rows hold the
  // height of the rest. A short list is drawn whole.
  const WINDOW_FROM = 150;
  /** Rows drawn beyond each edge of the screen, and the step the window moves by. */
  const MARGIN = 30;
  const STEP = 15;
  let listEl = $state<HTMLUListElement>();
  let rowHeight = $state(53);
  let span = $state({ from: 0, to: 3 * MARGIN });
  let windowed = $derived(folders.length > WINDOW_FROM);
  let from = $derived(windowed ? Math.max(0, Math.min(span.from, folders.length - STEP)) : 0);
  let to = $derived(windowed ? Math.min(Math.max(span.to, from + STEP), folders.length) : folders.length);
  let drawn = $derived(windowed ? folders.slice(from, to) : folders);

  /** Move the window to the rows that are on screen now. */
  function place() {
    if (!listEl || !windowed) return;
    const now = rowsInSight(listEl.getBoundingClientRect().top, rowHeight, MARGIN, STEP);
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
  // Another folder, a search, a filter: look again where the list stands.
  $effect(() => {
    void folders;
    void rowHeight;
    if (windowed) placeSoon();
  });
  // A row's height as drawn (a desktop's and a phone's differ).
  $effect(() => {
    if (!windowed || !listEl || !drawn.length) return;
    const h = pitchOf(listEl.querySelectorAll(":scope > li:not(.rest)"));
    if (h > 0 && Math.abs(h - untrack(() => rowHeight)) > 0.01) rowHeight = h;
  });

  /** "3 folders, 72 tracks", or for a folder of files "12 tracks, 24/96" ("MP3" when lossy). */
  function facts(f: FolderNode): string {
    if (f.folders.length) return list([tn("lib.nFolders", f.folders.length), tn("lib.nTracks", f.trackCount)]);
    return list([tn("lib.nTracks", f.trackCount), f.maxBits != null ? resolution(f.maxBits, f.maxRate) : f.format]);
  }

  // ---- the path: the open folder in sight, a deep path running off the start edge ----------------
  let crumbs = $state<HTMLElement>();
  $effect(() => {
    void node;
    const el = crumbs;
    if (!el) return;
    tick().then(() => {
      const rtl = getComputedStyle(el).direction === "rtl";
      el.scrollLeft = rtl ? -el.scrollWidth : el.scrollWidth;
    });
  });

  // ---- a folder's actions -----------------------------------------------------------------------
  let menu = $state<{ f: FolderNode; at: { x: number; y: number } } | null>(null);
  /** "Don't show this folder" waits for a yes. */
  let asking = $state(false);
  let skipError = $state<string | null>(null);

  function openMenu(f: FolderNode, x: number, y: number) {
    menu = { f, at: { x, y } };
    asking = false;
    skipError = null;
  }
  function fromButton(f: FolderNode, e: MouseEvent) {
    e.stopPropagation();
    const r = (e.currentTarget as HTMLElement).getBoundingClientRect();
    openMenu(f, r.left, r.bottom + 4);
  }
  const closeMenu = () => (menu = null);
  /** A menu item: the menu goes, then `run` does its work on the folder it was opened for. */
  function act(run: (f: FolderNode) => void) {
    const f = menu?.f;
    menu = null;
    if (f) run(f);
  }
  let menuAlbum = $derived(menu?.f.albumId ? (albums.find((a) => a.id === menu!.f.albumId) ?? null) : null);

  async function skip(f: FolderNode) {
    try {
      await onskip(f.path);
      menu = null;
    } catch (e) {
      skipError = errorText(e);
    }
  }
</script>

{#snippet thumb(f: FolderNode)}
  <!-- a folder of files shows its album's cover; a folder of folders (or one without a cover)
       the folder sign, which also stays under a cover that fails to load -->
  <span class="thumb" aria-hidden="true">
    <svg class="sign" width="20" height="20" viewBox="0 0 20 20"><path d="M2.5 5.2c0-.8.6-1.4 1.4-1.4h3.9l1.7 1.9h6.6c.8 0 1.4.6 1.4 1.4v7.7c0 .8-.6 1.4-1.4 1.4H3.9c-.8 0-1.4-.6-1.4-1.4z" fill="currentColor" /></svg>
    {#if f.tracks.length && f.coverAlbum}
      <img src={coverUrl(f.coverAlbum, true)} alt="" loading="lazy" decoding="async" onerror={(e) => ((e.currentTarget as HTMLImageElement).hidden = true)} />
    {/if}
  </span>
{/snippet}

<div class="folders">
  {#if node}
    <nav class="path" aria-label={t("lib.folders")}>
      {#if node !== tree.start}
        <button class="up" onclick={() => onopen(tree.up(node)?.path ?? null)} aria-label={t("lib.up")} title={`${t("lib.up")} (⌫)`}>
          <svg width="8" height="12" viewBox="0 0 8 12" aria-hidden="true"><path d="M7 1L2 6l5 5" fill="none" stroke="currentColor" stroke-width="1.6" /></svg>
        </button>
      {/if}
      <ol class="crumbs" bind:this={crumbs}>
        {#each node.chain() as f, i (f.path)}
          {@const name = isAndroid && f.parent === null ? folderLabel(f.path) : f.name}
          <!-- (a phone's library folder says which storage it is on: "Internal storage / Music") -->
          <li>
            {#if i > 0}<svg class="sep" width="7" height="10" viewBox="0 0 7 10" aria-hidden="true"><path d="M1.5 1l4 4-4 4" fill="none" stroke="currentColor" stroke-width="1.4" /></svg>{/if}
            {#if f === node}
              <span class="here" aria-current="location" title={f.path}>{name}</span>
            {:else}
              <button onclick={() => onopen(f.path)} title={f.path}>{name}</button>
            {/if}
          </li>
        {/each}
      </ol>
    </nav>
    {#if !query}
      <div class="head">
        <button class="primary" onclick={() => onplay(allOf(node).map((x) => x.path), 0, fromFolder(node.path), true)}>{t("lib.playAll")}</button>
        <button class="ghost" onclick={() => onshuffle(allOf(node).map((x) => x.path), fromFolder(node.path))}>{t("common.shuffle")}</button>
        <p class="facts">{list([tn("lib.nTracks", node.trackCount), longDuration(node.duration)])}</p>
        <!-- the open folder's own actions (with one library folder, the top one is never a row) -->
        <button class="more" onclick={(e) => fromButton(node, e)} aria-label={t("lib.folderActions")} title={t("lib.folderActions")} aria-haspopup="menu">
          <svg width="16" height="16" viewBox="0 0 16 16" aria-hidden="true"><circle cx="3" cy="8" r="1.5" fill="currentColor" /><circle cx="8" cy="8" r="1.5" fill="currentColor" /><circle cx="13" cy="8" r="1.5" fill="currentColor" /></svg>
        </button>
      </div>
    {/if}
  {/if}

  {#if !folders.length && !tracks.length}
    <p class="none">{nothing}</p>
  {/if}

  {#if folders.length}
    <ul class="list" aria-label={t("lib.folders")} bind:this={listEl}>
      {#if from > 0}<li class="rest" aria-hidden="true" style:height="{from * rowHeight}px"></li>{/if}
      {#each drawn as f, k (f.path)}
        {@const here = playingChain.has(f)}
        <li class:current={here && playing} aria-setsize={windowed ? folders.length : undefined} aria-posinset={windowed ? from + k + 1 : undefined}>
          <button class="open" onclick={() => onopen(f.path)} use:hold={(x, y) => openMenu(f, x, y)} aria-label={t("lib.openFolder", { name: f.name })} title={f.path}>
            {@render thumb(f)}
            <span class="words">
              <!-- the top list names each library folder in full -->
              <span class="name">{f.parent === null && node === null ? folderLabel(f.path) : f.name}</span>
              <span class="facts-line">
                {#if here && playing}
                  <svg class="live" width="9" height="9" viewBox="0 0 10 10" aria-label={t("common.playing")}><path d="M2 1v8l7-4z" fill="currentColor" /></svg>
                {:else if here}
                  <!-- the current track waits, paused or stopped -->
                  <svg class="paused" width="9" height="9" viewBox="0 0 10 10" aria-label={t("common.paused")}><rect x="1.5" y="1" width="2.5" height="8" rx="0.5" fill="currentColor" /><rect x="6" y="1" width="2.5" height="8" rx="0.5" fill="currentColor" /></svg>
                {/if}
                {#if f.cue}<span class="cue">CUE</span>{/if}
                <span class="fx">{facts(f)}</span>
              </span>
            </span>
          </button>
          <button class="more" onclick={(e) => fromButton(f, e)} aria-label={t("lib.folderActions")} title={t("lib.folderActions")} aria-haspopup="menu">
            <svg width="16" height="16" viewBox="0 0 16 16" aria-hidden="true"><circle cx="3" cy="8" r="1.5" fill="currentColor" /><circle cx="8" cy="8" r="1.5" fill="currentColor" /><circle cx="13" cy="8" r="1.5" fill="currentColor" /></svg>
          </button>
        </li>
      {/each}
      {#if to < folders.length}<li class="rest" aria-hidden="true" style:height="{(folders.length - to) * rowHeight}px"></li>{/if}
    </ul>
  {/if}

  {#if tracks.length}
    <TrackTable
      {tracks}
      {currentPath}
      sortable={false}
      columns={[...(cover ? [] : (["number"] as const)), ...(query ? (["title", "artist", "album", "duration", "format"] as const) : (["title", "duration", "format"] as const))]}
      {cover}
      onplay={(shown, i) => onplay(shown.map((x) => x.path), i, fromFolder((node ?? tree.folderOf(shown[i].path))?.path ?? ""), !query)}
      swipeLeft={(tr) => playlistSwipe(() => entryFromTrack(tr))}
    >
      {#snippet marker(tr: LibTrack)}
        <!-- found by a search: the folder it is in -->
        {#if query}{@const f = tree.folderOf(tr.path)}{#if f}<span class="in-folder" title={f.path}>{f.name}</span>{/if}{/if}
      {/snippet}
      {#snippet actions(tr)}<AddToPlaylist compact entries={() => [entryFromTrack(tr)]} />{/snippet}
    </TrackTable>
  {/if}
</div>

{#if menu}
  {@const f = menu.f}
  <PopMenu at={menu.at} label={t("lib.folderActions")} onclose={closeMenu}>
    <div class="menu-head">
      {@render thumb(f)}
      <span class="words">
        <span class="name">{f.name}</span>
        <span class="fx">{list([facts(f), longDuration(f.duration)])}</span>
      </span>
    </div>
    <button role="menuitem" onclick={() => act((g) => onplay(allOf(g).map((x) => x.path), 0, fromFolder(g.path), true))}>{t("common.play")}</button>
    <button role="menuitem" onclick={() => act((g) => onshuffle(allOf(g).map((x) => x.path), fromFolder(g.path)))}>{t("common.shuffle")}</button>
    <button role="menuitem" onclick={() => act((g) => onenqueue(allOf(g).map((x) => x.path)))}>{t("lib.enqueue")}</button>
    <button role="menuitem" onclick={() => act((g) => pickPlaylist(allOf(g).map(entryFromTrack), g.name))}>{t("pl.add")}</button>
    {#if menuAlbum}
      <button role="menuitem" onclick={() => {
        const a = menuAlbum;
        closeMenu();
        if (a) onalbum(a);
      }}>{t("lib.openAlbum")}</button>
    {/if}
    <!-- not for a library folder itself: those are removed in the library folders panel -->
    {#if f.parent !== null}
      {#if asking}
        <div class="ask">
          <p>{t("lib.hideFolderAsk", { name: f.name })}</p>
          <span class="answer">
            <button class="quiet-link" onclick={() => skip(f)}>{t("lib.skip")}</button>
            <button class="quiet-link" onclick={() => (asking = false)}>{t("pl.cancel")}</button>
          </span>
          {#if skipError}<p class="err" role="alert">{skipError}</p>{/if}
        </div>
      {:else}
        <button role="menuitem" class="warn" onclick={() => (asking = true)}>{t("lib.hideFolder")}</button>
      {/if}
    {/if}
  </PopMenu>
{/if}

<style>
  .folders {
    padding: 16px 24px 32px;
  }
  /* ---- where it is: Up, then the path ---- */
  .path {
    display: flex;
    align-items: center;
    gap: 6px;
    min-height: 36px;
    margin-bottom: 10px;
  }
  .up {
    flex: none;
    display: grid;
    place-items: center;
    width: 32px;
    height: 32px;
    border-radius: 50%;
    color: var(--mist);
  }
  .up:hover {
    color: var(--porcelain);
    background: var(--slate-700);
  }
  :global([dir="rtl"]) .up svg,
  :global([dir="rtl"]) .sep {
    transform: scaleX(-1);
  }
  .crumbs {
    flex: 1;
    min-width: 0;
    display: flex;
    align-items: center;
    list-style: none;
    margin: 0;
    padding: 0;
    overflow-x: auto;
    scrollbar-width: none;
    white-space: nowrap;
    font-size: var(--t-sm);
  }
  .crumbs li {
    display: flex;
    align-items: center;
    flex: none;
  }
  .sep {
    margin-inline: 4px;
    color: var(--mist-dim);
  }
  .crumbs button {
    padding: 6px 4px;
    border-radius: var(--r-md);
    color: var(--mist);
  }
  .crumbs button:hover {
    color: var(--porcelain);
    text-decoration: underline;
    text-underline-offset: 3px;
  }
  .here {
    padding: 6px 4px;
    font-weight: 600;
    color: var(--porcelain);
  }
  /* ---- Play all, Shuffle, how much, the folder's own menu ---- */
  .head {
    display: flex;
    flex-wrap: wrap;
    align-items: center;
    gap: 12px;
    margin-bottom: 18px;
  }
  .facts {
    flex: 1;
    min-width: 0;
    margin: 0;
    color: var(--mist);
    font-size: var(--t-sm);
    overflow: hidden;
    text-overflow: ellipsis;
    white-space: nowrap;
  }
  .primary {
    padding: 8px 16px;
    border-radius: var(--r-md);
    background: var(--porcelain);
    color: var(--ink);
    font-weight: 600;
  }
  .primary:hover {
    filter: brightness(1.08);
  }
  .ghost {
    padding: 8px 16px;
    border-radius: var(--r-md);
    border: 1px solid var(--slate-500);
    font-weight: 600;
  }
  .ghost:hover {
    border-color: var(--mist);
  }
  .more {
    flex: none;
    display: grid;
    place-items: center;
    width: 32px;
    height: 32px;
    border-radius: 50%;
    color: var(--mist);
  }
  .more:hover {
    color: var(--porcelain);
    background: var(--slate-600);
  }
  /* ---- the folders: rows like the track list's ---- */
  .list {
    list-style: none;
    margin: 0 0 18px;
    padding: 0;
  }
  .list li {
    display: flex;
    align-items: center;
    gap: 6px;
    padding-inline-end: 6px;
    border-bottom: 1px solid rgba(43, 65, 76, 0.5);
  }
  @media (hover: hover) {
    .list li:not(.rest):hover {
      background: var(--slate-700);
    }
  }
  .open {
    flex: 1;
    min-width: 0;
    display: flex;
    align-items: center;
    gap: 12px;
    padding: 6px 10px;
    text-align: start;
    -webkit-touch-callout: none;
    user-select: none;
    -webkit-user-select: none;
  }
  .thumb {
    flex: none;
    display: grid;
    place-items: center;
    width: 40px;
    height: 40px;
    border-radius: var(--r-sm);
    overflow: hidden;
    background: var(--slate-700);
    color: var(--brass);
  }
  .thumb > * {
    grid-area: 1 / 1;
  }
  .thumb img {
    width: 100%;
    height: 100%;
    object-fit: cover;
  }
  .words {
    min-width: 0;
    display: flex;
    flex-direction: column;
    gap: 2px;
  }
  .name {
    font-size: var(--t-sm);
    font-weight: 500;
    color: var(--porcelain);
    overflow: hidden;
    text-overflow: ellipsis;
    white-space: nowrap;
  }
  .current .name {
    color: var(--live);
  }
  .facts-line {
    display: flex;
    align-items: center;
    gap: 6px;
    min-width: 0;
  }
  .live {
    flex: none;
    color: var(--live);
  }
  .paused {
    flex: none;
    color: var(--mist);
  }
  /* the rows of a long list that aren't drawn: an empty row as tall as all of them */
  .list li.rest {
    border: 0;
    padding: 0;
  }
  .fx {
    min-width: 0;
    color: var(--mist);
    font-size: var(--t-xs);
    overflow: hidden;
    text-overflow: ellipsis;
    white-space: nowrap;
  }
  /* "CUE": the folder's album is a CD image its sheet cuts into tracks */
  .cue {
    flex: none;
    padding: 0 5px;
    border: 1px solid var(--slate-500);
    border-radius: var(--r-sm);
    font-size: var(--t-xs);
    font-weight: 600;
    line-height: 1.4;
    color: var(--mist);
  }
  .in-folder {
    flex: none;
    max-width: 40%;
    overflow: hidden;
    text-overflow: ellipsis;
    color: var(--mist-dim);
    font-weight: 400;
  }
  .none {
    color: var(--mist);
    padding: 8px 0;
    margin: 0;
  }
  /* ---- the menu's head and its "skip this folder?" ---- */
  .menu-head {
    display: flex;
    align-items: center;
    gap: 12px;
    padding: 6px 10px 10px;
    margin-bottom: 4px;
    border-bottom: 1px solid var(--slate-600);
  }
  .ask {
    padding: 8px 10px;
  }
  .ask p {
    margin: 0 0 4px;
    color: var(--porcelain);
  }
  .answer {
    display: inline-flex;
    gap: 14px;
  }
  .quiet-link {
    padding: 6px 0;
    color: var(--mist);
    text-decoration: underline;
    text-decoration-color: var(--slate-500);
    text-underline-offset: 3px;
  }
  .quiet-link:hover {
    color: var(--porcelain);
  }
  .err {
    color: var(--alarm);
  }
  :global(html[data-look="glass"]) .thumb {
    background: rgba(255, 255, 255, 0.07);
  }

  /* phone: rows a finger can take, the buttons in an even row */
  @media (max-width: 700px), (max-height: 500px) {
    .folders {
      padding: 10px 12px 24px;
    }
    .up,
    .more {
      width: 44px;
      height: 44px;
    }
    .path {
      min-height: 48px;
      margin-bottom: 4px;
    }
    .crumbs button,
    .here {
      padding-block: 12px;
    }
    .head {
      gap: 10px;
    }
    .head .primary,
    .head .ghost {
      min-height: 44px;
    }
    .open {
      min-height: 64px;
      padding-inline: 6px;
    }
    .thumb {
      width: 48px;
      height: 48px;
      border-radius: var(--r-md);
    }
    .name {
      font-size: var(--t-md);
    }
    .fx {
      font-size: var(--t-sm);
    }
  }
</style>
