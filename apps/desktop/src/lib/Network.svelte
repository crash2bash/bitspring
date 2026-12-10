<script lang="ts" module>
  // Music on the network, browsed and played where it is (docs/network-sources.md): media
  // servers (UPnP/DLNA) and computers with shared folders (SMB) in one list; a server or folder
  // opens on a tap, a track plays its folder from there. Nothing goes into the library.
  import { SvelteMap } from "svelte/reactivity";
  import { api, type NetEntry, type NetServer } from "./api";

  /** One step down a server: the folder (undefined: its top), and what it held. */
  interface Level {
    folder: string | undefined;
    title: string;
    /** The folder's own picture (named by the entry it was opened from). */
    art: string | null;
    entries: NetEntry[];
    /** Where the list was scrolled when a folder below was opened: Up returns there. */
    scroll: number;
  }
  interface Open {
    server: NetServer;
    levels: Level[];
  }

  // Kept while the app runs: the section opens again where it was left (the screens come and go).
  const kept: { servers: NetServer[]; open: Open | null; listScroll: number } = { servers: [], open: null, listScroll: 0 };
  /** A search under way (the section can close and open again meanwhile). */
  let discovering: Promise<NetServer[]> | null = null;

  // ---- pictures: asked for as their rows come into sight, the latest kept ---------------------
  /** By the URL an entry named: a data: URL, or null where there is none. */
  const art = new SvelteMap<string, string | null>();
  /** What the pictures kept may come to (characters of data: URLs); the oldest go first and
   *  are asked for again if their rows come back. */
  const ART_BUDGET = 48 << 20;
  let artSize = 0;
  function keepArt(url: string, src: string | null) {
    art.set(url, src);
    artSize += src?.length ?? 0;
    for (const [k, v] of art) {
      if (artSize <= ART_BUDGET) break;
      if (k === url) continue;
      art.delete(k);
      asked.delete(k);
      artSize -= v?.length ?? 0;
    }
  }
  const asked = new Set<string>();
  const waiting: string[] = [];
  let fetching = 0;
  /** Pictures fetched at once (each is a request to the server, some a few hundred KB). */
  const AT_ONCE = 4;

  function wantArt(url: string | null | undefined) {
    if (!url || asked.has(url)) return;
    asked.add(url);
    waiting.push(url);
    pump();
  }
  function pump() {
    while (fetching < AT_ONCE && waiting.length) {
      const url = waiting.shift()!;
      fetching++;
      api
        .networkArt(url)
        .then(
          (src) => keepArt(url, src),
          // (Not kept: the row asks again the next time it is drawn.)
          () => asked.delete(url),
        )
        .finally(() => {
          fetching--;
          pump();
        });
    }
  }
</script>

<script lang="ts">
  import { onMount, tick, untrack } from "svelte";
  import { errorText, longDuration, netToLib, type EngineError } from "./api";
  import { remember } from "./labels.svelte";
  import { collator as makeCollator, list, t, tn } from "./i18n.svelte";
  import { NET_SORTS, folderSortOf, sortNetTracks } from "./folderSort";
  import TrackTable from "./TrackTable.svelte";
  import PopMenu from "./PopMenu.svelte";
  import { hold } from "./hold";
  import { seen } from "./seen";
  import { framed, onScrollOrResize, pitchOf, rowsInSight } from "./inSight";
  import { backCloses } from "./sheet";

  let {
    currentPath = null,
    home = 0,
    onplay,
    onshuffle,
    onenqueue,
  }: {
    currentPath?: string | null;
    /** Goes up when the Network tab is tapped while open: back to the servers, or up to the top. */
    home?: number;
    onplay: (paths: string[], start: number) => void;
    onshuffle: (paths: string[]) => void;
    onenqueue: (paths: string[]) => void;
  } = $props();

  let servers = $state.raw<NetServer[]>(kept.servers);
  let open = $state.raw<Open | null>(kept.open);
  let searching = $state(false);
  let loading = $state(false);
  let error = $state<string | null>(null);
  let body = $state<HTMLElement>();

  $effect(() => {
    kept.servers = servers;
    kept.open = open;
  });

  // ---- the order of a folder's tracks on a media server: the server's own, or as the Tracks
  // list sorts (kept between launches). A share's are files by name, with no tags to sort by.
  const SORT_KEY = "net.sort";
  function loadSort() {
    try {
      // (Quality is no choice here: a server sends no bits or rate.)
      const sort = folderSortOf(JSON.parse(localStorage.getItem(SORT_KEY) ?? "null"));
      return NET_SORTS.includes(sort) ? sort : folderSortOf(null);
    } catch {
      return folderSortOf(null);
    }
  }
  let sort = $state(loadSort());
  $effect(() => {
    try {
      localStorage.setItem(SORT_KEY, JSON.stringify(sort));
    } catch {}
  });
  const collator = $derived(makeCollator());

  const level = $derived(open ? open.levels[open.levels.length - 1] : null);
  const folders = $derived(level ? level.entries.filter((e) => e.kind === "folder") : []);
  /** The folder's tracks as the server listed them. */
  const listed = $derived(level ? level.entries.filter((e) => e.kind === "track") : []);
  const sortable = $derived(open?.server.kind === "dlna");
  /** In the order chosen (the server's, unless another is): as shown, played and queued. */
  const tracks = $derived(sortNetTracks(listed, sortable ? sort : "name", collator.compare));
  const rows = $derived(tracks.map(netToLib));
  const artOf = $derived(new Map(tracks.map((e) => [e.id, e.art ?? null])));
  /** The tracks' own pictures, when they differ (a media server's "All tracks"): then each row
   *  shows its own; else the folder's head shows the one they share. */
  const trackArts = $derived(new Set(tracks.map((e) => e.art).filter(Boolean)));
  /** The tracks are of one album (or say none): the head speaks for them. */
  const oneAlbum = $derived(new Set(tracks.map((e) => e.album).filter(Boolean)).size <= 1);
  const headArt = $derived(level ? (level.art ?? (trackArts.size === 1 ? [...trackArts][0] : null)) : null);
  const columns = $derived.by(() => {
    return [
      "number",
      "title",
      ...(tracks.some((e) => e.artist) ? (["artist"] as const) : []),
      ...(oneAlbum ? [] : (["album"] as const)),
      ...(tracks.some((e) => e.duration) ? (["duration"] as const) : []),
      "format",
    ] as ("number" | "title" | "artist" | "album" | "duration" | "format")[];
  });
  /** Who the folder's tracks are by, when one artist (an album). */
  const by = $derived.by(() => {
    const names = new Set(tracks.map((e) => e.albumArtist ?? e.artist).filter(Boolean));
    return names.size === 1 ? [...names][0]! : null;
  });
  const year = $derived(oneAlbum ? (tracks.find((e) => e.year)?.year ?? null) : null);
  const total = $derived(tracks.reduce((s, e) => s + (e.duration ?? 0), 0));

  // ---- a long list of folders is drawn through a window (see inSight.ts) -------------------------
  // A media server's "Albums" can hold thousands: only the rows in sight are drawn, with a few
  // more on either side; two empty rows hold the height of the rest. (As FolderBrowser does.)
  const WINDOW_FROM = 150;
  const MARGIN = 30;
  const STEP = 15;
  let listEl = $state<HTMLUListElement>();
  let rowHeight = $state(53);
  let span = $state({ from: 0, to: 3 * MARGIN });
  let windowed = $derived(folders.length > WINDOW_FROM);
  let from = $derived(windowed ? Math.max(0, Math.min(span.from, folders.length - STEP)) : 0);
  let to = $derived(windowed ? Math.min(Math.max(span.to, from + STEP), folders.length) : folders.length);
  let drawn = $derived(windowed ? folders.slice(from, to) : folders);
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
  $effect(() => {
    void folders;
    void rowHeight;
    if (windowed) placeSoon();
  });
  $effect(() => {
    if (!windowed || !listEl || !drawn.length) return;
    const h = pitchOf(listEl.querySelectorAll(":scope > li:not(.rest)"));
    if (h > 0 && Math.abs(h - untrack(() => rowHeight)) > 0.01) rowHeight = h;
  });

  // ---- the servers -------------------------------------------------------------------------------
  async function discover() {
    searching = true;
    try {
      discovering ??= api.networkDiscover().finally(() => (discovering = null));
      servers = await discovering;
    } catch (e) {
      error = errorText(e);
    } finally {
      searching = false;
    }
  }

  onMount(() => {
    (async () => {
      try {
        servers = await api.networkServers();
      } catch (e) {
        error = errorText(e);
      }
      await discover();
    })();
    if (!open) tick().then(() => body?.scrollTo({ top: kept.listScroll }));
    return () => {
      if (!open) kept.listScroll = body?.scrollTop ?? 0;
    };
  });

  // ---- going down and back up ------------------------------------------------------------------
  /** The latest browse: an older one that answers late is dropped. */
  let seq = 0;

  async function go(server: NetServer, above: Level[], folder: string | undefined, title: string, picture: string | null) {
    const mine = ++seq;
    loading = true;
    error = null;
    try {
      const entries = await api.networkBrowse(server.id, folder);
      if (mine !== seq) return;
      if (!open) kept.listScroll = body?.scrollTop ?? 0;
      const scroll = body?.scrollTop ?? 0;
      const levels = above.map((l, i) => (i === above.length - 1 ? { ...l, scroll } : l));
      open = { server, levels: [...levels, { folder, title, art: picture, entries, scroll: 0 }] };
      await tick();
      body?.scrollTo({ top: 0 });
    } catch (e) {
      if (mine !== seq) return;
      failed(e, server, () => go(server, above, folder, title, picture));
    } finally {
      if (mine === seq) loading = false;
    }
  }

  const openServer = (s: NetServer) => go(s, [], undefined, s.name, null);
  const openFolder = (e: NetEntry) => open && go(open.server, open.levels, e.id, e.title, e.art ?? null);

  /** Back to level `i` of the open server (-1: the servers). */
  async function backTo(i: number) {
    if (!open) return;
    seq++;
    loading = false;
    error = null;
    if (i < 0) {
      open = null;
      await tick();
      body?.scrollTo({ top: kept.listScroll });
      return;
    }
    const levels = open.levels.slice(0, i + 1);
    open = { ...open, levels };
    await tick();
    body?.scrollTo({ top: levels[levels.length - 1].scroll });
  }
  const up = () => open && backTo(open.levels.length - 2);

  let homeSeen = untrack(() => home);
  $effect(() => {
    if (home === homeSeen) return;
    homeSeen = home;
    untrack(() => {
      if (form) form = null;
      else if (open) backTo(-1);
      else body?.scrollTo({ top: 0, behavior: "smooth" });
    });
  });
  // Android Back goes up a level (or closes the sign-in form), as Up does: one step of the
  // history for the level open now, made again for the next.
  const depth = $derived(open?.levels.length ?? 0);
  $effect(() => {
    if (depth) return backCloses(() => up());
  });

  // ---- playing ---------------------------------------------------------------------------------
  function paths(): string[] {
    remember(tracks.map((e) => ({ path: e.id, title: e.title, artist: e.artist ?? e.albumArtist ?? null, album: e.album ?? null, duration: e.duration ?? null })));
    return tracks.map((e) => e.id);
  }
  const play = (i: number) => onplay(paths(), i);
  const shuffle = () => onshuffle(paths());
  const enqueue = () => onenqueue(paths());

  // ---- signing in to a computer ------------------------------------------------------------------
  interface Form {
    host: string;
    user: string;
    password: string;
    share: string;
    name: string;
    /** Signing in to a server that asked: its address stays as it is. */
    asked: boolean;
    busy: boolean;
    error: string | null;
    /** What to do once it is in (the browse that was refused); else open the server. */
    then: (() => void) | null;
  }
  let form = $state<Form | null>(null);
  const formOpen = $derived(form !== null);
  $effect(() => {
    if (formOpen) return backCloses(() => (form = null));
  });

  function signIn(host: string, name: string, then: (() => void) | null, asked: boolean) {
    form = { host, user: "", password: "", share: "", name, asked, busy: false, error: null, then };
  }

  function isCode<C extends EngineError["code"]>(e: unknown, code: C): e is Extract<EngineError, { code: C }> {
    return !!e && typeof e === "object" && "code" in e && (e as { code: unknown }).code === code;
  }

  /** A browse failed: a server that wants an account gets the sign-in form, the rest is said. */
  function failed(e: unknown, server: NetServer, retry: () => void) {
    if (isCode(e, "networkLogin")) signIn(e.server, server.kind === "smb" ? server.name : "", retry, true);
    else error = errorText(e);
  }

  async function submit(e: SubmitEvent) {
    e.preventDefault();
    const f = form;
    if (!f || f.busy || !f.host.trim()) return;
    f.busy = true;
    f.error = null;
    try {
      const s = await api.networkAddSmb(f.host.trim(), f.user.trim(), f.password, f.name.trim() || undefined, f.share.trim() || undefined);
      servers = [...servers.filter((x) => x.id !== s.id), s];
      form = null;
      if (f.then) f.then();
      else openServer(s);
    } catch (err) {
      f.busy = false;
      f.error = errorText(err);
    }
  }

  // ---- a server's actions ------------------------------------------------------------------------
  let menu = $state<{ server: NetServer; at: { x: number; y: number } } | null>(null);
  function fromButton(s: NetServer, e: MouseEvent) {
    e.stopPropagation();
    const r = (e.currentTarget as HTMLElement).getBoundingClientRect();
    menu = { server: s, at: { x: r.left, y: r.bottom + 4 } };
  }
  async function forget(s: NetServer) {
    menu = null;
    try {
      await api.networkForget(s.id);
      servers = await api.networkServers();
      if (open?.server.id === s.id) open = null;
    } catch (e) {
      error = errorText(e);
    }
  }
  /** An SMB server's own address: its id without the scheme. */
  const hostOf = (s: NetServer) => s.id.replace(/^smb:\/\//, "");
</script>

{#snippet folderSign()}
  <svg class="sign" width="20" height="20" viewBox="0 0 20 20" aria-hidden="true"><path d="M2.5 5.2c0-.8.6-1.4 1.4-1.4h3.9l1.7 1.9h6.6c.8 0 1.4.6 1.4 1.4v7.7c0 .8-.6 1.4-1.4 1.4H3.9c-.8 0-1.4-.6-1.4-1.4z" fill="currentColor" /></svg>
{/snippet}

{#snippet serverSign(s: NetServer)}
  {#if s.kind === "dlna"}
    <!-- a media server: a box with a disc in it -->
    <svg class="sign" width="22" height="22" viewBox="0 0 22 22" aria-hidden="true"><rect x="2.5" y="4" width="17" height="14" rx="2" fill="none" stroke="currentColor" stroke-width="1.5" /><circle cx="11" cy="11" r="4" fill="none" stroke="currentColor" stroke-width="1.5" /><circle cx="11" cy="11" r="1.1" fill="currentColor" /></svg>
  {:else}
    <!-- a computer that shares folders -->
    <svg class="sign" width="22" height="22" viewBox="0 0 22 22" aria-hidden="true"><rect x="2.5" y="3.5" width="17" height="11" rx="1.5" fill="none" stroke="currentColor" stroke-width="1.5" /><path d="M8 18.5h6M11 14.5v4" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" /></svg>
  {/if}
{/snippet}

{#snippet more(label: string, onclick: (e: MouseEvent) => void)}
  <button class="more" {onclick} aria-label={label} title={label} aria-haspopup="menu">
    <svg width="16" height="16" viewBox="0 0 16 16" aria-hidden="true"><circle cx="3" cy="8" r="1.5" fill="currentColor" /><circle cx="8" cy="8" r="1.5" fill="currentColor" /><circle cx="13" cy="8" r="1.5" fill="currentColor" /></svg>
  </button>
{/snippet}

<section class="network" aria-label={t("nav.network")}>
  {#if !form}
  <div class="toolbar">
    {#if open}
      <nav class="path" aria-label={t("lib.folders")}>
        <button class="up" onclick={up} aria-label={t("lib.up")} title={t("lib.up")}>
          <svg width="8" height="12" viewBox="0 0 8 12" aria-hidden="true"><path d="M7 1L2 6l5 5" fill="none" stroke="currentColor" stroke-width="1.6" /></svg>
        </button>
        <ol class="crumbs">
          <li><button onclick={() => backTo(-1)}>{t("nav.network")}</button></li>
          {#each open.levels as l, i (i)}
            <li>
              <svg class="sep" width="7" height="10" viewBox="0 0 7 10" aria-hidden="true"><path d="M1.5 1l4 4-4 4" fill="none" stroke="currentColor" stroke-width="1.4" /></svg>
              {#if i === open.levels.length - 1}
                <span class="here" aria-current="location">{l.title}</span>
              {:else}
                <button onclick={() => backTo(i)}>{l.title}</button>
              {/if}
            </li>
          {/each}
        </ol>
      </nav>
    {:else}
      <p class="status" aria-live="polite">
        {#if searching}<span class="spin" aria-hidden="true"></span>{t("net.searching")}{/if}
      </p>
      <div class="tools">
        <button class="ghost" onclick={discover} disabled={searching}>{t("net.searchAgain")}</button>
        <button class="ghost" onclick={() => signIn("", "", null, false)}>{t("net.add")}</button>
      </div>
    {/if}
  </div>
  {/if}

  <div class="body" bind:this={body}>
    {#if error && !form}<p class="err" role="alert">{error}</p>{/if}

    {#if form}
      <form class="signin" onsubmit={submit}>
        <h2>{form.asked ? t("net.signInTitle", { server: form.name || form.host }) : t("net.add")}</h2>
        <p class="fine">{t("net.formText")}</p>
        <label>
          <span>{t("net.address")}</span>
          <input type="text" bind:value={form.host} placeholder={t("net.addressHint")} readonly={form.asked} autocapitalize="off" autocorrect="off" spellcheck="false" required />
        </label>
        <div class="pair">
          <label>
            <span>{t("net.user")}</span>
            <input type="text" bind:value={form.user} placeholder={t("net.optional")} autocomplete="username" autocapitalize="off" autocorrect="off" spellcheck="false" />
          </label>
          <label>
            <span>{t("net.password")}</span>
            <input type="password" bind:value={form.password} placeholder={t("net.optional")} autocomplete="current-password" />
          </label>
        </div>
        <p class="fine">{t("net.guestHint")}</p>
        <!-- (The share asked for a server that asked too: one that won't list its shares lets
             one be opened by name.) -->
        <div class="pair">
          <label>
            <span>{t("net.share")}</span>
            <input type="text" bind:value={form.share} placeholder={t("net.optional")} title={t("net.shareHint")} autocapitalize="off" autocorrect="off" spellcheck="false" />
            <small>{t("net.shareHint")}</small>
          </label>
          {#if !form.asked}
            <label>
              <span>{t("net.name")}</span>
              <input type="text" bind:value={form.name} placeholder={t("net.optional")} />
            </label>
          {/if}
        </div>
        {#if form.error}<p class="err" role="alert">{form.error}</p>{/if}
        <div class="actions">
          <button class="primary" type="submit" disabled={form.busy || !form.host.trim()}>{form.busy ? t("net.checking") : t("net.connect")}</button>
          <button class="ghost" type="button" onclick={() => (form = null)}>{t("pl.cancel")}</button>
        </div>
      </form>
    {:else if open && level}
      {#if tracks.length}
        {#key level}
          <div class="head">
            <div class="art" use:seen={() => wantArt(headArt)}>
              {@render folderSign()}
              {#if headArt && art.get(headArt)}<img src={art.get(headArt)} alt="" />{/if}
            </div>
            <div class="info">
              <h2>{level.title}</h2>
              {#if by}<p class="by">{by}</p>{/if}
              <p class="facts">{list([year ? String(year) : null, folders.length > 0 && tn("lib.nFolders", folders.length), tn("lib.nTracks", tracks.length), total > 0 && longDuration(total)])}</p>
              <div class="actions">
                <button class="primary" onclick={() => play(0)}>{t("lib.playAll")}</button>
                <button class="ghost" onclick={shuffle}>{t("common.shuffle")}</button>
                <button class="ghost" onclick={enqueue}>{t("lib.enqueue")}</button>
                {#if sortable && tracks.length > 1}
                  <select class="sort" bind:value={sort} aria-label={t("lib.trackSortLabel")} title={t("lib.trackSortLabel")}>
                    {#each NET_SORTS as k (k)}
                      <option value={k}>{t(k === "name" ? "lib.trackSort.server" : `lib.trackSort.${k}`)}</option>
                    {/each}
                  </select>
                {/if}
              </div>
            </div>
          </div>
        {/key}
      {/if}

      {#if folders.length}
        <ul class="list" aria-label={t("lib.folders")} bind:this={listEl}>
          {#if from > 0}<li class="rest" aria-hidden="true" style:height="{from * rowHeight}px"></li>{/if}
          {#each drawn as f, k (f.id)}
            <li aria-setsize={windowed ? folders.length : undefined} aria-posinset={windowed ? from + k + 1 : undefined}>
              <button class="open" onclick={() => openFolder(f)} aria-label={t("lib.openFolder", { name: f.title })}>
                <span class="thumb" aria-hidden="true" use:seen={() => wantArt(f.art)}>
                  {@render folderSign()}
                  {#if f.art && art.get(f.art)}<img src={art.get(f.art)} alt="" decoding="async" />{/if}
                </span>
                <span class="words"><span class="name">{f.title}</span></span>
              </button>
            </li>
          {/each}
          {#if to < folders.length}<li class="rest" aria-hidden="true" style:height="{(folders.length - to) * rowHeight}px"></li>{/if}
        </ul>
      {/if}

      {#if tracks.length}
        <TrackTable
          tracks={rows}
          {currentPath}
          sortable={false}
          {columns}
          onplay={(_, i) => play(i)}
          cover={trackArts.size > 1 ? (tr) => { const u = artOf.get(tr.path); return (u && art.get(u)) || null; } : undefined}
          coverSeen={trackArts.size > 1 ? (tr) => wantArt(artOf.get(tr.path)) : undefined}
        />
      {/if}

      {#if !folders.length && !tracks.length && !loading}<p class="none">{t("net.empty")}</p>{/if}
    {:else}
      {#if servers.length}
        <ul class="list" aria-label={t("nav.network")}>
          {#each servers as s (s.id)}
            <li class:offline={!s.online}>
              <button class="open" onclick={() => openServer(s)} use:hold={(x, y) => { if (s.saved) menu = { server: s, at: { x, y } }; }}>
                <span class="thumb server" aria-hidden="true">{@render serverSign(s)}</span>
                <span class="words">
                  <span class="name">{s.name}</span>
                  <span class="facts-line">
                    {#if !s.online}<span class="badge">{t("net.offline")}</span>{/if}
                    <span class="fx">{list([t(s.kind === "dlna" ? "net.mediaServer" : "net.computer"), s.detail !== s.name && s.detail])}</span>
                  </span>
                </span>
              </button>
              {#if s.saved}{@render more(t("net.serverActions"), (e) => fromButton(s, e))}{/if}
            </li>
          {/each}
        </ul>
      {:else if !searching}
        <div class="empty">
          <p class="none">{t("net.none")}</p>
          <p class="fine">{t("net.noneHint")}</p>
        </div>
      {/if}
    {/if}
    {#if loading && !form}<p class="none" aria-live="polite">{t("stream.loading")}</p>{/if}
  </div>
</section>

{#if menu}
  {@const s = menu.server}
  <PopMenu at={menu.at} label={t("net.serverActions")} onclose={() => (menu = null)}>
    <div class="menu-head">
      <span class="thumb server" aria-hidden="true">{@render serverSign(s)}</span>
      <span class="words">
        <span class="name">{s.name}</span>
        <span class="fx">{s.detail}</span>
      </span>
    </div>
    {#if s.kind === "smb"}
      <button role="menuitem" onclick={() => ((menu = null), signIn(hostOf(s), s.name, () => openServer(s), true))}>{t("net.changeSignIn")}</button>
    {/if}
    <button role="menuitem" class="warn" onclick={() => forget(s)}>{t("net.forget")}</button>
  </PopMenu>
{/if}

<style>
  .network {
    display: flex;
    flex-direction: column;
    min-height: 0;
    min-width: 0;
    flex: 1;
  }
  .toolbar {
    display: flex;
    align-items: center;
    gap: 12px;
    min-height: 62px;
    padding: 10px 24px;
    border-bottom: 1px solid var(--slate-600);
  }
  .status {
    flex: 1;
    min-width: 0;
    margin: 0;
    display: flex;
    align-items: center;
    gap: 10px;
    color: var(--mist);
    font-size: var(--t-sm);
  }
  .spin {
    flex: none;
    width: 14px;
    height: 14px;
    border-radius: 50%;
    border: 2px solid var(--slate-500);
    border-top-color: var(--porcelain);
    animation: spin 0.9s linear infinite;
  }
  @keyframes spin {
    to {
      transform: rotate(360deg);
    }
  }
  .tools {
    display: flex;
    flex-wrap: wrap;
    gap: 10px;
    margin-inline-start: auto;
  }
  /* ---- where it is: Up, then the path ---- */
  .path {
    flex: 1;
    min-width: 0;
    display: flex;
    align-items: center;
    gap: 6px;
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
  .body {
    flex: 1;
    min-height: 0;
    overflow: auto;
    padding: 18px 24px 32px;
  }
  /* ---- a folder of tracks: its picture, what it is, Play all ---- */
  .head {
    display: grid;
    grid-template-columns: 160px 1fr;
    gap: 24px;
    align-items: end;
    margin-bottom: 22px;
  }
  .art {
    aspect-ratio: 1;
    display: grid;
    place-items: center;
    border-radius: var(--r-md);
    overflow: hidden;
    color: var(--slate-500);
    background:
      repeating-linear-gradient(90deg, rgba(232, 237, 234, 0.05) 0 2px, transparent 2px 8px),
      var(--slate-700);
    box-shadow: 0 14px 30px rgba(5, 12, 15, 0.5);
  }
  .art > * {
    grid-area: 1 / 1;
  }
  .art .sign {
    width: 44px;
    height: 44px;
  }
  .art img {
    width: 100%;
    height: 100%;
    object-fit: cover;
  }
  .info {
    min-width: 0;
  }
  .info h2 {
    margin: 0;
    font-family: var(--font-display);
    font-weight: 600;
    font-size: var(--t-2xl);
    line-height: 1.05;
    overflow-wrap: anywhere;
  }
  .by {
    margin: 4px 0 0;
    font-size: var(--t-lg);
    font-weight: 500;
  }
  .facts {
    margin: 6px 0 0;
    color: var(--mist);
    font-size: var(--t-sm);
  }
  .actions {
    display: flex;
    flex-wrap: wrap;
    gap: 12px;
    margin-top: 16px;
  }
  .primary {
    padding: 8px 16px;
    border-radius: var(--r-md);
    background: var(--porcelain);
    color: var(--ink);
    font-weight: 600;
  }
  .primary:hover:not(:disabled) {
    filter: brightness(1.08);
  }
  .primary:disabled {
    opacity: 0.6;
  }
  .ghost {
    padding: 8px 16px;
    border-radius: var(--r-md);
    border: 1px solid var(--slate-500);
    font-weight: 600;
  }
  .ghost:hover:not(:disabled) {
    border-color: var(--mist);
  }
  .ghost:disabled {
    opacity: 0.6;
  }
  /* the order of the tracks: as tall as the buttons beside it */
  .sort {
    padding: 8px 12px;
    border-color: var(--slate-500);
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
  /* ---- servers and folders: rows like the library's folders ---- */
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
  /* the rows of a long list that aren't drawn: an empty row as tall as all of them */
  .list li.rest {
    border: 0;
    padding: 0;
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
  .thumb.server {
    color: var(--porcelain);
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
  .facts-line {
    display: flex;
    align-items: center;
    gap: 6px;
    min-width: 0;
  }
  .fx {
    min-width: 0;
    color: var(--mist);
    font-size: var(--t-xs);
    overflow: hidden;
    text-overflow: ellipsis;
    white-space: nowrap;
  }
  /* a saved server that isn't on the network now: quieter, and says so */
  .offline .thumb,
  .offline .name {
    opacity: 0.55;
  }
  .badge {
    flex: none;
    padding: 0 5px;
    border: 1px solid var(--slate-500);
    border-radius: var(--r-sm);
    font-size: var(--t-xs);
    font-weight: 600;
    line-height: 1.4;
    color: var(--mist);
  }
  .none {
    color: var(--mist);
    padding: 8px 0;
    margin: 0;
  }
  .empty {
    max-width: 58ch;
  }
  .fine {
    margin: 0;
    font-size: var(--t-sm);
    color: var(--mist-dim);
  }
  .err {
    margin: 0 0 16px;
    padding: 10px 14px;
    border-radius: var(--r-md);
    font-size: var(--t-sm);
    background: var(--slate-700);
    color: var(--alarm);
  }
  /* ---- signing in to a computer ---- */
  .signin {
    max-width: 560px;
    display: flex;
    flex-direction: column;
    gap: 14px;
    padding: 8px 0;
  }
  .signin h2 {
    margin: 0;
    font-family: var(--font-display);
    font-weight: 600;
    font-size: var(--t-2xl);
    overflow-wrap: anywhere;
  }
  .signin .fine {
    margin-top: -6px;
  }
  .pair {
    display: grid;
    grid-template-columns: 1fr 1fr;
    gap: 14px;
  }
  .signin label {
    display: flex;
    flex-direction: column;
    gap: 4px;
    min-width: 0;
    font-size: var(--t-xs);
    color: var(--mist);
  }
  .signin small {
    font-size: var(--t-xs);
    color: var(--mist-dim);
  }
  .signin input {
    font: inherit;
    font-size: var(--t-sm);
    color: var(--porcelain);
    background-color: var(--slate-700);
    border: 1px solid var(--slate-600);
    border-radius: var(--r-sm);
    padding: 8px 10px;
    min-width: 0;
    user-select: text;
    -webkit-user-select: text;
  }
  .signin input:focus {
    border-color: var(--mist);
    outline: none;
  }
  .signin input[readonly] {
    color: var(--mist);
  }
  .signin .err {
    margin: 0;
  }
  .signin .actions {
    margin-top: 4px;
  }
  /* ---- the menu's head ---- */
  .menu-head {
    display: flex;
    align-items: center;
    gap: 12px;
    padding: 6px 10px 10px;
    margin-bottom: 4px;
    border-bottom: 1px solid var(--slate-600);
  }
  :global(html[data-look="glass"]) .thumb {
    background: rgba(255, 255, 255, 0.07);
  }
  :global(html[data-look="glass"]) .signin input {
    background-color: rgba(255, 255, 255, 0.07);
    border-color: var(--glass-edge);
  }

  /* phone: rows a finger can take, the buttons in an even row */
  @media (max-width: 700px), (max-height: 500px) {
    .toolbar {
      gap: 10px;
      min-height: 56px;
      padding: 6px 12px;
    }
    .status:empty {
      display: none;
    }
    .tools {
      flex: 1;
      margin-inline-start: 0;
    }
    .tools .ghost {
      flex: 1;
      min-height: 44px;
    }
    .up,
    .more {
      width: 44px;
      height: 44px;
    }
    .crumbs button,
    .here {
      padding-block: 12px;
    }
    .body {
      padding: 12px 12px 24px;
    }
    .head {
      grid-template-columns: 112px minmax(0, 1fr);
      gap: 16px;
    }
    .actions .primary,
    .actions .ghost {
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
    .pair {
      grid-template-columns: 1fr;
    }
    .signin input {
      font-size: 16px;
      min-height: 44px;
    }
  }
</style>
