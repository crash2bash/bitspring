using System.Collections.Concurrent;
using BitSpring.Core;
using CommunityToolkit.Mvvm.ComponentModel;

namespace BitSpring.Model;

/// <summary>
/// The library's brain, as Library.svelte has it (the Apple app's LibraryStore): the folders and
/// the scan, the albums and tracks fetched when a scan changed them, the sections and their
/// lists, the album open, the folder walked to, and what the lists show of the track playing and
/// of the hearts, ready to bind.
/// </summary>
/// <remarks>
/// Used on the UI thread, and every change it makes happens there. The heavy work (the sort keys
/// of a library of 50,000 tracks, a search, a change of order) runs on <see cref="Background"/>,
/// the newest asked for winning; the commands wait off the UI thread, on the backend's. Built
/// only on <see cref="PlayerApi"/>, so it runs the same on the core and on
/// <see cref="FakeBackend"/>. Playing goes through the <see cref="PlayerStore"/>.
/// </remarks>
public sealed partial class LibraryStore : ObservableObject
{
    /// <summary>How often the status is asked for while a scan runs (its progress shows), and at rest (Library.svelte's).</summary>
    public static readonly TimeSpan RefreshScanning = TimeSpan.FromSeconds(1);

    public static readonly TimeSpan RefreshIdle = TimeSpan.FromSeconds(10);

    private readonly PlayerApi api;
    private readonly PlayerStore player;
    private readonly UiSettings settings;
    private readonly IUiDispatcher ui;

    /// <summary>The library as last fetched, and its revision; −1: nothing fetched yet.</summary>
    private IReadOnlyList<Album> albums = [];
    private IReadOnlyList<LibTrack> tracks = [];
    private long revision = -1;

    private LibraryIndex index = LibraryIndex.Empty;
    private FolderTree tree = FolderTree.Empty;
    private IReadOnlyDictionary<string, AlbumItem> albumItems = new Dictionary<string, AlbumItem>();

    /// <summary>A <see cref="Goto"/> asked before there were albums to go to.</summary>
    private LibraryGoto? pendingGoto;
    private IReadOnlyDictionary<string, TrackItem> trackItems = new Dictionary<string, TrackItem>();
    /// <summary>Bumped on every rebuild of the index, and on every new list asked for: only the newest is shown.</summary>
    private int builds;
    private int lists;

    private MarkSnapshot marks = MarkSnapshot.None;
    private Dictionary<string, Dynamics> trackDynamics = [];
    private Dictionary<string, Dynamics> albumDynamics = [];
    private Dictionary<string, double> drByPath = [];
    /// <summary>The dynamics' revision shown; null: fetch them all.</summary>
    private long? dynamicsRev;
    private int ticks;

    private string? currentPath;
    private TrackItem? currentTrack;
    private AlbumItem? currentAlbum;

    private bool visible;
    private bool busy;
    private bool again;
    private CancellationTokenSource? timer;
    private IDisposable? events;

    private readonly ConcurrentDictionary<(string Id, bool Small), Task<string?>> covers = new();

    /// <summary>
    /// The library over <paramref name="api"/>, playing through <paramref name="player"/> (whose
    /// language and hearts it shares), its choices kept in <paramref name="settings"/> under the
    /// web UI's keys (<c>lib.view</c>, <c>lib.albumSort</c>, ...), its changes made on
    /// <paramref name="ui"/>. Nothing is asked of the core until <see cref="LoadAsync"/>.
    /// </summary>
    public LibraryStore(PlayerApi api, PlayerStore player, UiSettings settings, IUiDispatcher ui)
    {
        this.api = api;
        this.player = player;
        this.settings = settings;
        this.ui = ui;
        LoadTabs();
        AlbumSort = LibraryWire.Parse(settings.String("lib.albumSort", "artist"), AlbumSort.Artist);
        TrackSort = LibraryWire.Parse(settings.String("lib.trackSort", "artist"), TrackSort.Artist);
        TrackAscending = settings.Bool("lib.trackAsc", true);
        FolderSort = FolderSorts.Of(settings.String("lib.folderSort", "name"));
        HiResOnly = settings.Bool("lib.hiResOnly", false);
        FavOnly = settings.Bool("lib.favOnly", false);
        // (The folder open last time: the next visit opens where the last one left, as on Android and the Mac.)
        FolderPath = settings.String("lib.folder", "") is { Length: > 0 } folder ? folder : null;
        Strings = player.Strings;
        marks = player.Marks.Snapshot();
        player.Marks.Changed += OnMarksChanged;
        player.PropertyChanged += (_, e) =>
        {
            if (e.PropertyName == nameof(PlayerStore.Shown))
            {
                ShowPlaying(player.Shown?.Path);
            }
            else if (e.PropertyName == nameof(PlayerStore.Playing))
            {
                currentTrack?.Paused = !player.Playing;
            }
            else if (e.PropertyName == nameof(PlayerStore.Strings))
            {
                Strings = player.Strings;
            }
        };
        currentPath = player.Shown?.Path;
        player.FolderAfter = FolderAfterAsync;
        Words();
    }

    /// <summary>Where the heavy work runs: the thread pool. Tests run it at once, on the caller's thread.</summary>
    public Func<Action, Task> Background { get; init; } = work => Task.Run(work);

    // MARK: What the core says

    /// <summary>The language the lists are worded in (the player's).</summary>
    [ObservableProperty]
    [NotifyPropertyChangedFor(nameof(CheckLabel), nameof(QualityLine), nameof(RipLabel), nameof(OpenCoverName), nameof(FoldersTip))]
    public partial Strings Strings { get; private set; }

    /// <summary>The folders, the scan and the counts as last asked; null until the first answer.</summary>
    [ObservableProperty]
    [NotifyPropertyChangedFor(nameof(FoldersTip))]
    public partial LibraryStatus? Status { get; private set; }

    /// <summary>The counter's tip: "2,190 tracks in 2 folders"; "" before the first answer.</summary>
    public string FoldersTip => Status is { } st
        ? Strings.T("lib.foldersTip", ("tracks", Strings.Tn("lib.nTracks", st.Tracks)), ("folders", Strings.Tn("lib.inFolders", st.Folders.Count)))
        : "";

    /// <summary>The albums and tracks have been fetched and indexed once.</summary>
    [ObservableProperty]
    public partial bool Loaded { get; private set; }

    // MARK: The listener's choices

    [ObservableProperty]
    public partial LibView View { get; set; }

    [ObservableProperty]
    public partial AlbumSort AlbumSort { get; set; }

    /// <summary>The track list's column and way round.</summary>
    [ObservableProperty]
    public partial TrackSort TrackSort { get; private set; }

    [ObservableProperty]
    public partial bool TrackAscending { get; private set; }

    [ObservableProperty]
    public partial bool HiResOnly { get; set; }

    [ObservableProperty]
    public partial bool FavOnly { get; set; }

    /// <summary>The search as typed.</summary>
    [ObservableProperty]
    public partial string Query { get; set; } = "";

    /// <summary>The artist (in Artists) or genre (in Genres) picked; null: all of them.</summary>
    [ObservableProperty]
    public partial string? Group { get; set; }

    // MARK: What the lists show

    /// <summary>The albums of the grid: all those the filters and the search leave, or the group picked's.</summary>
    [ObservableProperty]
    public partial IReadOnlyList<AlbumItem> Shelf { get; private set; } = [];

    /// <summary>The Artists or Genres index, "All artists" first.</summary>
    [ObservableProperty]
    public partial IReadOnlyList<GroupItem> Groups { get; private set; } = [];

    /// <summary>The entry of <see cref="Groups"/> picked (the first, "all", when none is).</summary>
    [ObservableProperty]
    public partial GroupItem? PickedGroup { get; private set; }

    /// <summary>The Tracks section's list, in its order.</summary>
    [ObservableProperty]
    public partial IReadOnlyList<TrackItem> TrackList { get; private set; } = [];

    /// <summary>What the list says when it shows nothing: "Nothing found for “x”.", no favourites yet; null when it shows something.</summary>
    [ObservableProperty]
    public partial string? Nothing { get; private set; }

    /// <summary>"10 albums" (or tracks): the list as shown, so a filter or a search is seen to work.</summary>
    [ObservableProperty]
    [NotifyPropertyChangedFor(nameof(CountLine))]
    public partial string CountText { get; private set; } = "";

    /// <summary>"in 2 folders"</summary>
    [ObservableProperty]
    public partial string FoldersText { get; private set; } = "";

    /// <summary>"Scanning 1,410 of 2,190" while a scan runs ("1,200 files found" while it still
    /// finds the files), else null.</summary>
    [ObservableProperty]
    [NotifyPropertyChangedFor(nameof(CountLine), nameof(Scanning))]
    public partial string? ScanText { get; private set; }

    /// <summary>The counter's words: the scan's progress while one runs, else the count.</summary>
    public string CountLine => ScanText ?? CountText;

    /// <summary>A scan runs (<see cref="ScanText"/> says how far), as a plain yes/no for the UI's bindings.</summary>
    public bool Scanning => ScanText is not null;

    /// <summary>The scan's progress, 0 to 1.</summary>
    [ObservableProperty]
    public partial double ScanFraction { get; private set; }

    /// <summary>"3 files couldn't be read: ..." when the last scan met such files, else null.</summary>
    [ObservableProperty]
    public partial string? FailedText { get; private set; }

    /// <summary>No folders yet: the section asks for one.</summary>
    [ObservableProperty]
    public partial bool IsEmpty { get; private set; }

    /// <summary>A folder command failed (adding, removing, skipping): its reason, in the folders dialog.</summary>
    [ObservableProperty]
    public partial string? FolderError { get; private set; }

    /// <summary>The library's own index (for the Now Playing screen's "open the album").</summary>
    public LibraryIndex Index => index;

    /// <summary>The library's row of a file (a playlist line's, the quality check's), null when the library hasn't it.</summary>
    public TrackItem? TrackOf(string? path) => path is not null ? trackItems.GetValueOrDefault(path) : null;

    /// <summary>The album <paramref name="path"/> is on, null when the library hasn't it.</summary>
    public AlbumItem? AlbumOfPath(string? path) =>
        path is not null && index.AlbumOfPath.TryGetValue(path, out string? id) ? albumItems.GetValueOrDefault(id) : null;

    /// <summary>The album of the library with this artist and title (a line of a playlist whose file isn't there, a service's track), null when there is none.</summary>
    public AlbumItem? AlbumNamed(string? artist, string? title) =>
        artist is { Length: > 0 } && title is { Length: > 0 } ? albumItems.GetValueOrDefault(FakeLibrary.AlbumId(artist, title)) : null;

    /// <summary>The library was fetched anew (a scan, a folder): what names files by it looks again.</summary>
    public event Action? Rebuilt;

    partial void OnViewChanged(LibView value)
    {
        FollowView(value);
        OpenAlbum = null;
        Recompute();
    }

    partial void OnAlbumSortChanged(AlbumSort value)
    {
        settings.Put("lib.albumSort", value.Name());
        Recompute();
    }

    partial void OnHiResOnlyChanged(bool value)
    {
        settings.Put("lib.hiResOnly", value);
        Recompute();
    }

    partial void OnFavOnlyChanged(bool value)
    {
        settings.Put("lib.favOnly", value);
        Recompute();
    }

    partial void OnQueryChanged(string value) => Recompute();

    partial void OnGroupChanged(string? value) => Recompute();

    partial void OnStringsChanged(Strings value) => _ = RebuildAsync();

    partial void OnStatusChanged(LibraryStatus? value)
    {
        Words();
        StatusShape();
    }

    /// <summary>A column of the track list picked: the same one again turns the order round.</summary>
    public void SortTracksBy(TrackSort column)
    {
        (TrackSort, TrackAscending) = Library.NextTrackSort(TrackSort, TrackAscending, column);
        settings.Put("lib.trackSort", TrackSort.Name());
        settings.Put("lib.trackAsc", TrackAscending);
        Recompute();
    }

    // MARK: Start-up and refreshing

    /// <summary>
    /// The first look: the folders, the albums and tracks, the dynamics; from then on the core's
    /// <c>library</c> events (a scan starting or ending, new measurements) bring the next look at once.
    /// </summary>
    public async Task LoadAsync()
    {
        events ??= api.Subscribe(e =>
        {
            if (e.Name == "library")
            {
                ui.Post(Turn);
            }
        });
        await TurnAsync();
    }

    /// <summary>
    /// The library section can be seen or not: the status is asked for every second while a scan
    /// runs, every ten at rest, never out of sight (events still come in).
    /// </summary>
    public void SetVisible(bool on)
    {
        if (on == visible)
        {
            return;
        }
        visible = on;
        if (on)
        {
            Turn();
        }
        else
        {
            timer?.Cancel();
            timer = null;
        }
    }

    /// <summary>A look now (one at a time: asked for while one runs, another follows it at once).</summary>
    public void Turn()
    {
        timer?.Cancel();
        timer = null;
        if (busy)
        {
            again = true;
            return;
        }
        _ = TurnAsync();
    }

    private async Task TurnAsync()
    {
        busy = true;
        try
        {
            await RefreshAsync();
        }
        catch (Exception)
        {
            // Asked again at the next turn.
        }
        busy = false;
        if (again)
        {
            again = false;
            Turn();
        }
        else if (visible)
        {
            var next = new CancellationTokenSource();
            timer = next;
            _ = LaterAsync(Status?.Scanning is not null ? RefreshScanning : RefreshIdle, next.Token);
        }
    }

    private async Task LaterAsync(TimeSpan after, CancellationToken token)
    {
        try
        {
            await Task.Delay(after, token).ConfigureAwait(false);
        }
        catch (OperationCanceledException)
        {
            return;
        }
        await ui.Resume();
        if (!token.IsCancellationRequested)
        {
            Turn();
        }
    }

    /// <summary>
    /// The status; when the revision moved (a scan ended, a folder came or went), the albums and
    /// tracks again; and what was measured meanwhile (every fourth look while a scan runs).
    /// </summary>
    public async Task RefreshAsync()
    {
        var status = await OnUi(api.LibraryStatusAsync());
        Status = status;
        if (status.Revision != revision)
        {
            revision = status.Revision;
            dynamicsRev = null;
            var a = api.LibraryAlbumsAsync();
            var t = api.LibraryTracksAsync();
            try
            {
                await Task.WhenAll(a, t).ConfigureAwait(false);
            }
            finally
            {
                await ui.Resume();
            }
            albums = a.Result;
            tracks = t.Result;
            covers.Clear();
            await RebuildAsync();
        }
        if (status.Scanning is null || ticks++ % 4 == 0)
        {
            await LoadDynamicsAsync();
        }
    }

    /// <summary>The index, the items and the folder tree made anew, off the UI thread (a new library, or another language).</summary>
    private async Task RebuildAsync()
    {
        int mine = ++builds;
        var s = Strings;
        var (albumList, trackList) = (albums, tracks);
        var known = marks;
        var dr = drByPath;
        var folders = Status?.Folders ?? [];
        LibraryIndex? made = null;
        FolderTree? madeTree = null;
        Dictionary<string, AlbumItem>? madeAlbums = null;
        Dictionary<string, TrackItem>? madeTracks = null;
        await Background(() =>
        {
            made = new LibraryIndex(albumList, trackList, TextOrder.Of(s), s.T("lib.unknownArtist"));
            madeAlbums = new Dictionary<string, AlbumItem>(albumList.Count);
            foreach (var a in albumList)
            {
                madeAlbums.TryAdd(a.Id, new AlbumItem(a, s.ArtistLabel(a.Artist), s.AlbumBadge(a)));
            }
            madeTracks = new Dictionary<string, TrackItem>(trackList.Count);
            foreach (var t in trackList)
            {
                var item = new TrackItem(t, t.TrackNumber is int n ? s.Num(n) : "", s.ArtistLabel(t.ArtistOf.Length > 0 ? t.ArtistOf : Library.UnknownArtist),
                    s.TrackFormat(t), s.TrackBadge(t), Format.Clock(t.Duration))
                {
                    IsFavorite = known.FavTracks.Contains(t.Path),
                    Rating = known.Rating(t.Path),
                    Dr = dr.TryGetValue(t.Path, out double d) ? s.DrFigure(new Dynamics { Dr = d }) : "",
                };
                madeTracks.TryAdd(t.Path, item);
            }
            var byId = madeAlbums;
            madeTree = FolderTree.Build(trackList, folders, made.Order, id => byId.TryGetValue(id, out var a) && a.Album.HasCover);
        }).ConfigureAwait(false);
        await ui.Resume();
        if (mine != builds)
        {
            return;
        }
        index = made!;
        albumItems = madeAlbums!;
        trackItems = madeTracks!;
        tree = madeTree!;
        currentTrack = null;
        currentAlbum = null;
        ShowHearts();
        ShowPlaying(currentPath);
        // The queue names tracks by their files; a CUE track's file is its whole album.
        if (index.CueTitles.Count > 0)
        {
            player.RememberTracks(tracks.Where(t => index.CueTitles.ContainsKey(t.Path)).Select(t => (t.Path, t.Title, (string?)t.ArtistOf, t.Duration)));
        }
        Loaded = true;
        Rebuilt?.Invoke();
        // (After a scan the album open may have a new place in the list, or be gone.)
        OpenAlbum = OpenAlbum is { } open && albumItems.TryGetValue(open.Id, out var again) ? again : null;
        RefreshAlbumPage();
        Recompute();
        if (pendingGoto is { } waiting && index.Albums.Count > 0)
        {
            pendingGoto = null;
            Goto(waiting);
        }
        if (tracks.Count > 0)
        {
            filled.TrySetResult();
        }
    }

    private bool HasCover(string albumId) => albumItems.TryGetValue(albumId, out var a) && a.Album.HasCover;

    // MARK: The lists

    /// <summary>What the section shows, worked out anew off the UI thread (the newest asked for wins).</summary>
    public void Recompute() => _ = RecomputeAsync();

    private async Task RecomputeAsync()
    {
        int mine = ++lists;
        var s = Strings;
        var view = View;
        var filter = new LibFilter(HiResOnly, FavOnly, Library.SearchTerm(Query));
        var (idx, items, rows, known, dr) = (index, albumItems, trackItems, marks, drByPath);
        var (sort, trackSort, ascending, group, folderSort) = (AlbumSort, TrackSort, TrackAscending, Group, FolderSort);
        var folders = Status?.Folders ?? [];
        var whole = tree;
        string? folderPath = FolderPath;
        Lists? made = null;
        await Background(() => made = MakeLists(s, view, filter, idx, items, rows, known, dr, sort, trackSort, ascending, group, folders, whole, folderPath, folderSort)).ConfigureAwait(false);
        await ui.Resume();
        if (mine != lists || made is null)
        {
            return;
        }
        Shelf = made.Shelf;
        Groups = made.Groups;
        PickedGroup = made.Picked;
        TrackList = made.Tracks;
        ShowFolder(made.Folder);
        Nothing = made.Nothing;
        Words();
    }

    private sealed record Lists(
        IReadOnlyList<AlbumItem> Shelf,
        IReadOnlyList<GroupItem> Groups,
        GroupItem? Picked,
        IReadOnlyList<TrackItem> Tracks,
        FolderView? Folder,
        string? Nothing);

    private static Lists MakeLists(
        Strings s, LibView view, LibFilter filter, LibraryIndex idx,
        IReadOnlyDictionary<string, AlbumItem> items, IReadOnlyDictionary<string, TrackItem> rows,
        MarkSnapshot known, IReadOnlyDictionary<string, double> dr,
        AlbumSort sort, TrackSort trackSort, bool ascending, string? group,
        IReadOnlyList<string> folders, FolderTree whole, string? folderPath, FolderSort folderSort)
    {
        List<AlbumItem> Albums(IEnumerable<Album> list) => [.. list.Select(a => items.GetValueOrDefault(a.Id)).OfType<AlbumItem>()];
        string? NothingFor(int count, string emptyFav) =>
            count > 0 ? null
            : filter.Term.Length > 0 ? s.T("lib.nothingFor", ("q", filter.Term))
            : filter.FavOnly ? s.T(emptyFav)
            : idx.Albums.Count > 0 ? s.T("lib.nothing")
            : null;

        switch (view)
        {
            case LibView.Tracks:
            {
                var sorted = Library.SortTracks(Library.VisibleTracks(idx, filter, known), trackSort, ascending, known, dr);
                List<TrackItem> list = [.. sorted.Select(r => rows.GetValueOrDefault(r.Track.Path)).OfType<TrackItem>()];
                return new Lists([], [], null, list, null, NothingFor(list.Count, "fav.noTracks"));
            }
            case LibView.Artists or LibView.Genres:
            {
                bool byGenre = view == LibView.Genres;
                var visible = Library.VisibleAlbums(idx, filter, sort, known);
                var groups = Library.GroupAlbums(visible, byGenre);
                var all = Albums(visible.Select(r => r.Album));
                var entries = new List<GroupItem>(groups.Count + 1)
                {
                    new(null, s.T(byGenre ? "lib.allGenres" : "lib.allArtists"), s.Tn("lib.nAlbums", all.Count), all),
                };
                entries.AddRange(groups.Select(g =>
                {
                    var albums = Albums(g.Albums);
                    return new GroupItem(g.Name, s.GroupLabel(g.Name), s.Tn("lib.nAlbums", albums.Count), albums);
                }));
                var picked = entries.FirstOrDefault(e => e.Name is not null && e.Name == group) ?? entries[0];
                return new Lists(picked.Albums, entries, picked, [], null, NothingFor(all.Count, "fav.noAlbums"));
            }
            case LibView.Folders:
            {
                var shown = ShownTree(filter, idx, items, known, folders, whole);
                var folder = MakeFolder(s, shown, folderPath, filter.Term, rows, folderSort, idx.Order);
                int count = folder.Rows.Count + folder.Tracks.Count;
                return new Lists([], [], null, [], folder, NothingFor(count, "fav.noTracks"));
            }
            case LibView.Playlists:
                return new Lists([], [], null, [], null, null);
            default:
            {
                var list = Albums(Library.VisibleAlbums(idx, filter, sort, known).Select(r => r.Album));
                return new Lists(list, [], null, [], null, NothingFor(list.Count, "fav.noAlbums"));
            }
        }
    }

    /// <summary>The Folders section's tree as the filters leave it: one of its own (a folder with no hi-res music in it goes), or the whole.</summary>
    private static FolderTree ShownTree(LibFilter filter, LibraryIndex idx, IReadOnlyDictionary<string, AlbumItem> items, MarkSnapshot known, IReadOnlyList<string> folders, FolderTree whole) =>
        filter.HiResOnly || filter.FavOnly
            ? FolderTree.Build(Library.VisibleTracks(idx, filter with { Term = "" }, known).Select(r => r.Track), folders, idx.Order, id => items.TryGetValue(id, out var a) && a.Album.HasCover)
            : whole;

    /// <summary>The counter, the scan and the empty library in words.</summary>
    private void Words()
    {
        var s = Strings;
        var st = Status;
        IsEmpty = st is { Folders.Count: 0 } && st.Scanning is null;
        CountText = View switch
        {
            LibView.Tracks => s.Tn("lib.nTracks", TrackList.Count),
            LibView.Playlists => s.Tn("lib.nAlbums", st?.Albums ?? 0),
            LibView.Folders => s.Tn("lib.nTracks", Folder?.TrackCount ?? tree.Roots.Sum(r => r.TrackCount)),
            _ => s.Tn("lib.nAlbums", Shelf.Count),
        };
        FoldersText = st is null ? "" : s.Tn("lib.inFolders", st.Folders.Count);
        if (st?.Progress is var (done, total))
        {
            // (Total 0: the files are still being looked for, and done is how many were found.)
            ScanText = total > 0
                ? s.T("lib.scanning", ("done", s.Num(done)), ("total", s.Num(total)))
                : s.Tn("lib.looking", done);
            ScanFraction = total > 0 ? Math.Clamp((double)done / total, 0, 1) : 0;
        }
        else
        {
            ScanText = null;
            ScanFraction = 0;
        }
        FailedText = st is { Failed: > 0 } ? s.Tn("lib.failed", st.Failed) : null;
    }

    // MARK: The track playing and the hearts

    /// <summary>The track on show moved: its row and its album's tile say so, the old ones no more.</summary>
    private void ShowPlaying(string? path)
    {
        currentPath = path;
        var track = path is not null ? trackItems.GetValueOrDefault(path) : null;
        if (track != currentTrack)
        {
            currentTrack?.IsCurrent = false;
            currentTrack?.Paused = false;
            track?.IsCurrent = true;
            currentTrack = track;
        }
        currentTrack?.Paused = !player.Playing;
        var album = path is not null && index.AlbumOfPath.TryGetValue(path, out string? id) ? albumItems.GetValueOrDefault(id) : null;
        if (album != currentAlbum)
        {
            currentAlbum?.IsPlaying = false;
            album?.IsPlaying = true;
            currentAlbum = album;
        }
        MarkPlayingFolders();
    }

    private void OnMarksChanged()
    {
        marks = player.Marks.Snapshot();
        foreach (var item in trackItems.Values)
        {
            item.IsFavorite = marks.FavTracks.Contains(item.Path);
            item.Rating = marks.Rating(item.Path);
        }
        ShowHearts();
        AlbumFavorite = OpenAlbum is { } open && marks.FavAlbums.Contains(open.Id);
        if (FavOnly || TrackSort is TrackSort.Fav or TrackSort.Rating)
        {
            Recompute();
        }
    }

    /// <summary>The albums' tiles say which of them are favourites, and how many favourite tracks they hold.</summary>
    private void ShowHearts()
    {
        var s = Strings;
        var within = Library.FavTracksIn(marks.FavTracks, index.AlbumOfPath);
        foreach (var item in albumItems.Values)
        {
            item.SetHearts(marks.FavAlbums.Contains(item.Id), within.GetValueOrDefault(item.Id), s);
        }
    }

    /// <summary>The heart on a track of the lists.</summary>
    public Task ToggleFavoriteAsync(TrackItem item) =>
        item.Markable ? player.Marks.SetFavoriteAsync(item.Path, !item.IsFavorite) : Task.CompletedTask;

    // MARK: Dynamics

    /// <summary>What was measured since the last look (DR, loudness range): fetched only when something changed.</summary>
    private async Task LoadDynamicsAsync()
    {
        DynamicsUpdate update;
        try
        {
            update = await OnUi(api.DynamicsAsync(dynamicsRev));
        }
        catch (Exception)
        {
            // None measured, as far as the lists can tell.
            return;
        }
        if (update.Tracks is not { } measured)
        {
            return;
        }
        dynamicsRev = update.Rev;
        trackDynamics = new Dictionary<string, Dynamics>(measured);
        albumDynamics = update.Albums is { } whole ? new Dictionary<string, Dynamics>(whole) : [];
        drByPath = trackDynamics.Where(d => d.Value.Dr is not null).ToDictionary(d => d.Key, d => d.Value.Dr!.Value);
        var s = Strings;
        foreach (var item in trackItems.Values)
        {
            item.Dr = s.DrFigure(trackDynamics.GetValueOrDefault(item.Path));
        }
        RefreshAlbumPage();
        if (View == LibView.Tracks && TrackSort == TrackSort.Dr)
        {
            Recompute();
        }
    }

    // MARK: Covers

    /// <summary>
    /// The file of the album's artwork, from the core's cover cache (<paramref name="small"/>: its
    /// copy of at most 512 px, for tiles and rows); null: none. The small copy is asked once per
    /// album; the cover whole each time, as the core keeps only the last few shown whole.
    /// </summary>
    public Task<string?> CoverPathAsync(string albumId, bool small)
    {
        if (!HasCover(albumId))
        {
            return Task.FromResult<string?>(null);
        }
        if (!small)
        {
            return Quiet(api.CoverPathAsync(albumId, false));
        }
        return covers.GetOrAdd((albumId, small), key => Quiet(api.CoverPathAsync(key.Id, key.Small)));

        static async Task<string?> Quiet(Task<string?> call)
        {
            try
            {
                return await call.ConfigureAwait(false);
            }
            catch (Exception)
            {
                return null;
            }
        }
    }

    // MARK: Playing

    /// <summary>The paths of <paramref name="list"/>, the queue told their names and lengths first (a file's name may say less).</summary>
    private List<string> Hand(IEnumerable<TrackItem> list)
    {
        var items = list.ToList();
        player.RememberTracks(items.Select(i => (i.Path, i.Title, (string?)i.Track.ArtistOf, i.Track.Duration)));
        return [.. items.Select(i => i.Path)];
    }

    private IReadOnlyList<TrackItem> TracksOf(Album album) =>
        [.. index.TracksOf(album).Select(t => trackItems.GetValueOrDefault(t.Path)).OfType<TrackItem>()];

    /// <summary>The album from its first track (or <paramref name="start"/>); the cover leads back to its page.</summary>
    public Task PlayAlbumAsync(AlbumItem album, int start = 0) =>
        player.PlayPathsAsync(Hand(TracksOf(album.Album)), start, new PlayedFrom(PlayedFromKind.Album, album.Id));

    /// <summary>The album in a random order (shuffle goes on).</summary>
    public Task ShuffleAlbumAsync(AlbumItem album) =>
        player.PlayShuffledAsync(Hand(TracksOf(album.Album)), new PlayedFrom(PlayedFromKind.Album, album.Id));

    /// <summary>The album to the end of the queue.</summary>
    public Task EnqueueAlbumAsync(AlbumItem album) => player.EnqueueAsync(Hand(TracksOf(album.Album)));

    /// <summary>
    /// A row picked in a list: the list plays, from that row (TrackTable's <c>onplay(sorted, i)</c>).
    /// <paramref name="source"/>: where in the library it was started (the Tracks section; null: its album).
    /// </summary>
    public Task PlayFromAsync(IReadOnlyList<TrackItem> list, int start, PlayedFrom? source = null) =>
        start < 0 || start >= list.Count ? Task.CompletedTask : player.PlayPathsAsync(Hand(list), start, source);

    /// <summary>Every track listed, in a random order (the Tracks section's Shuffle).</summary>
    public Task ShuffleAsync(IReadOnlyList<TrackItem> list, PlayedFrom? source = null) => player.PlayShuffledAsync(Hand(list), source);

    public Task EnqueueAsync(IReadOnlyList<TrackItem> list) => player.EnqueueAsync(Hand(list));

    // MARK: Going to an album or an artist

    /// <summary>
    /// The album, the artist or the folder of what plays (the Now Playing screen's menu, the bar
    /// at the foot, their covers): its page, its group, its folder, or the albums searched for its
    /// name when it isn't in the library. The filters let it show.
    /// </summary>
    public void Goto(LibraryGoto g)
    {
        if (index.Albums.Count == 0)
        {
            // Not indexed yet (the core's first answer can come before its database is read):
            // done once the albums are there.
            pendingGoto = g;
            return;
        }
        // The folder its file is in, in the Folders section (a file the library doesn't know: its
        // album, if any). Filters that would hide it are switched off.
        if (g.Folder && trackItems.GetValueOrDefault(g.Path) is { } track)
        {
            if (HiResOnly && !track.Track.HiRes)
            {
                HiResOnly = false;
            }
            if (FavOnly && !marks.FavTracks.Contains(track.Path))
            {
                FavOnly = false;
            }
            Query = "";
            OpenAlbum = null;
            FolderPath = FolderPlace.Parent(Format.FilePath(track.Path));
            View = LibView.Folders;
            Recompute();
            return;
        }
        var (album, result) = Library.ResolveGoto(g, index);
        if (album is not null)
        {
            if (HiResOnly && !album.HiRes)
            {
                HiResOnly = false;
            }
            if (FavOnly && !marks.FavAlbums.Contains(album.Id))
            {
                FavOnly = false;
            }
        }
        switch (result)
        {
            case GotoResult.OpenAlbum open when albumItems.GetValueOrDefault(open.Album.Id) is { } item:
                Query = "";
                Open(item);
                break;
            case GotoResult.ShowArtist artist:
                Query = "";
                View = LibView.Artists;
                Group = artist.Name;
                break;
            case GotoResult.Search search:
                View = LibView.Albums;
                Query = search.Text;
                break;
        }
    }

    // MARK: Waiting on the core

    private async Task<T> OnUi<T>(Task<T> call)
    {
        try
        {
            return await call.ConfigureAwait(false);
        }
        finally
        {
            await ui.Resume();
        }
    }

    /// <summary>A folder command: its answer is the status; a failure is the dialog's to say.</summary>
    private async Task FolderCommandAsync(Task<LibraryStatus> call)
    {
        FolderError = null;
        try
        {
            Status = await OnUi(call);
        }
        catch (Exception e)
        {
            FolderError = Strings.ErrorText(PlayerApi.EngineErrorOf(e));
            return;
        }
        // (A scan starts: its progress, then the new albums, come with the next looks.)
        Turn();
    }
}
