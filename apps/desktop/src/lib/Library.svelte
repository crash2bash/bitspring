<script lang="ts" module>
  import type { LibView } from "./libTabs";

  /** A section whose tab is hidden, open this run (from an album, or the player): the library
   *  comes back to it as long as no tab is picked, and the next launch doesn't. */
  let hiddenOpen = $state<LibView | null>(null);
</script>

<script lang="ts">
  import { onMount, tick, untrack } from "svelte";
  import { api, artistLabel, errorText, coverUrl, entryFromTrack, inTauri, isAndroid, isIOS, longDuration, resolution, UNKNOWN_ARTIST, type Album, type Dynamics, type LibTrack, type QualityReport, type RipResult, type QualityVerdict, type LibraryGoto, type LibraryStatus, type StreamingStatus } from "./api";
  import { collator as makeCollator, i18n, list, num, sentences, t, tn } from "./i18n.svelte";
  import SheetBar from "./SheetBar.svelte";
  import { backCloses, sheet } from "./sheet";
  import AlbumTile from "./AlbumTile.svelte";
  import { framed, onScrollOrResize, rowsInSight } from "./inSight";
  import { liquidPill } from "./liquid";
  import { edgeFade } from "./edgeFade";
  import QualityDialog from "./QualityDialog.svelte";
  import TagEditor from "./TagEditor.svelte";
  import { SUSPECT, verdictLabel } from "./quality";
  import { remember } from "./labels.svelte";
  import AddToPlaylist from "./AddToPlaylist.svelte";
  import { playlistSwipe } from "./picker.svelte";
  import Playlists from "./Playlists.svelte";
  import LibraryFolders from "./LibraryFolders.svelte";
  import { folderLabel, folderName, isInside, parentOf } from "./folderPlace";
  import { filePath, inArchive } from "./paths";
  import { libViewOf, openView, rowTabs } from "./libTabs";
  import { libraryTabs } from "./libraryTabs.svelte";
  import { commonFolder, libraryFolderTree } from "./folderTree";
  import { FOLDER_SORTS, folderSortLabel, folderSortOf } from "./folderSort";
  import type { PlayedFrom } from "./playedFrom";
  import FolderBrowser from "./FolderBrowser.svelte";
  import TrackTable, { type SortKey } from "./TrackTable.svelte";
  import { isSortKey } from "./trackSort";
  import Heart from "./Heart.svelte";
  import { marks, setAlbumFavorite } from "./marks.svelte";

  let {
    currentPath = null,
    playing = false,
    goto = null,
    home = 0,
    streaming = null,
    onplay,
    onshuffle,
    onenqueue,
    ongoto,
  }: {
    currentPath?: string | null;
    /** The current track plays (not paused, not stopped). */
    playing?: boolean;
    streaming?: StreamingStatus | null;
    /** Show this artist, album or folder, or where the queue was started (from a click on the
     *  now-playing track). */
    goto?: LibraryGoto | null;
    /** Goes up when the Library tab is tapped while open: back out of an album, or up to the top. */
    home?: number;
    /** `from`: where in the library it was started (the cover leads back there). `playOn`: a
     *  folder's tracks, which go on into the next folder. */
    onplay: (paths: string[], start: number, from?: PlayedFrom | null, playOn?: boolean) => void;
    /** Play these in a random order. */
    onshuffle: (paths: string[], from?: PlayedFrom | null) => void;
    onenqueue: (paths: string[]) => void;
    /** Request `n` of `goto` has been carried out: the page lets it go, so the library doesn't
     *  carry it out again when it is opened anew. */
    ongoto?: (n: number) => void;
  } = $props();

  type AlbumSort = "artist" | "title" | "year" | "added";

  function load<T>(key: string, fallback: T): T {
    try {
      const v = localStorage.getItem(`lib.${key}`);
      return v === null ? fallback : (JSON.parse(v) as T);
    } catch {
      return fallback;
    }
  }
  function save(key: string, v: unknown) {
    try {
      localStorage.setItem(`lib.${key}`, JSON.stringify(v));
    } catch {}
  }

  let status = $state<LibraryStatus | null>(null);
  let albums = $state<Album[]>([]);
  let tracks = $state<LibTrack[]>([]);
  /** The library's tracks have come at least once (until then the Folders section would be an
   *  empty tree, and its scroll would be put back against nothing). */
  let tracksLoaded = $state(false);
  /** The tab last picked: kept between launches, and while its tab is hidden. */
  let lastTab = $state<LibView | null>(libViewOf(load<unknown>("view", null)));
  /** The section open (see `openView`). */
  let view = $derived(openView(libraryTabs.value, lastTab, hiddenOpen));
  function openSection(v: LibView) {
    if (libraryTabs.value.some((tab) => tab.view === v && tab.shown)) {
      hiddenOpen = null;
      lastTab = v;
    } else hiddenOpen = v;
  }
  let albumSort = $state<AlbumSort>(load("albumSort", "artist"));
  const storedSort = load<unknown>("trackSort", "artist");
  let trackSort = $state<SortKey>(isSortKey(storedSort) ? storedSort : "artist");
  let trackAsc = $state<boolean>(load("trackAsc", true));
  /** The order of a folder's tracks in the Folders section: its files by name, or as the
   *  Tracks list sorts. */
  let folderSort = $state(folderSortOf(load<unknown>("folderSort", "name")));
  let hiResOnly = $state<boolean>(load("hiResOnly", false));
  /** Only what carries the listener's heart: favourite albums in the grids, favourite
   *  tracks in the track list. */
  let favOnly = $state<boolean>(load("favOnly", false));
  let query = $state("");
  let openAlbum = $state<Album | null>(null);
  let artist = $state<string | null>(null);
  let genre = $state<string | null>(null);
  let foldersOpen = $state(false);
  /** The folder open in the Folders section (its path; null: where the section starts). Kept
   *  between visits and launches: the next visit opens where the last one left. */
  let folder = $state<string | null>(load("folder", null));
  /** A playlist to open in the Playlists section (from the playing cover), until that section
   *  takes the request; `n` counts the requests, so the same one asked again is new. */
  let playlistGoto = $state<{ id: string; n: number } | null>(null);
  let playlistAsks = 0;
  let foldersRoot = $state<HTMLElement>();
  let body: HTMLElement;

  $effect(() => {
    if (lastTab) save("view", lastTab);
    save("albumSort", albumSort);
    save("trackSort", trackSort);
    save("trackAsc", trackAsc);
    save("folderSort", folderSort);
    save("hiResOnly", hiResOnly);
    save("favOnly", favOnly);
    save("folder", folder);
  });

  const collator = $derived(makeCollator());
  /** Groups without a name (untagged artist, no genre): always last. */
  const NO_GENRE = "\u0000no-genre";
  const unnamed = (s: string) => s === UNKNOWN_ARTIST || s === NO_GENRE;
  const byArtist = (a: string, b: string) => Number(unnamed(a)) - Number(unnamed(b)) || collator.compare(a, b);
  /** A group name as shown. */
  const groupLabel = (s: string) => (s === NO_GENRE ? t("lib.noGenre") : artistLabel(s));
  const q = $derived(query.trim().toLowerCase());

  // ---- derived data ---------------------------------------------------------------------------
  let addedAt = $derived.by(() => {
    const m = new Map<string, number>();
    for (const t of tracks) m.set(t.albumId, Math.max(m.get(t.albumId) ?? 0, t.mtime));
    return m;
  });

  /** How many favourite tracks each album has (only albums that have any). */
  let favTracksIn = $derived.by(() => {
    const m = new Map<string, number>();
    for (const t of tracks) if (marks.fav(t.path)) m.set(t.albumId, (m.get(t.albumId) ?? 0) + 1);
    return m;
  });
  /** Under the heart filter an album shows for its own heart or for a heart on any of its
   *  tracks: whoever marked a track looks for it under "favourites" wherever they are. */
  const favAlbum = (a: Album) => marks.album(a.id) || favTracksIn.has(a.id);

  let visibleAlbums = $derived.by(() => {
    let list = albums.filter((a) => (!hiResOnly || a.hiRes) && (!favOnly || favAlbum(a)));
    if (q) list = list.filter((a) => `${a.title} ${artistLabel(a.artist)} ${a.genre ?? ""} ${a.year ?? ""}`.toLowerCase().includes(q));
    const by: Record<AlbumSort, (a: Album, b: Album) => number> = {
      artist: (a, b) => byArtist(a.artist, b.artist) || collator.compare(a.year ?? "", b.year ?? ""),
      title: (a, b) => collator.compare(a.title, b.title),
      year: (a, b) => collator.compare(b.year ?? "", a.year ?? ""),
      added: (a, b) => (addedAt.get(b.id) ?? 0) - (addedAt.get(a.id) ?? 0),
    };
    return [...list].sort(by[albumSort]);
  });

  /** The track list as its table sorts it: the order "Shuffle" comes back to when switched off. */
  let shownTracks = $state<LibTrack[]>([]);
  let visibleTracks = $derived.by(() => {
    let list = tracks.filter((t) => (!hiResOnly || t.hiRes) && (!favOnly || marks.fav(t.path)));
    if (q) list = list.filter((t) => `${t.title} ${t.artist ?? ""} ${t.album ?? ""}`.toLowerCase().includes(q));
    return list;
  });

  // ---- the Folders section ---------------------------------------------------------------------
  /** Albums with a cover to show: a folder's stands for it, a track row shows its album's. */
  let covered = $derived(new Set(albums.filter((a) => a.hasCover).map((a) => a.id)));
  const trackCover = (tr: LibTrack) => (covered.has(tr.albumId) ? coverUrl(tr.albumId, true) : null);
  /** The library folders as one value: the status is asked for again every few seconds, and the
   *  tree is worked out anew only when they change. */
  let libraryFolders = $derived(status ? JSON.stringify(status.folders) : null);
  /** The tree, while the section is open: the library's tracks under its folders, less what the
   *  hi-res and heart filters leave out (a folder with nothing left goes). */
  let folderTree = $derived.by(() => {
    if (view !== "folders" || libraryFolders === null) return null;
    return libraryFolderTree(tracks, JSON.parse(libraryFolders) as string[], hiResOnly, favOnly ? marks.fav : null, collator.compare, (id) => covered.has(id));
  });
  /** The folder shown: the one kept, if it is still there, else the nearest one above it. */
  let folderNode = $derived(folderTree?.nearest(folder) ?? null);
  /** A search's finds in the open folder and below. */
  let folderFound = $derived(folderTree && q ? folderTree.search(folderNode, q) : null);

  function openFolder(path: string | null) {
    query = "";
    folder = path;
  }
  /** Back and Backspace climb a level, until where the section starts. */
  function folderBack(): boolean {
    if (!folderTree || !folderNode || folderNode === folderTree.start) return false;
    openFolder(folderTree.up(folderNode)?.path ?? null);
    return true;
  }
  // Android's Back climbs a level, as Up does (a new entry for each level).
  let upKey = $derived(view === "folders" && !openAlbum && folderTree && folderNode && folderNode !== folderTree.start ? folderNode.path : null);
  $effect(() => {
    if (upKey !== null) return backCloses(() => folderBack());
  });
  function onKey(e: KeyboardEvent) {
    if (e.key !== "Backspace" || e.defaultPrevented || e.metaKey || e.ctrlKey || e.altKey || view !== "folders" || openAlbum) return;
    const el = e.target instanceof Element ? e.target : null;
    if (el?.closest("input, textarea, select, [contenteditable], [role=dialog], [role=menu]")) return;
    if (folderBack()) e.preventDefault();
  }

  /** Where each folder's list was scrolled, by path: "Up" lands where the folder below was, and
   *  a later visit (or launch) where the last one left. */
  const folderScroll: Record<string, number> = load("folderScroll", {});
  let scrollKey = $derived(view === "folders" && !openAlbum && !q && folderTree && tracksLoaded ? (folderNode?.path ?? "") : null);
  let scrollSave: ReturnType<typeof setTimeout> | undefined;
  function onBodyScroll() {
    if (scrollKey === null || !body) return;
    const key = scrollKey;
    delete folderScroll[key];
    folderScroll[key] = body.scrollTop;
    clearTimeout(scrollSave);
    scrollSave = setTimeout(() => {
      // (The folders looked at last: a library's worth of paths isn't kept for ever.)
      const keys = Object.keys(folderScroll);
      for (const k of keys.slice(0, Math.max(0, keys.length - 200))) delete folderScroll[k];
      save("folderScroll", folderScroll);
    }, 400);
  }
  $effect(() => {
    const key = scrollKey;
    if (key === null) return;
    untrack(() => tick().then(() => body?.scrollTo({ top: folderScroll[key] ?? 0 })));
  });

  async function skipFolder(path: string) {
    status = await api.librarySkipFolder(path);
    // Out of a folder now gone from the list.
    if (folder && isInside(folder, path)) folder = parentOf(path);
  }

  function groupBy(key: (a: Album) => string | null) {
    const m = new Map<string, Album[]>();
    for (const a of visibleAlbums) {
      const k = key(a);
      if (k) m.set(k, [...(m.get(k) ?? []), a]);
    }
    return [...m.entries()].sort((x, y) => byArtist(x[0], y[0]));
  }
  let artists = $derived(groupBy((a) => a.artist));
  let genres = $derived(groupBy((a) => a.genre ?? NO_GENRE));

  let shelf = $derived(
    view === "artists" && artist
      ? (artists.find(([n]) => n === artist)?.[1] ?? [])
      : view === "genres" && genre
        ? (genres.find(([n]) => n === genre)?.[1] ?? [])
        : visibleAlbums,
  );

  // ---- a long shelf is drawn through a window (see inSight.ts) ----------------------------------
  // Only the rows of tiles in sight are drawn, with a few more on either side; an empty
  // stretch above and one below hold the height of the rest. What was learnt of the grid's
  // layout is kept while an album is open, so "Back" finds the shelf as tall as it was and
  // can scroll to where it stood.
  const SHELF_WINDOW_FROM = 150;
  /** Rows of tiles drawn beyond each edge of the screen, and the step the window moves by. */
  const SHELF_MARGIN = 6;
  const SHELF_STEP = 2;
  let gridEl = $state<HTMLElement>();
  /** The grid as it is laid out: tiles to a row, from one row's top to the next (0 until a
   *  shelf has been drawn and looked at), and the gap between rows. */
  let across = $state(1);
  let pitch = $state(0);
  let rowGap = $state(0);
  let shelfSpan = $state({ from: 0, to: 2 * SHELF_MARGIN });
  let shelfWindowed = $derived(shelf.length > SHELF_WINDOW_FROM);
  let shelfRows = $derived(Math.ceil(shelf.length / across));
  let rowFrom = $derived(shelfWindowed && pitch ? Math.max(0, Math.min(shelfSpan.from, shelfRows - SHELF_STEP)) : 0);
  let rowTo = $derived(shelfWindowed && pitch ? Math.min(Math.max(shelfSpan.to, rowFrom + SHELF_STEP), shelfRows) : shelfRows);
  let shelfDrawn = $derived(
    // (Not looked at yet: a first screenful, to see how the grid lays its tiles out.)
    !shelfWindowed ? shelf : pitch ? shelf.slice(rowFrom * across, rowTo * across) : shelf.slice(0, SHELF_WINDOW_FROM / 2),
  );

  /** See how the grid is laid out now, and move the window to the rows that are on screen. */
  function placeShelf() {
    if (!gridEl || !shelfWindowed) return;
    const tiles = gridEl.querySelectorAll<HTMLElement>(":scope > .tile");
    const style = getComputedStyle(gridEl);
    // (The columns as the browser worked them out: one width for each.)
    const columns = style.gridTemplateColumns.split(" ").length;
    const gap = parseFloat(style.rowGap) || 0;
    const first = tiles[0]?.getBoundingClientRect();
    if (!first?.height) return;
    // Over all the rows drawn where there are several: a row's own height can be a hair off.
    const rowsApart = Math.floor((tiles.length - 1) / columns);
    const apart = rowsApart ? (tiles[tiles.length - 1].getBoundingClientRect().top - first.top) / rowsApart : first.height + gap;
    if (columns !== across) across = columns;
    if (gap !== rowGap) rowGap = gap;
    if (Math.abs(apart - pitch) > 0.01) pitch = apart;
    const now = rowsInSight(gridEl.getBoundingClientRect().top, apart, SHELF_MARGIN, SHELF_STEP);
    if (now.from !== shelfSpan.from || now.to !== shelfSpan.to) shelfSpan = now;
  }
  const placeShelfSoon = framed(placeShelf);

  $effect(() => {
    if (!gridEl || !shelfWindowed) return;
    const stop = onScrollOrResize(placeShelfSoon);
    // The grid can change width with the window staying as it is (the list of artists beside it).
    const sized = new ResizeObserver(placeShelfSoon);
    sized.observe(gridEl);
    return () => {
      stop();
      sized.disconnect();
      placeShelfSoon.cancel();
    };
  });

  // The shelf changed (searched, sorted, another artist) or was drawn anew: look again.
  $effect(() => {
    void shelfDrawn;
    if (gridEl && shelfWindowed) placeShelfSoon();
  });

  /** What the counter says: the list as it is shown, so a filter or a search is seen to work
   *  (playlists are not the library's own list: there it stays the library's size). */
  let shownCount = $derived(
    view === "tracks"
      ? tn("lib.nTracks", visibleTracks.length)
      : view === "folders"
        ? folderCount()
        : view === "playlists"
          ? tn("lib.nAlbums", status?.albums ?? 0)
          : tn("lib.nAlbums", shelf.length),
  );
  /** The folders of the level shown; in a folder of files only, its tracks. A search's finds:
   *  the tracks found, or the folders when only folders were. */
  function folderCount(): string {
    if (!folderTree) return "";
    if (folderFound) return folderFound.tracks.length || !folderFound.folders.length ? tn("lib.nTracks", folderFound.tracks.length) : tn("lib.nFolders", folderFound.folders.length);
    if (!folderNode) return tn("lib.nFolders", folderTree.roots.length);
    return folderNode.folders.length ? tn("lib.nFolders", folderNode.folders.length) : tn("lib.nTracks", folderNode.tracks.length);
  }

  let currentAlbumId = $derived(tracks.find((t) => t.path === currentPath)?.albumId ?? null);
  let albumTracks = $derived(openAlbum ? openAlbum.tracks.map((i) => tracks[i]).filter(Boolean) : []);
  /** The folder all of the open album's files are in (a library folder itself too): "Show in Folders". */
  const albumPlace = $derived(albumTracks.length ? commonFolder(albumTracks.map((tr) => tr.path)) : null);
  function showInFolders() {
    const place = albumPlace;
    if (!place) return;
    query = "";
    // The folder in sight: no filter that would leave none of its tracks.
    if (!albumTracks.some((tr) => (!hiResOnly || tr.hiRes) && (!favOnly || marks.fav(tr.path)))) {
      hiResOnly = false;
      favOnly = false;
    }
    openSection("folders");
    folder = place;
    openAlbum = null;
  }

  // ---- quality check --------------------------------------------------------------------------
  let quality = $state<Record<string, QualityReport>>({});
  let checking = $state<{ album: string; done: number; total: number } | null>(null);
  let qualityError = $state<string | null>(null);
  let shownQuality = $state<LibTrack | null>(null);
  let editingTags = $state(false);
  // After a tag edit the album may get a new id (a new title or artist): follow its tracks.
  let followPath: string | null = null;
  /** The folder all of the open album's files are in, when it is one that can be skipped:
   *  inside a library folder, not one itself (those are handled in the folders panel). */
  const albumFolder = $derived.by(() => {
    if (!albumTracks.length || !status) return null;
    let common = parentOf(albumTracks[0].path);
    for (const tr of albumTracks) {
      while (!isInside(tr.path, common) && parentOf(common) !== common) common = parentOf(common);
    }
    const inLibrary = status.folders.some((f) => f !== common && isInside(common, f));
    return inLibrary && !status.folders.includes(common) ? common : null;
  });
  /** Android: the open album is one long file in a folder whose CUE sheets Android hides: most
   *  likely a CD ripped to one file whose sheet we can't see. The library folder to ask for. */
  const sheetFolder = $derived.by(() => {
    if (!isAndroid || albumTracks.length !== 1 || albumTracks[0].duration < 20 * 60 || !status?.hidden) return null;
    const path = albumTracks[0].path;
    return status.hidden.filter((f) => isInside(path, f)).sort((a, b) => a.length - b.length)[0] ?? null;
  });
  let sheetError = $state("");
  async function allowSheets() {
    if (!sheetFolder) return;
    sheetError = "";
    try {
      status = (await api.libraryAllowFolder(sheetFolder)) ?? status;
    } catch (e) {
      sheetError = errorText(e);
    }
  }
  /** "Don't show this folder" was pressed and waits for a yes. */
  let hiding = $state(false);
  async function hideFolder() {
    if (!albumFolder) return;
    status = await api.librarySkipFolder(albumFolder);
    hiding = false;
    await leaveAlbum();
  }

  // ---- dynamics (DR, loudness range): measured with the quality check and with levelling ------
  let dynamics = $state<Record<string, Dynamics>>({});
  let albumDynamics = $state<Record<string, Dynamics>>({});
  let dynamicsRev: number | null = null;
  async function loadDynamics() {
    try {
      const d = await api.dynamics(dynamicsRev);
      dynamicsRev = d.rev;
      if (d.tracks) [dynamics, albumDynamics] = [d.tracks, d.albums ?? {}];
    } catch {
      // (An older backend, or the mock without it: the column simply stays away.)
    }
  }
  /** The open album's figures as one line: "DR 9, loudness range 7 LU". */
  let openDynamics = $derived.by(() => {
    const d = openAlbum && albumDynamics[openAlbum.id];
    if (!d) return "";
    return list([d.dr != null && t("dyn.dr", { n: num(Math.round(d.dr)) }), d.lra != null && t("dyn.lra", { n: num(Math.round(d.lra)) })]);
  });
  let anyDynamics = $derived(visibleTracks.some((tr) => dynamics[tr.path]?.dr != null));

  let albumQuality = $derived(albumTracks.map((tr) => quality[tr.path]).filter(Boolean));
  // (An album checked before the dynamics were measured still owes those.)
  let albumChecked = $derived(albumTracks.length > 0 && albumQuality.length === albumTracks.length && albumTracks.every((tr) => dynamics[tr.path]));
  /** "Upsampled (11), Genuine (1)": the album's verdicts, most common first. */
  let qualitySummary = $derived.by(() => {
    const counts = new Map<QualityVerdict, number>();
    for (const r of albumQuality) counts.set(r.verdict.kind, (counts.get(r.verdict.kind) ?? 0) + 1);
    return [...counts].sort((a, b) => b[1] - a[1]).map(([k, n]) => (counts.size > 1 ? `${verdictLabel(k)} (${num(n)})` : verdictLabel(k)));
  });

  // Results from earlier checks show as soon as the album opens.
  $effect(() => {
    const paths = albumTracks.map((tr) => tr.path).filter((p) => !quality[p]);
    if (!paths.length) return;
    api.qualityCached(paths).then((rs) => rs.forEach((r, i) => r && (quality[paths[i]] = r)));
  });

  async function checkQuality() {
    const album = openAlbum;
    if (!album || checking) return;
    const todo = albumTracks.filter((tr) => !quality[tr.path] || !dynamics[tr.path]);
    checking = { album: album.id, done: 0, total: todo.length };
    qualityError = null;
    // A few at once: each decodes a whole file, and the disk may be slow.
    let next = 0;
    const worker = async () => {
      while (next < todo.length) {
        const tr = todo[next++];
        try {
          quality[tr.path] = await api.qualityCheck(tr.path);
        } catch (e) {
          qualityError = t("q.error", { name: tr.title, error: errorText(e) });
        }
        if (checking) checking.done++;
      }
    };
    await Promise.all([worker(), worker(), worker()]);
    await loadDynamics();
    checking = null;
  }

  // ---- rip check: a CD rip against other people's rips of the same disc ------------------------
  let rips = $state<Record<string, RipResult>>({});
  let ripping = $state<{ album: string; done: number; total: number } | null>(null);
  let ripError = $state<string | null>(null);
  /** "Verify the rip" was pressed and waits for a yes: it is the one thing here that goes online. */
  let ripAsking = $state(false);
  /** What a CD holds: 16 bits, 44.1 kHz, stereo, and not a lossy copy of it. */
  let ripFit = $derived(albumTracks.length > 0 && albumTracks.every((tr) => tr.lossless && tr.bits === 16 && tr.sampleRate === 44_100 && tr.channels === 2));
  let rip = $derived(openAlbum ? (rips[openAlbum.id] ?? null) : null);
  /** Nothing known yet — or the database didn't have the disc, and may by now. */
  let ripOffer = $derived(ripFit && (!rip || (rip.kind === "checked" && rip.status === "unknown")));
  $effect(() => {
    const album = openAlbum;
    if (!album || !ripFit || rips[album.id]) return;
    const paths = albumTracks.map((tr) => tr.path);
    api.ripCached(paths).then((r) => r && (rips[album.id] = r)).catch(() => {});
  });

  async function checkRip() {
    const album = openAlbum;
    if (!album || ripping) return;
    ripAsking = false;
    ripError = null;
    const paths = albumTracks.map((tr) => tr.path);
    ripping = { album: album.id, done: 0, total: paths.length };
    const watch = setInterval(async () => {
      const p = await api.ripProgress().catch(() => null);
      if (p && ripping) [ripping.done, ripping.total] = p;
    }, 400);
    try {
      rips[album.id] = await api.ripCheck(paths);
    } catch (e) {
      ripError = t("rip.error", { error: errorText(e) });
    }
    clearInterval(watch);
    ripping = null;
  }

  /** The verdict in a sentence. */
  let ripText = $derived.by(() => {
    if (!rip) return "";
    if (rip.kind === "unfit") return t(`rip.unfit.${rip.why}`);
    switch (rip.status) {
      case "verified":
        return sentences([tn("rip.verified", rip.matching), rip.offset !== 0 && t("rip.pressing", { n: num(Math.abs(rip.offset)) })]);
      case "partly": {
        const bad = rip.tracks.flatMap((ok, i) => (ok === false ? [num(albumTracks[i]?.trackNumber ?? i + 1)] : []));
        return tn("rip.partly", bad.length, { tracks: list(bad) });
      }
      case "different":
        return tn("rip.different", rip.known);
      case "unknown":
        return t("rip.unknown");
    }
  });
  let ripBad = $derived(rip?.kind === "checked" && (rip.status === "partly" || rip.status === "different"));
  let showRip = $derived(!!ripText && !ripping);
  let showQuality = $derived(albumQuality.length > 0 && !checking);
  /** Anything for the strip under the album's head. */
  let fileFacts = $derived(ripAsking || !!ripError || !!qualityError || showRip || showQuality || !!openDynamics || !!albumFolder || !!albumPlace);
  /** Tracks the database's rips disagree with. */
  const ripMiss = (i: number) => rip?.kind === "checked" && rip.status === "partly" && rip.tracks[i] === false;

  // ---- data loading ---------------------------------------------------------------------------
  let revision = -1;
  let ticks = 0;
  async function refresh() {
    status = await api.libraryStatus();
    // What was measured meanwhile (a background analysis stores a track every moment or so:
    // looked at every few seconds while a scan runs, else at every turn; only fetched when
    // something changed).
    if (!status.scanning || ticks++ % 4 === 0) loadDynamics();
    if (status.revision !== revision) {
      revision = status.revision;
      // (Albums may have regrouped: their figures are worked out again.)
      dynamicsRev = null;
      [albums, tracks] = await Promise.all([api.libraryAlbums(), api.libraryTracks()]);
      tracksLoaded = true;
      // The queue names tracks by their files; a CUE track's file is its whole album.
      remember(tracks.filter((t) => t.path.includes("#cue:")));
      if (openAlbum) {
        const i = followPath ? tracks.findIndex((tr) => tr.path === followPath) : -1;
        openAlbum = albums.find((a) => a.id === openAlbum!.id) ?? (i >= 0 ? (albums.find((a) => a.tracks.includes(i)) ?? null) : null);
        followPath = null;
      }
    }
  }

  // Asked for every second while a scan runs (its progress shows), else every ten seconds: a
  // scan starting or ending and new measurements arrive in between as a "library" event.
  // Asking every second at rest kept the web view busy for nothing (issue 48).
  const REFRESH_SCANNING = 1000;
  const REFRESH_IDLE = 10_000;
  onMount(() => {
    let timer: ReturnType<typeof setTimeout> | undefined;
    let busy = false;
    let again = false;
    let gone = false;
    let unlisten: (() => void) | undefined;
    const turn = async () => {
      clearTimeout(timer);
      if (busy) {
        again = true;
        return;
      }
      busy = true;
      try {
        await refresh();
      } catch {
        // (Asked again at the next turn.)
      } finally {
        busy = false;
      }
      if (gone) return;
      if (again) {
        again = false;
        turn();
      } else timer = setTimeout(turn, status?.scanning ? REFRESH_SCANNING : REFRESH_IDLE);
    };
    turn();
    if (inTauri)
      import("@tauri-apps/api/event").then(async ({ listen }) => {
        const stop = await listen("library", () => turn());
        if (gone) stop();
        else unlisten = stop;
      });
    return () => {
      gone = true;
      clearTimeout(timer);
      unlisten?.();
    };
  });

  // ---- "go to artist / album" ----------------------------------------------------------------
  let applied = 0;
  $effect(() => {
    const g = goto;
    if (!g || g.n === applied) return;
    // The track list or a playlist needs nothing of the library's tracks (a playlist may hold
    // streams only); the rest waits until the library has loaded (it may have only just been
    // mounted).
    const now = g.kind === "tracks" || g.kind === "playlist";
    if (!now && (!status || (status.folders.length > 0 && tracks.length === 0))) return;
    applied = g.n;
    untrack(() => {
      show(g);
      ongoto?.(g.n);
    });
  });

  const same = (a: string | null | undefined, b: string | null | undefined) =>
    !!a && !!b && a.localeCompare(b, i18n.locale.tag, { sensitivity: "base" }) === 0;

  /** Where the album grid was scrolled when an album opened: "Back" returns there. */
  let gridScroll = 0;
  async function enterAlbum(a: Album) {
    gridScroll = body?.scrollTop ?? 0;
    openAlbum = a;
    hiding = false;
    await tick();
    body?.scrollTo({ top: 0 });
  }
  async function leaveAlbum() {
    openAlbum = null;
    await tick();
    body?.scrollTo({ top: gridScroll });
  }
  let homeSeen = untrack(() => home);
  $effect(() => {
    if (home === homeSeen) return;
    homeSeen = home;
    untrack(() => {
      if (openAlbum) leaveAlbum();
      // (The Folders section: back where it starts.)
      else if (view === "folders" && folderTree && folderNode !== folderTree.start) openFolder(null);
      else body?.scrollTo({ top: 0, behavior: "smooth" });
    });
  });
  // Android Back leaves the album page, as its Back button does.
  const albumOpen = $derived(openAlbum !== null);
  $effect(() => {
    if (albumOpen) return backCloses(() => leaveAlbum());
  });

  function show(g: LibraryGoto) {
    // Where the queue was started: the track list, a playlist.
    if (g.kind === "tracks") {
      openAlbum = null;
      openSection("tracks");
      return;
    }
    if (g.kind === "playlist") {
      openAlbum = null;
      openSection("playlists");
      if (g.playlist) playlistGoto = { id: g.playlist, n: ++playlistAsks };
      return;
    }
    query = "";
    // The playing file's own library entry knows its album; a file played from outside the
    // library falls back to matching by name.
    const t = tracks.find((x) => x.path === g.path);
    // The folder its file is in, in the Folders section (not in the library: its album, if any).
    if (g.kind === "folder" && t) {
      if (!t.hiRes) hiResOnly = false;
      if (!marks.fav(t.path)) favOnly = false;
      openAlbum = null;
      openSection("folders");
      folder = parentOf(filePath(t.path));
      return;
    }
    const album =
      (t && albums.find((a) => a.id === t.albumId)) ??
      albums.find((a) => same(a.title, g.album) && (!g.artist || same(a.artist, g.artist))) ??
      null;
    if (album && !album.hiRes) hiResOnly = false;
    if (album && !favAlbum(album)) favOnly = false;
    if (g.kind === "album" || g.kind === "folder") {
      if (album) {
        openAlbum = album;
      } else if (g.album) {
        // Not in the library: search for it instead.
        openAlbum = null;
        openSection("albums");
        query = g.album;
      }
    } else {
      openAlbum = null;
      const name = album?.artist ?? albums.find((a) => same(a.artist, g.artist))?.artist;
      if (name) {
        openSection("artists");
        artist = name;
      } else if (g.artist) {
        openSection("albums");
        query = g.artist;
      }
    }
    body?.scrollTo({ top: 0 });
  }

  /** iPhone: copy files from the Files app into the app's music folder (the library). */
  async function importFiles() {
    if (!inTauri) return;
    const { open } = await import("@tauri-apps/plugin-dialog");
    const picked = await open({ multiple: true });
    if (!picked) return;
    await api.importFiles(Array.isArray(picked) ? picked : [picked]);
    status = await api.libraryStatus();
  }

  async function addFolder() {
    if (!inTauri) {
      status = await api.libraryAddFolder("/Volumes/Music");
      return;
    }
    const { open } = await import("@tauri-apps/plugin-dialog");
    const picked = await open({ directory: true, multiple: false, title: t("dialog.musicFolder") });
    if (typeof picked === "string") status = await api.libraryAddFolder(picked);
  }

  let pickError = $state("");
  /** Android: the system's folder picker. */
  async function pickFolder() {
    pickError = "";
    try {
      status = (await api.libraryPickFolder()) ?? status;
    } catch (e) {
      pickError = errorText(e);
    }
  }

  function playAlbum(a: Album, start = 0) {
    onplay(a.tracks.map((i) => tracks[i].path), start, { kind: "album", value: a.id });
  }

  function onWindowClick(e: MouseEvent) {
    if (foldersOpen && foldersRoot && !e.composedPath().includes(foldersRoot)) foldersOpen = false;
  }

  /** The tabs in the listener's order, a hidden one only while its section is open. */
  const row = $derived(rowTabs(libraryTabs.value, view));
  // (With "Favourites" on and nothing marked yet, say where the heart is.)
  const nothing = $derived(
    q ? t("lib.nothingFor", { q: query.trim() }) : favOnly ? t(view === "tracks" || view === "folders" ? "fav.noTracks" : "fav.noAlbums") : t("lib.nothing"),
  );

  /** A scan's progress: "Scanning 12 of 340", or while the files are still being looked for
   *  (total 0), how many have been found so far: "1,200 files found". */
  function scanText([done, total]: [number, number]): string {
    return total > 0
      ? t("lib.scanning", { done: num(done), total: num(total) })
      : tn("lib.looking", done);
  }
</script>

<svelte:window onclick={onWindowClick} onkeydown={onKey} />

<section class="library" aria-label={t("lib.label")}>
  <!-- An open album has its own Back button; the tabs, search and filters belong to the lists. -->
  {#if !openAlbum}
  <div class="toolbar">
    <div class="seg" role="tablist" aria-label={t("lib.section")} use:liquidPill={view} use:edgeFade>
      {#each row as v (v)}
        <button role="tab" aria-selected={view === v} class:sel={view === v} onclick={() => (openSection(v), (openAlbum = null))}>{t(`lib.${v}`)}</button>
      {/each}
    </div>

    <input class="search" type="search" placeholder={t(view === "folders" ? "lib.searchFolders" : "lib.search")} bind:value={query} aria-label={t("lib.searchLabel")} />

    {#if view !== "tracks" && view !== "playlists" && view !== "folders"}
      <label class="sort">
        <select bind:value={albumSort} aria-label={t("lib.sortLabel")}>
          {#each ["artist", "title", "year", "added"] as k (k)}
            <option value={k}>{t(`lib.sort.${k}`)}</option>
          {/each}
        </select>
      </label>
    {:else if view === "folders"}
      <!-- the order of a folder's own tracks (the folders stay in name order) -->
      <label class="sort">
        <select bind:value={folderSort} aria-label={t("lib.trackSortLabel")} title={t("lib.trackSortLabel")}>
          {#each FOLDER_SORTS as k (k)}
            <option value={k}>{t(folderSortLabel(k))}</option>
          {/each}
        </select>
      </label>
    {/if}

    {#if view === "tracks"}
      <!-- everything listed: the whole library, or what the search and the filter leave of it -->
      <button class="shuffle-all" onclick={() => onshuffle(shownTracks.map((t) => t.path), { kind: "tracks", value: "" })} disabled={!visibleTracks.length}>{t("common.shuffle")}</button>
    {/if}

    {#if view !== "playlists"}
      <label class="hires" class:on={hiResOnly}>
        <input type="checkbox" bind:checked={hiResOnly} />
        <span class="box" aria-hidden="true"></span>
        {t("lib.hiresOnly")}
      </label>
      <!-- the same kind of switch, as small as its mark: the heart it filters by -->
      <label class="hires fav-only" class:on={favOnly} title={t("fav.only")}>
        <input type="checkbox" bind:checked={favOnly} aria-label={t("fav.only")} />
        <Heart on={favOnly} size={17} />
      </label>
    {/if}

    <div class="folders" bind:this={foldersRoot}>
      <button
        class="folders-btn"
        onclick={() => (foldersOpen = !foldersOpen)}
        aria-expanded={foldersOpen}
        title={status ? t("lib.foldersTip", { tracks: tn("lib.nTracks", status.tracks), folders: tn("lib.inFolders", status.folders.length) }) : ""}
      >
        {#if status?.scanning}
          {scanText(status.scanning)}
        {:else if status}
          {shownCount}
        {/if}
      </button>
      {#if foldersOpen && status}
        <div class="folders-panel sheet" role="dialog" aria-label={t("lib.foldersDialog")} use:sheet={() => (foldersOpen = false)}>
          <SheetBar title={t("lib.foldersDialog")} onclose={() => (foldersOpen = false)} />
          <LibraryFolders bind:status onadd={addFolder} onimport={importFiles} />
        </div>
      {/if}
    </div>
  </div>
  {/if}

  <div class="body" bind:this={body} onscroll={onBodyScroll}>
    {#if view === "playlists" && !openAlbum}
      <Playlists {tracks} {currentPath} {query} {streaming} open={playlistGoto} onopened={() => (playlistGoto = null)} {onplay} {onshuffle} {onenqueue} />
    {:else if isAndroid && status && status.tracks === 0 && !status.scanning}
      <div class="empty">
        <p class="empty-title">{t("lib.empty")}</p>
        <p>{t("lib.emptyAndroid")}</p>
        <div class="empty-actions">
          <button class="primary" onclick={async () => (status = await api.libraryRescan())}>{t("common.rescan")}</button>
          <button class="ghost" onclick={pickFolder}>{t("lib.addFolder")}</button>
        </div>
        {#if pickError}
          <p class="empty-error" role="alert">{pickError}</p>
        {/if}
      </div>
    {:else if isIOS && status && status.tracks === 0 && !status.scanning}
      <div class="empty">
        <p class="empty-title">{t("lib.empty")}</p>
        <p>{t("lib.emptyIos")}</p>
        <button class="primary" onclick={importFiles}>{t("common.addFiles")}</button>
      </div>
    {:else if status && status.folders.length === 0}
      <div class="empty">
        <p class="empty-title">{t("lib.empty")}</p>
        <p>{t("lib.emptyDesktop")}</p>
        <button class="primary" onclick={addFolder}>{t("lib.chooseFolder")}</button>
      </div>
    {:else if openAlbum}
      <div class="album">
        <button class="back" onclick={leaveAlbum}>
          <svg width="8" height="12" viewBox="0 0 8 12" aria-hidden="true"><path d="M7 1L2 6l5 5" fill="none" stroke="currentColor" stroke-width="1.6" /></svg>
          {t("lib.back")}
        </button>
        <div class="album-head">
          <div class="album-art">
            {#if openAlbum.hasCover}
              <img src={coverUrl(openAlbum.id)} alt={t("common.cover", { album: openAlbum.title })} />
            {:else}
              <span class="initial" aria-hidden="true">{openAlbum.title.slice(0, 1)}</span>
            {/if}
          </div>
          <div class="album-info">
            <div class="album-title">
              <h2>{openAlbum.title}</h2>
              <button
                class="album-heart"
                class:on={marks.album(openAlbum.id)}
                aria-pressed={marks.album(openAlbum.id)}
                aria-label={t(marks.album(openAlbum.id) ? "fav.removeAlbum" : "fav.addAlbum")}
                title={t(marks.album(openAlbum.id) ? "fav.removeAlbum" : "fav.addAlbum")}
                onclick={() => setAlbumFavorite(openAlbum!.id, !marks.album(openAlbum!.id))}
              >
                {#key openAlbum.id}<Heart on={marks.album(openAlbum.id)} size={24} beats />{/key}
              </button>
            </div>
            <button class="artist-link" onclick={() => ((artist = openAlbum!.artist), openSection("artists"), (openAlbum = null))}>{artistLabel(openAlbum.artist)}</button>
            <p class="facts">
              {list([openAlbum.year, openAlbum.genre, tn("lib.nTracks", openAlbum.trackCount), longDuration(openAlbum.duration)])}
            </p>
            <p class="facts fmt" class:hi={openAlbum.hiRes}>
              {list([
                openAlbum.format,
                !!openAlbum.maxBits && `${resolution(openAlbum.maxBits, openAlbum.maxRate)}${openAlbum.maxBits === 1 ? "" : ` ${t("unit.khz")}`}`,
                openAlbum.hiRes && "hi-res",
              ])}
            </p>
          </div>
          <div class="album-actions">
            <button class="primary" onclick={() => playAlbum(openAlbum!)}>{t("common.play")}</button>
            <button class="ghost" onclick={() => onshuffle(openAlbum!.tracks.map((i) => tracks[i].path), { kind: "album", value: openAlbum!.id })}>{t("common.shuffle")}</button>
            <button class="ghost" onclick={() => onenqueue(openAlbum!.tracks.map((i) => tracks[i].path))}>{t("lib.enqueue")}</button>
            <AddToPlaylist entries={() => albumTracks.map(entryFromTrack)} />
            <!-- (nothing is written into an archive: an album in one has no tags to edit) -->
            {#if !isIOS && !isAndroid && albumTracks.some((tr) => tr.tagsEditable || !inArchive(tr.path))}
              <button class="ghost" onclick={() => (editingTags = true)}>{t("tags.edit")}</button>
            {/if}
            {#if !albumChecked}
              <button class="ghost" onclick={checkQuality} disabled={!!checking}>
                {checking?.album === openAlbum.id ? t("q.checking", { done: num(checking.done), total: num(checking.total) }) : t("q.check")}
              </button>
            {/if}
            {#if ripOffer}
              <button class="ghost" onclick={() => (ripAsking = true)} disabled={!!ripping || ripAsking}>
                {ripping?.album === openAlbum.id ? t("rip.reading", { done: num(ripping.done), total: num(ripping.total) }) : t("rip.check")}
              </button>
            {/if}
          </div>
        </div>
        {#if fileFacts}
          <!-- What the player found out about the files, apart from what the album is. -->
          <div class="album-files">
            {#if ripAsking}
              <p class="facts rip-ask">
                <span>{t("rip.ask")}</span>
                <span class="folder-answer">
                  <button class="quiet-link" onclick={checkRip}>{t("rip.go")}</button>
                  <button class="quiet-link" onclick={() => (ripAsking = false)}>{t("pl.cancel")}</button>
                </span>
              </p>
            {/if}
            {#if ripError}<p class="facts q-err">{ripError}</p>{/if}
            {#if qualityError}<p class="facts q-err">{qualityError}</p>{/if}
            {#if showRip || showQuality || openDynamics}
              <dl class="file-facts">
                {#if showRip}
                  <div class:q-err={ripBad}>
                    <dt>{t("rip.label")}</dt>
                    <dd>{ripText}</dd>
                  </div>
                {/if}
                {#if showQuality}
                  <div>
                    <dt>{t("q.summary")}</dt>
                    <dd>{list(qualitySummary)}</dd>
                  </div>
                {/if}
                {#if openDynamics}
                  <div title={t("dyn.help")}>
                    <dt>{t("dyn.label")}</dt>
                    <dd>{openDynamics}</dd>
                  </div>
                {/if}
              </dl>
            {/if}
            {#if albumFolder}
              <p class="facts folder">
                {#if hiding}
                  <span>{t("lib.hideFolderAsk", { name: folderName(albumFolder) })}</span>
                  <span class="folder-answer">
                    <button class="quiet-link" onclick={hideFolder}>{t("lib.skip")}</button>
                    <button class="quiet-link" onclick={() => (hiding = false)}>{t("pl.cancel")}</button>
                  </span>
                {:else}
                  <span class="folder-path" title={albumFolder}>{folderLabel(albumFolder)}</span>
                  <button class="quiet-link" onclick={showInFolders}>{t("lib.showInFolders")}</button>
                  <button class="quiet-link" onclick={() => (hiding = true)}>{t("lib.hideFolder")}</button>
                {/if}
              </p>
            {:else if albumPlace}
              <!-- (A library folder itself: it is removed in the folders panel, not skipped.) -->
              <p class="facts folder">
                <span class="folder-path" title={albumPlace}>{folderLabel(albumPlace)}</span>
                <button class="quiet-link" onclick={showInFolders}>{t("lib.showInFolders")}</button>
              </p>
            {/if}
            {#if sheetFolder}
              <p class="facts sheet-hint">
                <span>{t("lib.oneFileHint")}</span>
                <button class="quiet-link" onclick={allowSheets}>{t("lib.allowAccess")}</button>
              </p>
              {#if sheetError}
                <p class="facts sheet-error" role="alert">{sheetError}</p>
              {/if}
            {/if}
          </div>
        {/if}
        <TrackTable
          tracks={albumTracks}
          {currentPath}
          sortable={false}
          columns={albumTracks.some((tr) => dynamics[tr.path]?.dr != null) ? ["number", "title", "duration", "dr", "format"] : ["number", "title", "duration", "format"]}
          {dynamics}
          onplay={(_, i) => playAlbum(openAlbum!, i)}
          swipeLeft={(tr) => playlistSwipe(() => entryFromTrack(tr))}
        >
          {#snippet marker(tr)}
            {@const r = quality[tr.path]}
            {#if ripMiss(albumTracks.indexOf(tr))}
              <span class="q-badge suspect" title={t("rip.trackHelp")}>{t("rip.track")}</span>
            {/if}
            {#if r}
              <button
                class="q-badge {SUSPECT.includes(r.verdict.kind) ? 'suspect' : r.verdict.kind === 'genuine' ? 'ok' : 'open'}"
                onclick={(e) => (e.stopPropagation(), (shownQuality = tr))}
                ondblclick={(e) => e.stopPropagation()}
                title={verdictLabel(r.verdict.kind)}
              >
                {#if r.verdict.kind === "genuine"}
                  <svg width="11" height="11" viewBox="0 0 11 11" aria-label={verdictLabel("genuine")}><path d="M1.5 5.8l2.6 2.6 5.4-6" fill="none" stroke="currentColor" stroke-width="1.6" /></svg>
                {:else}
                  {verdictLabel(r.verdict.kind)}
                {/if}
              </button>
            {/if}
          {/snippet}
          {#snippet actions(tr)}<AddToPlaylist compact entries={() => [entryFromTrack(tr)]} />{/snippet}
        </TrackTable>
        {#if editingTags}
          <TagEditor tracks={albumTracks} onclose={() => (editingTags = false)} onsaved={(p) => (followPath = p)} />
        {/if}
        {#if shownQuality && quality[shownQuality.path]}
          <QualityDialog track={shownQuality} report={quality[shownQuality.path]} dynamics={dynamics[shownQuality.path]} onclose={() => (shownQuality = null)} />
        {/if}
      </div>
    {:else if view === "tracks"}
      {#if visibleTracks.length}
        <TrackTable
          tracks={visibleTracks}
          {currentPath}
          columns={anyDynamics ? ["title", "artist", "album", "year", "duration", "dr", "format"] : ["title", "artist", "album", "year", "duration", "format"]}
          cover={trackCover}
          {dynamics}
          bind:sortKey={trackSort}
          bind:sortAsc={trackAsc}
          bind:shown={shownTracks}
          onplay={(list, i) => onplay(list.map((t) => t.path), i, { kind: "tracks", value: "" })}
          swipeLeft={(tr) => playlistSwipe(() => entryFromTrack(tr))}
        >
          {#snippet actions(tr)}<AddToPlaylist compact entries={() => [entryFromTrack(tr)]} />{/snippet}
        </TrackTable>
      {:else}
        <p class="none">{nothing}</p>
      {/if}
    {:else if view === "folders"}
      {#if folderTree}
        <FolderBrowser
          tree={folderTree}
          node={folderNode}
          found={folderFound}
          query={q}
          {currentPath}
          {playing}
          {albums}
          {nothing}
          sort={folderSort}
          cover={trackCover}
          onopen={openFolder}
          {onplay}
          {onshuffle}
          {onenqueue}
          onalbum={enterAlbum}
          onskip={skipFolder}
        />
      {/if}
    {:else}
      <div class="browse" class:split={view === "artists" || view === "genres"}>
        {#if view === "artists" || view === "genres"}
          {@const groups = view === "artists" ? artists : genres}
          {@const picked = view === "artists" ? artist : genre}
          <ul class="index" aria-label={t(`lib.${view}`)}>
            <li>
              <button class:sel={!picked} onclick={() => (view === "artists" ? (artist = null) : (genre = null))}>
                {t(view === "artists" ? "lib.allArtists" : "lib.allGenres")}
                <span class="count num">{visibleAlbums.length}</span>
              </button>
            </li>
            {#each groups as [name, albumsOf] (name)}
              <li>
                <button class:sel={picked === name} onclick={() => (view === "artists" ? (artist = name) : (genre = name))}>
                  {groupLabel(name)}<span class="count num">{albumsOf.length}</span>
                </button>
              </li>
            {/each}
          </ul>
        {/if}
        {#if shelf.length}
          <div class="grid" bind:this={gridEl}>
            {#if rowFrom > 0}<div class="rest" aria-hidden="true" style:height="{rowFrom * pitch - rowGap}px"></div>{/if}
            {#each shelfDrawn as a (a.id)}
              <AlbumTile album={a} playing={a.id === currentAlbumId} favorite={marks.album(a.id)} favTracks={favTracksIn.get(a.id) ?? 0} onopen={enterAlbum} />
            {/each}
            {#if rowTo < shelfRows}<div class="rest" aria-hidden="true" style:height="{(shelfRows - rowTo) * pitch - rowGap}px"></div>{/if}
          </div>
        {:else}
          <p class="none">{nothing}</p>
        {/if}
      </div>
    {/if}
  </div>
</section>

<style>
  .library {
    display: flex;
    flex-direction: column;
    min-height: 0;
    min-width: 0;
  }
  .toolbar {
    display: flex;
    /* Russian or Greek labels don't fit one row in a narrow window: the rest moves down a line. */
    flex-wrap: wrap;
    align-items: center;
    gap: 12px;
    padding: 14px 24px;
    border-bottom: 1px solid var(--slate-600);
  }
  .seg {
    flex: none;
    display: flex;
    background: var(--slate-900);
    border-radius: var(--r-md);
    padding: 3px;
    gap: 2px;
  }
  .seg button {
    padding: 6px 12px;
    border-radius: var(--r-md);
    font-size: var(--t-sm);
    color: var(--mist);
  }
  .seg button:hover {
    color: var(--porcelain);
  }
  .seg button.sel {
    background: var(--slate-600);
    color: var(--porcelain);
    font-weight: 600;
  }
  .search {
    flex: 1;
    min-width: 140px;
    max-width: 280px;
    padding: 7px 12px;
    border-radius: var(--r-md);
    border: 1px solid var(--slate-600);
    background: var(--slate-900);
    color: var(--porcelain);
    font: inherit;
    font-size: var(--t-sm);
    user-select: text;
    -webkit-user-select: text;
  }
  .search:focus {
    outline: 2px solid var(--porcelain);
    outline-offset: 0;
    border-color: transparent;
  }
  .sort,
  .hires {
    display: flex;
    align-items: center;
    gap: 6px;
    white-space: nowrap;
    font-size: var(--t-sm);
    color: var(--mist);
  }
  /* The size of the search field beside it. */
  .sort select {
    font-size: var(--t-sm);
    padding: 7px 12px;
  }
  /* "Hi-res only" is a control of the toolbar's size as well — a box the height of the search
     field with its own tick mark — instead of the system's small checkbox afloat beside the
     fields. */
  .hires {
    position: relative;
    box-sizing: border-box;
    gap: 8px;
    padding: 7px 12px;
    border: 1px solid var(--slate-600);
    border-radius: var(--r-md);
    background-color: var(--slate-900);
    cursor: pointer;
  }
  .hires:hover {
    border-color: var(--slate-500);
  }
  .hires.on {
    color: var(--porcelain);
    border-color: var(--slate-500);
    background-color: var(--slate-700);
  }
  .hires input {
    position: absolute;
    inset: 0;
    width: 100%;
    height: 100%;
    margin: 0;
    opacity: 0;
    cursor: pointer;
  }
  .hires:has(input:focus-visible) {
    outline: 2px solid var(--porcelain);
    outline-offset: 2px;
  }
  .box {
    flex: none;
    display: grid;
    place-items: center;
    width: 14px;
    height: 14px;
    /* A tick box in every look (the glass look's small radius would round it into a radio button). */
    border-radius: 4px;
    border: 1.5px solid var(--mist);
  }
  .hires.on .box {
    background: var(--porcelain);
    border-color: var(--porcelain);
  }
  .hires.on .box::after {
    content: "";
    width: 7px;
    height: 3.5px;
    margin-top: -2px;
    border-left: 2px solid var(--ink);
    border-bottom: 2px solid var(--ink);
    transform: rotate(-45deg);
  }
  .fav-only {
    /* as tall as the switch with words beside it */
    align-self: stretch;
    padding-inline: 9px;
  }
  /* "Shuffle" over the track list: a toolbar control of the same size. */
  .shuffle-all {
    font-size: var(--t-sm);
    padding: 7px 12px;
    border: 1px solid var(--slate-600);
    border-radius: var(--r-md);
    background-color: var(--slate-900);
    color: var(--mist);
    white-space: nowrap;
  }
  .shuffle-all:hover:not(:disabled) {
    color: var(--porcelain);
    border-color: var(--slate-500);
  }
  .shuffle-all:disabled {
    color: var(--slate-500);
    cursor: default;
  }
  :global(html[data-look="glass"]) .shuffle-all {
    background-color: rgba(255, 255, 255, 0.07);
    border-color: var(--glass-edge);
  }
  :global(html[data-look="glass"]) .hires {
    background-color: rgba(255, 255, 255, 0.07);
    border-color: var(--glass-edge);
  }
  :global(html[data-look="glass"]) .hires.on {
    background-color: rgba(255, 255, 255, 0.16);
  }

  .folders {
    position: relative;
    margin-inline-start: auto;
    min-width: 0;
  }
  .folders-btn {
    font-size: var(--t-sm);
    color: var(--mist);
    padding: 6px 4px;
    white-space: nowrap;
    overflow: hidden;
    text-overflow: ellipsis;
    max-width: 100%;
  }
  .folders-btn:hover {
    color: var(--porcelain);
  }
  .folders-panel {
    position: absolute;
    inset-inline-end: 0;
    top: calc(100% + 6px);
    width: 380px;
    z-index: 20;
    background: var(--slate-700);
    border: 1px solid var(--slate-500);
    border-radius: var(--r-lg);
    padding: 14px 16px;
    box-shadow: 0 18px 40px rgba(5, 12, 15, 0.55);
    /* Two lists of folders can outgrow a small window: the panel scrolls, the page stays. */
    max-height: min(72vh, 600px);
    overflow-y: auto;
    overscroll-behavior: contain;
  }
  .body {
    flex: 1;
    min-height: 0;
    overflow: auto;
  }
  .browse {
    padding: 22px 24px 32px;
  }
  .browse.split {
    display: grid;
    grid-template-columns: 220px 1fr;
    gap: 24px;
    align-items: start;
  }
  .grid {
    display: grid;
    grid-template-columns: repeat(auto-fill, minmax(156px, 1fr));
    gap: 24px 20px;
  }
  /* the rows of a long shelf that aren't drawn: an empty stretch as tall as all of them */
  .grid .rest {
    grid-column: 1 / -1;
  }
  .index {
    list-style: none;
    margin: 0;
    padding: 0;
    position: sticky;
    top: 0;
  }
  .index button {
    width: 100%;
    display: flex;
    justify-content: space-between;
    gap: 8px;
    text-align: start;
    padding: 7px 10px;
    border-radius: var(--r-md);
    font-size: var(--t-sm);
    color: var(--mist);
  }
  .index button:hover {
    color: var(--porcelain);
    background: var(--slate-700);
  }
  .index button.sel {
    color: var(--porcelain);
    font-weight: 600;
    background: var(--slate-700);
  }
  .count {
    color: var(--mist-dim);
    font-weight: 400;
  }

  .album {
    padding: 16px 24px 32px;
  }
  /* the back chevron points against the reading direction */
  :global([dir="rtl"]) .back svg {
    transform: scaleX(-1);
  }
  .back {
    display: inline-flex;
    align-items: center;
    gap: 8px;
    color: var(--mist);
    font-size: var(--t-sm);
    margin-bottom: 16px;
  }
  .back:hover {
    color: var(--porcelain);
  }
  /* The cover keeps to the top; the buttons sit on its bottom edge while the text beside it is
     shorter than the cover, and simply come last when it is longer (a narrow window). On a
     phone they leave the column and run under cover and text alike (see the media query). */
  .album-head {
    display: grid;
    grid-template-columns: 200px minmax(0, 1fr);
    grid-template-rows: auto 1fr;
    column-gap: 28px;
    margin-bottom: 24px;
  }
  .album-info {
    min-width: 0;
    display: flex;
    flex-direction: column;
    align-items: flex-start;
  }
  .album-art {
    grid-row: 1 / 3;
    align-self: start;
    aspect-ratio: 1;
    border-radius: var(--r-md);
    overflow: hidden;
    display: grid;
    place-items: center;
    background:
      repeating-linear-gradient(90deg, rgba(232, 237, 234, 0.05) 0 2px, transparent 2px 8px),
      var(--slate-700);
    box-shadow: 0 14px 30px rgba(5, 12, 15, 0.5);
  }
  .album-art img {
    width: 100%;
    height: 100%;
    object-fit: cover;
  }
  .initial {
    font-family: var(--font-display);
    font-weight: 600;
    font-size: 4rem;
    color: var(--slate-500);
  }
  /* The album's heart follows its title, on the title's first line. */
  .album-title {
    display: flex;
    align-items: flex-start;
    gap: 10px;
    max-width: 100%;
  }
  .album-heart {
    flex: none;
    display: grid;
    place-items: center;
    width: 40px;
    height: 40px;
    border-radius: 50%;
    color: var(--mist);
  }
  .album-heart.on {
    color: var(--porcelain);
  }
  /* hover only where there is a pointer: on a touch screen it sticks after a tap */
  @media (hover: hover) {
    .album-heart:hover {
      color: var(--porcelain);
      background: var(--slate-700);
    }
  }
  .album-info h2 {
    min-width: 0;
    margin: 0;
    font-family: var(--font-display);
    font-weight: 600;
    font-size: var(--t-2xl);
    line-height: 1.05;
  }
  .artist-link {
    font-size: var(--t-lg);
    font-weight: 500;
    margin-top: 4px;
  }
  .artist-link:hover {
    color: var(--porcelain);
    text-decoration: underline;
    text-underline-offset: 3px;
  }
  .facts {
    margin: 6px 0 0;
    color: var(--mist);
    font-size: var(--t-sm);
  }
  .facts.fmt.hi {
    color: var(--porcelain);
  }
  .album-actions {
    grid-column: 2;
    align-self: end;
    display: flex;
    flex-wrap: wrap;
    gap: 12px;
    padding-top: 16px;
  }
  /* Under the head, across the page: what was measured in the files, and where they are. */
  .album-files {
    display: grid;
    gap: 14px;
    margin-bottom: 24px;
  }
  .album-files .facts {
    margin: 0;
  }
  .file-facts {
    margin: 0;
    display: flex;
    flex-wrap: wrap;
    gap: 14px 44px;
    font-size: var(--t-sm);
  }
  .file-facts > div {
    min-width: 0;
    max-width: 36em;
  }
  .file-facts dt {
    color: var(--mist-dim);
  }
  .file-facts dd {
    margin: 2px 0 0;
    color: var(--mist);
  }
  /* The sentences were written to follow "Rip:", so they start small. */
  .file-facts dd::first-letter {
    text-transform: uppercase;
  }
  .file-facts .q-err dd {
    color: var(--alarm);
  }
  .facts.q-err {
    color: var(--alarm);
  }
  .rip-ask {
    display: flex;
    flex-wrap: wrap;
    gap: 2px 12px;
    align-items: baseline;
    max-width: 46em;
  }
  /* Where the album's files are, and a way to leave that folder out of the library. */
  .facts.folder {
    display: flex;
    flex-wrap: wrap;
    gap: 2px 12px;
    align-items: baseline;
  }
  .folder-path {
    min-width: 0;
    overflow-wrap: anywhere;
    color: var(--mist-dim);
  }
  .folder-answer {
    display: inline-flex;
    gap: 14px;
  }
  /* Android: a whole CD in one file, its CUE sheet out of the app's sight. */
  .facts.sheet-hint {
    display: flex;
    flex-wrap: wrap;
    gap: 2px 12px;
    align-items: baseline;
    max-width: 46em;
  }
  .facts.sheet-error {
    color: var(--alarm);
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
  .q-badge {
    flex: none;
    /* a long verdict ("Upsampled") gives way to the title before the title does */
    max-width: 50%;
    overflow: hidden;
    text-overflow: ellipsis;
    padding: 1px 7px;
    border-radius: 999px;
    font-size: var(--t-xs);
    font-weight: 500;
    line-height: 1.5;
    border: 1px solid currentColor;
  }
  .q-badge.ok {
    padding: 2px 5px;
    color: var(--porcelain);
    border-color: transparent;
  }
  .q-badge.suspect {
    color: var(--alarm);
  }
  .q-badge.open {
    color: var(--mist);
  }
  .q-badge:hover {
    background: var(--slate-600);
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

  .empty {
    max-width: 52ch;
    padding: 48px 32px;
  }
  .empty-title {
    font-family: var(--font-display);
    font-weight: 600;
    font-size: var(--t-2xl);
    margin: 0 0 8px;
  }
  .empty p:not(.empty-title) {
    color: var(--mist);
    margin: 0 0 20px;
  }
  .empty-actions {
    display: flex;
    flex-wrap: wrap;
    gap: 10px;
  }
  .empty p.empty-error {
    color: var(--alarm);
    margin: 14px 0 0;
  }
  .none {
    color: var(--mist);
    padding: 24px;
    margin: 0;
  }

  /* phone: toolbar wraps, sections scroll sideways, album header stacks */
  @media (max-width: 700px), (max-height: 500px) {
    .toolbar {
      flex-wrap: wrap;
      gap: 10px;
      padding: 10px 12px;
    }
    .seg {
      flex: 1 1 100%;
      overflow-x: auto;
      scrollbar-width: none;
    }
    .seg button {
      flex: 1 0 auto;
      padding: 7px 10px;
      white-space: nowrap;
    }
    /* names that don't fit (Russian, Greek, Hungarian…): the row scrolls, and fades where there
       is more of it */
    .seg:global([data-more="end"]) {
      mask-image: linear-gradient(to right, #000 calc(100% - 32px), transparent);
    }
    .seg:global([data-more="start"]) {
      mask-image: linear-gradient(to left, #000 calc(100% - 32px), transparent);
    }
    .seg:global([data-more="both"]) {
      mask-image: linear-gradient(to right, transparent, #000 32px, #000 calc(100% - 32px), transparent);
    }
    :global([dir="rtl"]) .seg:global([data-more="end"]) {
      mask-image: linear-gradient(to left, #000 calc(100% - 32px), transparent);
    }
    :global([dir="rtl"]) .seg:global([data-more="start"]) {
      mask-image: linear-gradient(to right, #000 calc(100% - 32px), transparent);
    }
    .search {
      flex: 1 1 100%;
      max-width: none;
      font-size: 16px; /* below 16px iOS zooms the page on focus */
    }
    .folders-panel {
      position: fixed;
      left: 10px;
      right: 10px;
      top: auto;
      width: auto;
      /* Ends above the tab bar on a phone. */
      max-height: 60vh;
    }
    .browse {
      padding: 14px 12px 24px;
    }
    .browse.split {
      grid-template-columns: minmax(0, 1fr);
      gap: 12px;
    }
    .index {
      position: static;
      display: flex;
      overflow-x: auto;
      gap: 4px;
      scrollbar-width: none;
    }
    .index button {
      white-space: nowrap;
    }
    .grid {
      grid-template-columns: repeat(2, minmax(0, 1fr));
      gap: 18px 12px;
    }
    .album {
      padding: 12px 12px 24px;
    }
    /* Cover and words side by side, the buttons under both in an even grid: two to a row,
       Play first, an odd last one across the whole width. */
    .album-head {
      grid-template-columns: 120px minmax(0, 1fr);
      grid-template-rows: auto;
      gap: 20px 16px;
    }
    .album-art {
      grid-row: 1;
    }
    .album-art .initial {
      font-size: 3rem;
    }
    .album-title {
      gap: 4px;
      width: 100%;
      justify-content: space-between;
    }
    .album-info h2 {
      font-size: var(--t-xl);
      line-height: 1.12;
      overflow-wrap: anywhere;
    }
    .album-heart {
      width: 36px;
      height: 36px;
      margin: -4px -6px 0 0;
    }
    .artist-link {
      font-size: var(--t-md);
      text-align: start;
    }
    .album-actions {
      grid-column: 1 / -1;
      display: grid;
      grid-template-columns: repeat(2, minmax(0, 1fr));
      gap: 10px;
      padding-top: 0;
    }
    .album-actions > :global(*),
    .album-actions :global(.atp > button) {
      width: 100%;
      min-height: 44px;
    }
    .album-actions > :global(:last-child:nth-child(odd)) {
      grid-column: 1 / -1;
    }
  }
</style>
