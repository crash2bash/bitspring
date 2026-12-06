using System.Text.Json;
using CommunityToolkit.Mvvm.ComponentModel;

namespace BitSpring.Model;

/// <summary>A page over the service's lists: an album or a playlist with its tracks.</summary>
public sealed record StreamPage(SAlbum? Album, SPlaylist? Playlist, IReadOnlyList<STrack> Tracks);

/// <summary>An album tile of a service: "Northern Light", "Clara Voss", "Qobuz", "24/96".</summary>
public sealed record StreamAlbumItem(SAlbum Album, string Service, string Badge)
{
    public string Title => Album.Title;

    public string Artist => Album.Artist;

    public string? Cover => Album.Cover;
}

/// <summary>A track row of a service's page or search: its number, title, artist, length, and whether it streams.</summary>
public sealed record StreamTrackItem(STrack Track, int Index, string Number, string Time, string Badge)
{
    public string Title => Track.Title;

    public string Artist => Track.Artist ?? "";

    public string Album => Track.Album ?? "";

    public bool Streamable => Track.Streamable;
}

/// <summary>A playlist of a service: its name, how many tracks, whose.</summary>
public sealed record StreamPlaylistItem(SPlaylist Playlist, string Facts)
{
    public string Name => Playlist.Name;

    public string? Cover => Playlist.Cover;
}

/// <summary>
/// Qobuz and TIDAL (Streaming.svelte and +page.svelte's part of it; the Apple app's
/// StreamingStore): whether the build has them and who is signed in, the service and section
/// picked (kept under <c>stream.service</c> and <c>stream.tab</c>, as the web UI keeps them), the
/// search and its results, the favourite albums, the playlists, an album or a playlist open, the
/// sign-in with its page, the stream quality, and a copy of a playlist in the app's own.
/// </summary>
/// <remarks>
/// Nothing is asked of a service until the listener opens the section (or the playlists' "Find
/// missing"): <see cref="LoadAsync"/> asks only the core's status, which goes out to no service.
/// A build without the services answers <c>available: false</c>, and the section never appears.
/// </remarks>
public sealed partial class StreamingStore : ObservableObject
{
    private readonly PlayerApi api;
    private readonly PlayerStore player;
    private readonly UiSettings settings;
    private readonly IUiDispatcher ui;
    private IDisposable? events;
    /// <summary>What the lists were loaded for: another service or account, and they are the old one's.</summary>
    private (string Service, bool SignedIn, string? User)? shownFor;
    private int request;
    private StreamTab? loadingTab;
    private Task? loadingTask;
    private bool visible;

    public StreamingStore(PlayerApi api, PlayerStore player, UiSettings settings, IUiDispatcher ui)
    {
        this.api = api;
        this.player = player;
        this.settings = settings;
        this.ui = ui;
        string picked = settings.String("stream.service", "qobuz");
        Service = Streaming.Services.Contains(picked) ? picked : "qobuz";
        Tab = Streaming.ParseTab(settings.String("stream.tab", "search"));
        player.PropertyChanged += (_, e) =>
        {
            if (e.PropertyName == nameof(PlayerStore.Strings))
            {
                Words();
            }
        };
    }

    private Strings S => player.Strings;

    /// <summary>Null until the core has answered.</summary>
    [ObservableProperty]
    public partial StreamingStatus? Status { get; private set; }

    [ObservableProperty]
    public partial string Service { get; private set; }

    [ObservableProperty]
    public partial StreamTab Tab { get; private set; }

    [ObservableProperty]
    public partial string Query { get; set; } = "";

    [ObservableProperty]
    public partial StreamSearch? Results { get; private set; }

    [ObservableProperty]
    public partial IReadOnlyList<SAlbum>? Favorites { get; private set; }

    [ObservableProperty]
    public partial IReadOnlyList<SPlaylist>? Playlists { get; private set; }

    /// <summary>The album or playlist open over the lists.</summary>
    [ObservableProperty]
    [NotifyPropertyChangedFor(nameof(IsOpen), nameof(OpenTitle), nameof(OpenArtist), nameof(HasOpenArtist), nameof(OpenCover), nameof(OpenIsPlaylist))]
    public partial StreamPage? Open { get; private set; }

    // (What the UI binds to, as plain values: a compiled binding never passes a value gone back
    // to null on to its function.)

    /// <summary>A page is open.</summary>
    public bool IsOpen => Open is not null;

    /// <summary>The page open's title: the album's, or the playlist's name; "" with none.</summary>
    public string OpenTitle => Open?.Album?.Title ?? Open?.Playlist?.Name ?? "";

    public string OpenArtist => Open?.Album?.Artist ?? "";

    public bool HasOpenArtist => OpenArtist.Length > 0;

    public string? OpenCover => Open?.Album?.Cover ?? Open?.Playlist?.Cover;

    /// <summary>The page open is a playlist (it can be saved to the listener's own).</summary>
    public bool OpenIsPlaylist => Open?.Playlist is not null;

    /// <summary>The quality key's words: "up to 24/192".</summary>
    public string QualityText => S.T($"stream.q.{Status?.Quality ?? "max"}");

    /// <summary>Who is signed in (the account menu's first line): the user, else the service; "" with no account.</summary>
    public string AccountLine => Account?.User is { Length: > 0 } user ? user : Account is { } a ? Streaming.ServiceName(a.Service) : "";

    [ObservableProperty]
    public partial bool Loading { get; private set; }

    [ObservableProperty]
    public partial bool Importing { get; private set; }

    /// <summary>The last command's failure, in words.</summary>
    [ObservableProperty]
    public partial string? Error { get; private set; }

    /// <summary>"“Focus” is now in Library → Playlists (3 tracks)." until hidden.</summary>
    [ObservableProperty]
    public partial string? Note { get; private set; }

    /// <summary>A sign-in waits for its page.</summary>
    [ObservableProperty]
    public partial bool SigningIn { get; private set; }

    /// <summary>The sign-in page to show (the core waits for its answer): a window of the app's own.</summary>
    [ObservableProperty]
    public partial LoginPage? Login { get; private set; }

    // What the screen shows, worded.

    [ObservableProperty]
    public partial IReadOnlyList<StreamAlbumItem> AlbumTiles { get; private set; } = [];

    [ObservableProperty]
    public partial IReadOnlyList<StreamTrackItem> TrackRows { get; private set; } = [];

    [ObservableProperty]
    public partial IReadOnlyList<StreamPlaylistItem> PlaylistRows { get; private set; } = [];

    /// <summary>"Favourite albums", the heading of what is shown.</summary>
    [ObservableProperty]
    public partial string Heading { get; private set; } = "";

    /// <summary>"10 albums on Qobuz"</summary>
    [ObservableProperty]
    public partial string HeadingFacts { get; private set; } = "";

    /// <summary>What the section says when it shows nothing ("No favourite albums on Qobuz yet."); null when it shows something.</summary>
    [ObservableProperty]
    public partial string? Nothing { get; private set; }

    /// <summary>"Your Qobuz plan has no lossless…" (the account's note).</summary>
    [ObservableProperty]
    [NotifyPropertyChangedFor(nameof(ShowsAccountNote))]
    public partial string? AccountNote { get; private set; }

    /// <summary>The account's note is on show: signed in, with a note (a plain yes/no for the UI's bindings).</summary>
    public bool ShowsAccountNote => SignedIn && !string.IsNullOrEmpty(AccountNote);

    /// <summary>The page open: "2021, Jazz, 6 tracks, 34 min" or "4 tracks, Qobuz"; its badge "Qobuz 24/96".</summary>
    [ObservableProperty]
    public partial string OpenFacts { get; private set; } = "";

    [ObservableProperty]
    public partial string OpenBadge { get; private set; } = "";

    /// <summary>The build has the services.</summary>
    public bool Available => Allowed && Status?.Available == true;

    /// <summary>
    /// This build of the app may show the services (false for the Microsoft Store's: no section,
    /// no service named anywhere, whatever the core says).
    /// </summary>
    public bool Allowed { get; init; } = true;

    public StreamingAccount? Account => Status?.Accounts.FirstOrDefault(a => a.Service == Service);

    public bool SignedIn => Account?.SignedIn == true;

    /// <summary>The services signed in to, in the switch's order.</summary>
    public IReadOnlyList<string> SignedInServices =>
        [.. Streaming.Services.Where(s => Status?.Accounts.Any(a => a.Service == s && a.SignedIn) == true)];

    public string ServiceName => Streaming.ServiceName(Service);

    partial void OnStatusChanged(StreamingStatus? value)
    {
        OnPropertyChanged(nameof(Available));
        OnPropertyChanged(nameof(Account));
        OnPropertyChanged(nameof(SignedIn));
        OnPropertyChanged(nameof(ShowsAccountNote));
        OnPropertyChanged(nameof(SignedInServices));
        OnPropertyChanged(nameof(QualityText));
        OnPropertyChanged(nameof(AccountLine));
    }

    partial void OnServiceChanged(string value)
    {
        OnPropertyChanged(nameof(Account));
        OnPropertyChanged(nameof(SignedIn));
        OnPropertyChanged(nameof(ShowsAccountNote));
        OnPropertyChanged(nameof(ServiceName));
        OnPropertyChanged(nameof(AccountLine));
    }

    // MARK: Following the core

    /// <summary>The core's sign-in pages from now on, and its status (no service is asked).</summary>
    public async Task LoadAsync()
    {
        events ??= api.Subscribe(e =>
        {
            if (e.Name == "streaming-login")
            {
                LoginPage? page = null;
                try
                {
                    page = JsonSerializer.Deserialize(e.PayloadJson, ModelJson.Default.LoginPage);
                }
                catch (JsonException)
                {
                    // Not a page: nothing to show.
                }
                if (page is not null)
                {
                    ui.Post(() =>
                    {
                        if (SigningIn)
                        {
                            Login = page;
                        }
                    });
                }
            }
        });
        await RefreshAsync();
    }

    /// <summary>The status again (after a sign-in, a sign-out, a change of quality).</summary>
    public async Task RefreshAsync()
    {
        StreamingStatus status;
        try
        {
            // (A build without the services, the Store's, never asks: its core has none either.)
            status = Allowed ? await OnUi(api.StreamingStatusAsync()) : new StreamingStatus { Available = false };
        }
        catch (Exception)
        {
            // (No answer: as a build without the services, the section stays away.)
            status = new StreamingStatus { Available = false };
        }
        Status = status;
        Follow();
        Words();
    }

    /// <summary>The section is on screen: its lists are asked for only from then on.</summary>
    public void SetVisible(bool on)
    {
        visible = on;
        if (on)
        {
            _ = LoadTabAsync();
        }
    }

    /// <summary>Another service or account: its lists go, and answers still on their way are dropped.</summary>
    private void Follow()
    {
        var key = (Service, SignedIn, Account?.User);
        if (key == shownFor)
        {
            return;
        }
        shownFor = key;
        CancelRequest();
        Results = null;
        Favorites = null;
        Playlists = null;
        Open = null;
        Error = null;
        if (SignedIn && visible)
        {
            _ = LoadTabAsync();
        }
    }

    public void PickService(string next)
    {
        if (!Streaming.Services.Contains(next) || next == Service || SigningIn)
        {
            return;
        }
        Service = next;
        settings.Put("stream.service", next);
        Follow();
        Words();
    }

    public void PickTab(StreamTab next)
    {
        CancelRequest();
        Tab = next;
        settings.Put("stream.tab", next.Name());
        Open = null;
        Error = null;
        Words();
        _ = LoadTabAsync();
    }

    private void CancelRequest()
    {
        request++;
        loadingTab = null;
        loadingTask = null;
        Loading = false;
    }

    /// <summary>A catalogue command: the newest asked for wins; its failure is said.</summary>
    private Task ReadAsync<T>(Func<Task<T>> operation, Action<T> apply)
    {
        CancelRequest();
        Loading = true;
        Error = null;
        int mine = request;
        var task = Run();
        loadingTask = task;
        return task;

        async Task Run()
        {
            try
            {
                var result = await OnUi(operation());
                if (mine != request)
                {
                    return;
                }
                apply(result);
            }
            catch (Exception e)
            {
                if (mine != request)
                {
                    return;
                }
                Error = S.ErrorText(PlayerApi.EngineErrorOf(e));
            }
            Loading = false;
            loadingTab = null;
            loadingTask = null;
            Words();
        }
    }

    /// <summary>The section picked, fetched once (a request already running for it is shared).</summary>
    public Task LoadTabAsync()
    {
        if (!SignedIn)
        {
            return Task.CompletedTask;
        }
        if (loadingTab == Tab && loadingTask is { } running)
        {
            return running;
        }
        string service = Service;
        Task task;
        switch (Tab)
        {
            case StreamTab.Favorites when Favorites is null:
                task = ReadAsync(() => api.StreamingFavoritesAsync(service), list => Favorites = list);
                break;
            case StreamTab.Playlists when Playlists is null:
                task = ReadAsync(() => api.StreamingPlaylistsAsync(service), list => Playlists = list);
                break;
            default:
                return Task.CompletedTask;
        }
        loadingTab = Tab;
        return task;
    }

    /// <summary>The search as typed, on the service picked.</summary>
    public Task SearchAsync()
    {
        string q = Query.Trim();
        if (q.Length == 0 || !SignedIn)
        {
            return Task.CompletedTask;
        }
        if (Tab != StreamTab.Search)
        {
            Tab = StreamTab.Search;
            settings.Put("stream.tab", StreamTab.Search.Name());
        }
        Open = null;
        Results = null;
        string service = Service;
        return ReadAsync(() => api.StreamingSearchAsync(service, q), found => Results = found);
    }

    public Task OpenAlbumAsync(SAlbum album)
    {
        if (!SignedIn)
        {
            return Task.CompletedTask;
        }
        string service = Service;
        return ReadAsync(() => api.StreamingAlbumAsync(service, album.Id), page => Open = new StreamPage(page.Album, null, page.Tracks));
    }

    public Task OpenPlaylistAsync(SPlaylist playlist)
    {
        if (!SignedIn)
        {
            return Task.CompletedTask;
        }
        string service = Service;
        return ReadAsync(() => api.StreamingPlaylistAsync(service, playlist.Id), page =>
        {
            var shown = playlist with
            {
                Name = page.Playlist.Name.Length > 0 ? page.Playlist.Name : playlist.Name,
                Cover = page.Playlist.Cover ?? playlist.Cover,
                Owner = page.Playlist.Owner ?? playlist.Owner,
                TrackCount = page.Tracks.Count,
            };
            Open = new StreamPage(null, shown, page.Tracks);
        });
    }

    /// <summary>Back from the page to the lists.</summary>
    public void Back()
    {
        CancelRequest();
        Open = null;
    }

    partial void OnOpenChanged(StreamPage? value) => Words();

    partial void OnResultsChanged(StreamSearch? value) => Words();

    partial void OnFavoritesChanged(IReadOnlyList<SAlbum>? value) => Words();

    partial void OnPlaylistsChanged(IReadOnlyList<SPlaylist>? value) => Words();

    private void Words()
    {
        var s = S;
        OnPropertyChanged(nameof(QualityText));
        string name = ServiceName;
        Heading = s.T($"stream.{Tab.Name()}");
        AccountNote = Account?.Note is { } note ? s.T($"stream.note.{note}") : null;
        IReadOnlyList<SAlbum> albums = [];
        IReadOnlyList<STrack> tracks = [];
        IReadOnlyList<SPlaylist> lists = [];
        HeadingFacts = "";
        Nothing = null;
        if (Open is { } page)
        {
            tracks = page.Tracks;
            if (page.Album is { } a)
            {
                OpenFacts = s.List(a.Year, a.Genre, s.Tn("lib.nTracks", page.Tracks.Count), a.Duration > 0 ? s.LongDuration(a.Duration) : null);
                OpenBadge = s.StreamBadge(a.Service ?? Service, a.Bits, a.Rate, a.HiRes);
            }
            else if (page.Playlist is { } p)
            {
                OpenFacts = s.List(p.Owner, s.Tn("lib.nTracks", page.Tracks.Count), name);
                OpenBadge = name;
            }
        }
        else
        {
            OpenFacts = OpenBadge = "";
            switch (Tab)
            {
                case StreamTab.Favorites:
                    albums = Favorites ?? [];
                    if (Favorites is not null)
                    {
                        HeadingFacts = s.List(s.Tn("lib.nAlbums", albums.Count), name);
                        Nothing = albums.Count == 0 ? s.T("stream.noFavorites", ("service", name)) : null;
                    }
                    break;
                case StreamTab.Playlists:
                    lists = Playlists ?? [];
                    if (Playlists is not null)
                    {
                        HeadingFacts = name;
                        Nothing = lists.Count == 0 ? s.T("stream.noPlaylists", ("service", name)) : null;
                    }
                    break;
                default:
                    albums = Results?.Albums ?? [];
                    tracks = Results?.Tracks ?? [];
                    Nothing = Results is null ? s.T("stream.searchHint", ("service", name))
                        : albums.Count + tracks.Count == 0 ? s.T("lib.nothingFor", ("q", Query.Trim()))
                        : null;
                    break;
            }
        }
        AlbumTiles = [.. albums.Select(a => new StreamAlbumItem(a, Streaming.ServiceName(a.Service ?? Service), s.StreamBadge(null, a.Bits, a.Rate, a.HiRes).Trim()))];
        TrackRows = [.. tracks.Select((t, i) => new StreamTrackItem(t, i, s.Num(t.TrackNumber ?? i + 1), Format.Clock(t.Duration), s.StreamBadge(null, t.Bits, t.Rate, t.HiRes).Trim()))];
        PlaylistRows = [.. lists.Select(p => new StreamPlaylistItem(p, s.List(p.Owner, s.Tn("lib.nTracks", p.TrackCount))))];
    }

    // MARK: Playing (only what streams; the queue skips nothing it is given)

    private List<string> Hand(IEnumerable<STrack> list)
    {
        var tracks = list.ToList();
        player.RememberTracks(tracks.Select(t => (t.Uri, t.Title, t.Artist, t.Duration)));
        return [.. tracks.Select(t => t.Uri)];
    }

    public Task PlayAsync(IReadOnlyList<STrack> list, int from = 0)
    {
        if (from < 0 || from >= list.Count || !list[from].Streamable)
        {
            return Task.CompletedTask;
        }
        var playable = list.Where(t => t.Streamable).ToList();
        int start = list.Take(from).Count(t => t.Streamable);
        return player.PlayPathsAsync(Hand(playable), start);
    }

    public Task ShuffleAsync(IReadOnlyList<STrack> list)
    {
        var playable = list.Where(t => t.Streamable).ToList();
        return playable.Count == 0 ? Task.CompletedTask : player.PlayShuffledAsync(Hand(playable));
    }

    public Task EnqueueAsync(IReadOnlyList<STrack> list)
    {
        var playable = list.Where(t => t.Streamable).ToList();
        return playable.Count == 0 ? Task.CompletedTask : player.EnqueueAsync(Hand(playable));
    }

    // MARK: Signing in and out

    /// <summary>
    /// The service's sign-in page opens (the <c>streaming-login</c> event, shown in a window of
    /// the app's own); this waits until the page answers, is closed, or the service finishes by
    /// itself. A closed page is no error. The page goes when the core has answered, however it ended.
    /// </summary>
    public async Task SignInAsync()
    {
        if (SigningIn)
        {
            return;
        }
        SigningIn = true;
        Error = null;
        string service = Service;
        try
        {
            await OnUi(api.StreamingLoginAsync(service));
            shownFor = null;
        }
        catch (Exception e)
        {
            var error = PlayerApi.EngineErrorOf(e);
            if (error.Code != "signInCancelled")
            {
                Error = S.ErrorText(error);
            }
        }
        finally
        {
            SigningIn = false;
            Login = null;
        }
        await RefreshAsync();
    }

    /// <summary>The sign-in page went to the address the sign-in waits for.</summary>
    public Task LoginRedirectedAsync(string url) => Quietly(api.StreamingLoginResultAsync(url));

    /// <summary>The sign-in page was closed by the listener: the sign-in is given up.</summary>
    public Task LoginClosedAsync()
    {
        Login = null;
        return Quietly(api.StreamingLoginResultAsync(null));
    }

    public async Task SignOutAsync()
    {
        await Quietly(api.StreamingLogoutAsync(Service));
        await RefreshAsync();
    }

    public async Task SetQualityAsync(string quality)
    {
        await Quietly(api.StreamingSetQualityAsync(quality));
        await RefreshAsync();
    }

    /// <summary>A copy of the service's playlist in the app's own playlists ("Save to my playlists").</summary>
    public async Task<Imported?> ImportPlaylistAsync(SPlaylist p)
    {
        if (Importing)
        {
            return null;
        }
        string service = Service;
        Importing = true;
        Error = null;
        try
        {
            var made = await OnUi(api.StreamingImportPlaylistAsync(service, p.Id));
            // (Said where it was asked: not over another service switched to meanwhile. The copy
            // is made all the same, and the playlists show it.)
            if (Service == service)
            {
                Note = S.Tn("stream.savedCopy", made.Total, ("name", made.Name));
            }
            return made;
        }
        catch (Exception e)
        {
            if (Service == service)
            {
                Error = S.ErrorText(PlayerApi.EngineErrorOf(e));
            }
            return null;
        }
        finally
        {
            Importing = false;
        }
    }

    public void HideNote() => Note = null;

    public void HideError() => Error = null;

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

    private async Task Quietly(Task call)
    {
        try
        {
            await call.ConfigureAwait(false);
        }
        catch (Exception)
        {
            // The status read next says how things stand.
        }
        await ui.Resume();
    }
}
