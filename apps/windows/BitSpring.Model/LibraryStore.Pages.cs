using CommunityToolkit.Mvvm.ComponentModel;

namespace BitSpring.Model;

/// <summary>
/// A folder of the Folders section as shown: the folder (null: the list of library folders), what
/// is in it (or what a search below it found: <paramref name="Searching"/>), the way down to it.
/// </summary>
public sealed record FolderView(FolderNode? Node, IReadOnlyList<FolderItem> Rows, IReadOnlyList<TrackItem> Tracks, IReadOnlyList<FolderNode> Chain, bool Searching);

// The album page and the Folders section (Library.svelte's album view; Android's FoldersPage).
public sealed partial class LibraryStore
{
    // MARK: The album page

    /// <summary>The album whose page is open; null: the section's list.</summary>
    [ObservableProperty]
    [NotifyPropertyChangedFor(nameof(OpenTitle), nameof(OpenArtist), nameof(OpenId), nameof(OpenHiRes), nameof(OpenCoverName))]
    public partial AlbumItem? OpenAlbum { get; private set; }

    // (Plain values for the UI's bindings, which never pass a value gone back to null on to a function.)

    public string OpenTitle => OpenAlbum?.Title ?? "";

    public string OpenArtist => OpenAlbum?.Artist ?? "";

    public string? OpenId => OpenAlbum?.Id;

    /// <summary>The album open is hi-res (its format line is brighter).</summary>
    public bool OpenHiRes => OpenAlbum?.Album.HiRes == true;

    /// <summary>The open album's cover for a screen reader: "Cover of Strings in Winter".</summary>
    public string OpenCoverName => OpenAlbum is { } a ? Strings.T("common.cover", ("album", a.Title)) : "";

    /// <summary>Its tracks, in play order.</summary>
    [ObservableProperty]
    public partial IReadOnlyList<TrackItem> AlbumTracks { get; private set; } = [];

    /// <summary>"2021, Chamber, 5 tracks, 27 min"</summary>
    [ObservableProperty]
    public partial string AlbumFacts { get; private set; } = "";

    /// <summary>"FLAC, 24/192 kHz, hi-res"</summary>
    [ObservableProperty]
    public partial string AlbumFormat { get; private set; } = "";

    /// <summary>"DR 13, loudness range 9 LU" once the album was measured whole, else empty.</summary>
    [ObservableProperty]
    public partial string AlbumDynamics { get; private set; } = "";

    /// <summary>The album carries the listener's heart.</summary>
    [ObservableProperty]
    public partial bool AlbumFavorite { get; private set; }

    /// <summary>Where its files are: the folder that holds them all ("" with none: they are in more than one library folder).</summary>
    [ObservableProperty]
    public partial string AlbumPlace { get; private set; } = "";

    /// <summary>That folder when it can be left out of the library: inside a library folder, not one itself (those are the music folders dialog's). Null: nothing to offer.</summary>
    [ObservableProperty]
    [NotifyPropertyChangedFor(nameof(HasAlbumFolder))]
    public partial FolderNode? AlbumFolder { get; private set; }

    public bool HasAlbumFolder => AlbumFolder is not null;

    /// <summary>The name of the section the album was opened from, the breadcrumb's first step ("Albums").</summary>
    [ObservableProperty]
    public partial string AlbumCrumb { get; private set; } = "";

    partial void OnOpenAlbumChanged(AlbumItem? value) => RefreshAlbumPage();

    /// <summary>The album's page.</summary>
    public void Open(AlbumItem album) => OpenAlbum = album;

    /// <summary>Back to the section's list.</summary>
    public void CloseAlbum() => OpenAlbum = null;

    private void RefreshAlbumPage()
    {
        var s = Strings;
        AlbumCrumb = s.T(View == LibView.Playlists ? "lib.albums" : $"lib.{View.Name()}");
        if (OpenAlbum is not { } open)
        {
            AlbumTracks = [];
            AlbumFacts = AlbumFormat = AlbumDynamics = "";
            AlbumFavorite = false;
            AlbumFolder = null;
            AlbumPlace = "";
            QualityWords();
            RipWords();
            return;
        }
        AlbumTracks = TracksOf(open.Album);
        AlbumFacts = s.AlbumFacts(open.Album);
        AlbumFormat = s.AlbumFormat(open.Album);
        AlbumDynamics = s.DynamicsLine(albumDynamics.GetValueOrDefault(open.Id));
        AlbumFavorite = marks.FavAlbums.Contains(open.Id);
        var place = FolderHolding([.. AlbumTracks.Select(t => t.Path)]);
        AlbumPlace = place?.Path ?? "";
        AlbumFolder = place?.Parent is not null ? place : null;
        QualityOnOpen();
        RipOnOpen();
    }

    /// <summary>The heart beside the album's title.</summary>
    public Task ToggleAlbumFavoriteAsync()
    {
        if (OpenAlbum is not { } open)
        {
            return Task.CompletedTask;
        }
        // (The marks' Changed brings the heart and the lists round.)
        return player.Marks.SetAlbumFavoriteAsync(open.Id, !AlbumFavorite);
    }

    /// <summary>The folder the album open is in, in the Folders section.</summary>
    public void ShowInFolders()
    {
        if (OpenAlbum is not { } open || FolderHolding(index.TracksOf(open.Album).Select(t => t.Path).ToList()) is not { } folder)
        {
            return;
        }
        Query = "";
        OpenAlbum = null;
        FolderPath = folder.Path;
        View = LibView.Folders;
        Recompute();
    }

    /// <summary>The deepest folder of the tree holding every one of <paramref name="paths"/>.</summary>
    private FolderNode? FolderHolding(IReadOnlyList<string> paths)
    {
        var folder = paths.Count > 0 ? tree.FolderOf(paths[0]) : null;
        while (folder is not null && !paths.All(p => FolderPlace.IsInside(Format.FilePath(p), folder.Path)))
        {
            folder = folder.Parent;
        }
        return folder;
    }

    // MARK: The Folders section

    /// <summary>
    /// The folder walked to (null: where the section starts). Kept between visits and launches
    /// (<c>lib.folder</c>, as on Android and the Mac): a folder gone meanwhile shows the nearest
    /// one above it.
    /// </summary>
    [ObservableProperty]
    public partial string? FolderPath { get; private set; }

    partial void OnFolderPathChanged(string? value) => settings.Put("lib.folder", value ?? "");

    /// <summary>
    /// The order of each folder's own tracks (<c>lib.folderSort</c>, as on Android): the files by
    /// name, or as the Tracks list sorts them. The list, Play all, Shuffle, Add to queue and Add to
    /// playlist all take them in it.
    /// </summary>
    [ObservableProperty]
    public partial FolderSort FolderSort { get; set; }

    partial void OnFolderSortChanged(FolderSort value)
    {
        settings.Put("lib.folderSort", value.Name());
        Recompute();
    }

    /// <summary>The folder shown; null: the list of library folders (several of them).</summary>
    [ObservableProperty]
    public partial FolderNode? Folder { get; private set; }

    /// <summary>The folders in it (or found by the search).</summary>
    [ObservableProperty]
    public partial IReadOnlyList<FolderItem> FolderRows { get; private set; } = [];

    /// <summary>The tracks right in it (or found by the search), in <see cref="FolderSort"/>'s order.</summary>
    [ObservableProperty]
    public partial IReadOnlyList<TrackItem> FolderTracks { get; private set; } = [];

    /// <summary>The folders from the top down to the one shown, for the path bar.</summary>
    [ObservableProperty]
    public partial IReadOnlyList<FolderNode> FolderChain { get; private set; } = [];

    /// <summary>The path bar's facts of the folder shown: "3 folders, 14 tracks, 1 h 12 min".</summary>
    [ObservableProperty]
    public partial string FolderFacts { get; private set; } = "";

    /// <summary>A search is looking below the folder shown: its finds come from anywhere below (the files say their album).</summary>
    [ObservableProperty]
    public partial bool FolderSearching { get; private set; }

    /// <summary>There is a level above (the start has none).</summary>
    [ObservableProperty]
    public partial bool CanGoUp { get; private set; }

    /// <summary>Into <paramref name="path"/> (null: the start).</summary>
    public void OpenFolder(string? path)
    {
        Query = "";
        FolderPath = path;
        Recompute();
    }

    /// <summary>Up one level.</summary>
    public void FolderUp()
    {
        if (Folder is { } f && CanGoUp)
        {
            OpenFolder(f == tree.Start ? null : f.Parent?.Path);
        }
    }

    /// <summary>Every track in the folder shown and below, in the order shown (its Play all, its Shuffle).</summary>
    public IReadOnlyList<TrackItem> FolderAllTracks() => Folder is { } f ? AllTracksOf(f) : [];

    /// <summary>Every track in <paramref name="folder"/> and below, in the order shown: the folders first, each folder's own tracks in <see cref="FolderSort"/>'s order.</summary>
    public IReadOnlyList<TrackItem> AllTracksOf(FolderNode folder)
    {
        var (sort, order) = (FolderSort, index.Order);
        return [.. folder.AllTracks(own => FolderSorts.SortFolderTracks(own, sort, order)).Select(t => trackItems.GetValueOrDefault(t.Path)).OfType<TrackItem>()];
    }

    /// <summary>The album page <paramref name="folder"/>'s "Open the album" opens: its one album, if the library has it.</summary>
    public AlbumItem? AlbumOf(FolderNode folder) => folder.AlbumId is { } id ? albumItems.GetValueOrDefault(id) : null;

    /// <summary>Everything below a folder, in the order shown, played, then the next folder (<see cref="PlayerStore.FolderPlayOn"/>); the cover leads back to the folder.</summary>
    public Task PlayFolderAsync(FolderNode folder) =>
        player.PlayPathsAsync(Hand(AllTracksOf(folder)), 0, new PlayedFrom(PlayedFromKind.Folder, folder.Path), playOn: true);

    public Task ShuffleFolderAsync(FolderNode folder) =>
        player.PlayShuffledAsync(Hand(AllTracksOf(folder)), new PlayedFrom(PlayedFromKind.Folder, folder.Path));

    public Task EnqueueFolderAsync(FolderNode folder) => player.EnqueueAsync(Hand(AllTracksOf(folder)));

    /// <summary>
    /// A file of the Folders section played (a double click, Return): the files listed (the open
    /// folder's, or a search's finds) from that one, the cover leading back to the open folder
    /// (from a search through every library folder: the track's own). The open folder's go on into
    /// the next folder; a search's finds end with the last of them.
    /// </summary>
    public Task PlayInFolderAsync(IReadOnlyList<TrackItem> list, int start)
    {
        if (start < 0 || start >= list.Count)
        {
            return Task.CompletedTask;
        }
        string? home = Folder?.Path ?? tree.FolderOf(list[start].Path)?.Path;
        return player.PlayPathsAsync(Hand(list), start, home is not null ? new PlayedFrom(PlayedFromKind.Folder, home) : null, playOn: !FolderSearching);
    }

    /// <summary>
    /// "Don't show this folder" (the Folders section's menu, the album page's): skipped, with
    /// everything in it, as the music folders dialog skips one; the section steps out of it if it
    /// was inside, and the page of an album in it closes.
    /// </summary>
    public async Task SkipFolderAsync(FolderNode folder)
    {
        string? parent = folder.Parent?.Path;
        string? shown = OpenAlbum?.Id;
        bool within = AlbumPlace.Length > 0 && FolderPlace.IsInside(AlbumPlace, folder.Path);
        await FolderCommandAsync(api.LibrarySkipFolderAsync(folder.Path));
        if (FolderError is not null)
        {
            return;
        }
        // (The scan that takes the album out of the library comes later.)
        if (within && OpenAlbum?.Id == shown)
        {
            CloseAlbum();
        }
        if (FolderPath is { } open && FolderPlace.IsInside(open, folder.Path))
        {
            FolderPath = parent;
            Recompute();
        }
    }

    private static FolderView MakeFolder(Strings s, FolderTree shown, string? path, string term, IReadOnlyDictionary<string, TrackItem> rows, FolderSort sort, TextOrder order)
    {
        var node = shown.Nearest(path);
        IEnumerable<FolderNode> folders;
        IReadOnlyList<LibTrack> tracks;
        if (term.Length > 0)
        {
            (var found, var hits) = shown.Search(node, term);
            (folders, tracks) = (found, hits);
        }
        else
        {
            folders = node?.Folders ?? shown.Roots;
            tracks = node?.Tracks ?? [];
        }
        // A library folder in the list of them by its whole path (two can share a name); one inside, by its name.
        List<FolderItem> items = [.. folders.Select(f => new FolderItem(f, f.Parent is null && node is null ? f.Path : f.Name, s.FolderFacts(f)))];
        // In the order chosen (the files by name, unless another is), the one Play all plays them in.
        List<TrackItem> files = [.. FolderSorts.SortFolderTracks(tracks, sort, order).Select(t => rows.GetValueOrDefault(t.Path)).OfType<TrackItem>()];
        return new FolderView(node, items, files, node?.Chain() ?? [], term.Length > 0);
    }

    private void ShowFolder(FolderView? view)
    {
        Folder = view?.Node;
        FolderRows = view?.Rows ?? [];
        FolderTracks = view?.Tracks ?? [];
        FolderChain = view?.Chain ?? [];
        FolderFacts = view?.Node is { } node ? Strings.List(Strings.FolderFacts(node), Strings.LongDuration(node.Duration)) : "";
        FolderSearching = view?.Searching == true;
        CanGoUp = view?.Node is { } n && n != tree.Start && (n.Parent is not null || tree.Roots.Count > 1);
        MarkPlayingFolders();
    }

    /// <summary>The folder rows holding the track on show say so.</summary>
    private void MarkPlayingFolders()
    {
        string? file = currentPath is { } p ? Format.FilePath(p) : null;
        foreach (var row in FolderRows)
        {
            row.IsPlaying = file is not null && FolderPlace.IsInside(file, row.Path);
        }
    }
}
