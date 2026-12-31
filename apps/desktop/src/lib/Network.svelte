<script lang="ts" module>
  // Music on the network, browsed and played where it is (docs/network-sources.md): media
  // servers (UPnP/DLNA) and computers with shared folders (SMB) in one list; a server or folder
  // opens on a tap, a track plays its folder from there. Nothing goes into the library.
  import { SvelteMap } from "svelte/reactivity";
  import { api, type NetEntry, type NetServer } from "./api";

  /** One step down a server: the folder (undefined: its top), and what it held (null: not asked
   *  yet, a folder above a pinned one opened). */
  interface Level {
    folder: string | undefined;
    title: string;
    /** The folder's own picture (named by the entry it was opened from). */
    art: string | null;
    entries: NetEntry[] | null;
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
  import { isPinOf, netPins, pinFolder, pinTitle, withPin, withoutPin, type NetPin } from "./netPins";
  import { NET_SORTS, folderSortLabel, folderSortOf, sortNetTracks } from "./folderSort";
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

  // ---- folders pinned: above the servers, opened in one click (netPins.ts) ----------------------
  const PINS_KEY = "net.pins";
  function loadPins() {
    try {
      return netPins(JSON.parse(localStorage.getItem(PINS_KEY) ?? "null"));
    } catch {
      return [];
    }
  }
  let pins = $state.raw(loadPins());
  function setPins(next: NetPin[]) {
    pins = next;
    try {
      localStorage.setItem(PINS_KEY, JSON.stringify(next));
    } catch {}
  }
  const isPinned = (p: NetPin) => pins.some((x) => isPinOf(x, p.server, pinFolder(p)));
  const togglePin = (p: NetPin) => setPins(isPinned(p) ? withoutPin(pins, p.server, pinFolder(p)) : withPin(pins, p));
  /** What pinning the open folder, or `entry` listed in it, keeps; null: a server's top, which
   *  is in the list already. */
  function pinOf(entry?: NetEntry): NetPin | null {
    if (!open) return null;
    const path = open.levels.flatMap((l) => (l.folder === undefined ? [] : [{ folder: l.folder, title: l.title }]));
    if (entry) path.push({ folder: entry.id, title: entry.title });
    return path.length ? { server: open.server.id, kind: open.server.kind, serverName: open.server.name, path } : null;
  }
  const herePin = $derived(pinOf());
  /** The open server's folders that are pinned, by id: for its rows. */
  const pinnedHere = $derived(new Set(pins.filter((p) => p.server === open?.server.id).map(pinFolder)));
  /** The server a pin is on: as listed, else as the pin remembers it (a media server not found
   *  this time, a computer of a settings backup restored here). */
  const serverOf = (p: NetPin): NetServer =>
    servers.find((s) => s.id === p.server) ?? { id: p.server, kind: p.kind === "dlna" ? "dlna" : "smb", name: p.serverName, detail: "", saved: true, online: false };
  /** Where a pinned folder is: its server and the folders above it. */
  const whereOf = (p: NetPin) => [p.serverName, ...p.path.slice(0, -1).map((s) => s.title)].join(" › ");

  const level = $derived(open ? open.levels[open.levels.length - 1] : null);
  const entries = $derived(level?.entries ?? []);
  const folders = $derived(entries.filter((e) => e.kind === "folder"));
  /** The folder's tracks as the server listed them. */
  const listed = $derived(entries.filter((e) => e.kind === "track"));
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
      failed(e, server, folder, (s) => go(s, above, folder, title, picture));
    } finally {
      if (mine === seq) loading = false;
    }
  }

  const openServer = (s: NetServer) => go(s, [], undefined, s.name, null);
  const openFolder = (e: NetEntry) => open && go(open.server, open.levels, e.id, e.title, e.art ?? null);

  /** A pinned folder, with the folders above it on the path: each is asked for when gone up to. */
  function openPin(p: NetPin) {
    const server = serverOf(p);
    const unread = (folder: string | undefined, title: string): Level => ({ folder, title, art: null, entries: null, scroll: 0 });
    go(server, [unread(undefined, server.name), ...p.path.slice(0, -1).map((s) => unread(s.folder, s.title))], pinFolder(p), pinTitle(p), null);
  }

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
    const to = levels[i];
    if (!to.entries) return go(open.server, levels.slice(0, i), to.folder, to.title, to.art);
    open = { ...open, levels };
    await tick();
    body?.scrollTo({ top: to.scroll });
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

  // The open folder in sight: a deep path (a pinned folder's, say) runs off the start edge.
  let crumbs = $state<HTMLElement>();
  $effect(() => {
    void level;
    const el = crumbs;
    if (!el) return;
    tick().then(() => {
      const rtl = getComputedStyle(el).direction === "rtl";
      el.scrollLeft = rtl ? -el.scrollWidth : el.scrollWidth;
    });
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
    then: ((s: NetServer) => void) | null;
  }
  let form = $state<Form | null>(null);
  const formOpen = $derived(form !== null);
  $effect(() => {
    if (formOpen) return backCloses(() => (form = null));
  });

  function signIn(host: string, name: string, then: Form["then"], asked: boolean, share = "") {
    form = { host, user: "", password: "", share, name, asked, busy: false, error: null, then };
  }

  function isCode<C extends EngineError["code"]>(e: unknown, code: C): e is Extract<EngineError, { code: C }> {
    return !!e && typeof e === "object" && "code" in e && (e as { code: unknown }).code === code;
  }

  /** The browse of `folder` failed: a server that wants an account gets the sign-in form, the rest
   *  is said. The form has the folder's share (a pinned one, restored on another computer, comes
   *  without its server's saved share: one that hides its list of shares needs it named). */
  function failed(e: unknown, server: NetServer, folder: string | undefined, retry: (s: NetServer) => void) {
    // (By the name in the list only: a pin restored from a backup brings a name of its own, and an
    // account is given to the computer at the address.)
    const name = server.kind === "smb" ? servers.find((s) => s.id === server.id)?.name : undefined;
    if (isCode(e, "networkLogin")) signIn(e.server, name ?? "", retry, true, server.kind === "smb" ? folder?.split("/")[0] : undefined);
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
      if (f.then) f.then(s);
      else openServer(s);
    } catch (err) {
      f.busy = false;
      f.error = errorText(err);
    }
  }

  // ---- a folder's actions: pin it, or unpin it ----------------------------------------------------
  let pinMenu = $state<{ pin: NetPin; at: { x: number; y: number } } | null>(null);
  function openPinMenu(pin: NetPin | null, x: number, y: number) {
    if (pin) pinMenu = { pin, at: { x, y } };
  }
  function pinMenuFrom(pin: NetPin | null, e: MouseEvent) {
    e.stopPropagation();
    const r = (e.currentTarget as HTMLElement).getBoundingClientRect();
    openPinMenu(pin, r.left, r.bottom + 4);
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
      // Its folders pinned go with it: they would open as a guest, or not at all.
      if (pins.some((p) => p.server === s.id)) setPins(pins.filter((p) => p.server !== s.id));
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

{#snippet pinSign(on: boolean, size: number)}
  <!-- a push pin, filled where the folder is pinned -->
  <svg width={size} height={size} viewBox="0 0 16 16" aria-hidden="true"><path d="M5.2 1.8h5.6M6.2 1.8v4.4L4 8.6v1.2h8V8.6L9.8 6.2V1.8" fill={on ? "currentColor" : "none"} stroke="currentColor" stroke-width="1.3" stroke-linejoin="round" stroke-linecap="round" /><path d="M8 9.8v4.6" stroke="currentColor" stroke-width="1.3" stroke-linecap="round" /></svg>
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
        <ol class="crumbs" bind:this={crumbs}>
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
        {#if herePin}
          {@const on = isPinned(herePin)}
          <button class="pin" class:on onclick={() => herePin && togglePin(herePin)} aria-label={t(on ? "net.unpin" : "net.pin")} title={t(on ? "net.unpin" : "net.pin")}>
            {@render pinSign(on, 16)}
          </button>
        {/if}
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
                      <option value={k}>{t(folderSortLabel(k, "lib.trackSort.server"))}</option>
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
            <!-- A media server's album folder names its artist. (With that line or without, a row
                 is as tall as its picture: the window below counts on it.) -->
            {@const artist = f.artist ?? f.albumArtist}
            <li aria-setsize={windowed ? folders.length : undefined} aria-posinset={windowed ? from + k + 1 : undefined}>
              <button class="open" onclick={() => openFolder(f)} use:hold={(x, y) => openPinMenu(pinOf(f), x, y)} aria-label={t("lib.openFolder", { name: f.title })}>
                <span class="thumb" aria-hidden="true" use:seen={() => wantArt(f.art)}>
                  {@render folderSign()}
                  {#if f.art && art.get(f.art)}<img src={art.get(f.art)} alt="" decoding="async" />{/if}
                </span>
                <span class="words">
                  <span class="name">{f.title}</span>
                  {#if artist}<span class="facts-line"><span class="fx">{artist}</span></span>{/if}
                </span>
              </button>
              {#if pinnedHere.has(f.id)}<span class="pinned" role="img" aria-label={t("net.pinnedOne")} title={t("net.pinnedOne")}>{@render pinSign(true, 14)}</span>{/if}
              {@render more(t("lib.folderActions"), (e) => pinMenuFrom(pinOf(f), e))}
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
      {#if pins.length}
        <h2 class="group" id="net-pins">{t("net.pinned")}</h2>
        <ul class="list" aria-labelledby="net-pins">
          {#each pins as p (`${p.server}|${pinFolder(p)}`)}
            {@const online = serverOf(p).online}
            <li class:offline={!online}>
              <button class="open" onclick={() => openPin(p)} use:hold={(x, y) => openPinMenu(p, x, y)} aria-label={t("lib.openFolder", { name: pinTitle(p) })} title={whereOf(p)}>
                <span class="thumb" aria-hidden="true">{@render folderSign()}</span>
                <span class="words">
                  <span class="name">{pinTitle(p)}</span>
                  <span class="facts-line">
                    {#if !online}<span class="badge">{t("net.offline")}</span>{/if}
                    <span class="fx">{whereOf(p)}</span>
                  </span>
                </span>
              </button>
              {@render more(t("lib.folderActions"), (e) => pinMenuFrom(p, e))}
            </li>
          {/each}
        </ul>
        {#if servers.length}<h2 class="group" id="net-servers">{t("net.servers")}</h2>{/if}
      {/if}
      {#if servers.length}
        <ul class="list" aria-label={t(pins.length ? "net.servers" : "nav.network")}>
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
      <!-- (the menu goes last: with it, the server it was opened for) -->
      <button role="menuitem" onclick={() => (signIn(hostOf(s), s.name, openServer, true), (menu = null))}>{t("net.changeSignIn")}</button>
    {/if}
    <button role="menuitem" class="warn" onclick={() => forget(s)}>{t("net.forget")}</button>
  </PopMenu>
{/if}

{#if pinMenu}
  {@const p = pinMenu.pin}
  <PopMenu at={pinMenu.at} label={t("lib.folderActions")} onclose={() => (pinMenu = null)}>
    <div class="menu-head">
      <span class="thumb" aria-hidden="true">{@render folderSign()}</span>
      <span class="words">
        <span class="name">{pinTitle(p)}</span>
        <span class="fx">{whereOf(p)}</span>
      </span>
    </div>
    <button role="menuitem" onclick={() => (togglePin(p), (pinMenu = null))}>{t(isPinned(p) ? "net.unpin" : "net.pin")}</button>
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
  .up,
  .pin {
    flex: none;
    display: grid;
    place-items: center;
    width: 32px;
    height: 32px;
    border-radius: 50%;
    color: var(--mist);
  }
  .up:hover,
  .pin:hover {
    color: var(--porcelain);
    background: var(--slate-700);
  }
  .pin.on,
  .pin.on:hover {
    color: var(--brass);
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
  .group {
    margin: 0 10px 6px;
    font-family: var(--font-display);
    font-size: var(--t-sm);
    font-weight: 600;
    letter-spacing: 0.02em;
    color: var(--mist);
  }
  .pinned {
    flex: none;
    display: grid;
    color: var(--brass);
  }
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
    .pin,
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
