using System.Collections.Concurrent;
using CommunityToolkit.Mvvm.ComponentModel;

namespace BitSpring.Model;

/// <summary>A media server or a computer as the list shows it: its name, what it is, where, and "Offline" for a saved one not seen now.</summary>
public sealed record NetServerItem(NetServer Server, string KindName, string Badge)
{
    public string Name => Server.Name;

    public string Detail => Server.Detail;

    public bool IsComputer => Server.IsComputer;

    public bool Online => Server.Online;

    /// <summary>A saved server: it can be forgotten.</summary>
    public bool Saved => Server.Saved;

    /// <summary>A saved computer: it can be signed in to anew, with another user name and password.</summary>
    public bool CanChangeSignIn => Saved && IsComputer;
}

/// <summary>A folder of a server: its title, whose it is and its picture when the server names them (an album of a media server), and whether it is pinned above the servers.</summary>
public sealed record NetFolderItem(NetEntry Entry, bool Pinned = false)
{
    public string Title => Entry.Title;

    public string Artist => Entry.Artist ?? Entry.AlbumArtist ?? "";

    public string? Art => Entry.Art;

    public bool HasArt => Entry.Art is not null;
}

/// <summary>A track of a folder: its number, title, artist, album, format badge ("FLAC 24/96") and length ("" when the server doesn't say).</summary>
public sealed record NetTrackItem(NetEntry Entry, int Index, string Number, string Time, string Badge)
{
    public string Title => Entry.Title;

    public string Artist => Entry.Artist ?? "";

    public string Album => Entry.Album ?? "";
}

/// <summary>
/// The sign-in form asked for: a computer's address, user name and password, its shared folder
/// and name. <see cref="Host"/> empty: "Add a computer"; else the computer that wants a user name
/// and password (or refused the ones it had, or is to have others), filled in. <see cref="Share"/>:
/// the shared folder that was being opened (a computer that hides its list of shares needs it named).
/// </summary>
public sealed record NetSignIn(string Host, string? Name = null, string? Share = null)
{
    public bool IsNew => Host.Length == 0;
}

/// <summary>
/// The Network section (docs/network-sources.md; the twin of <see cref="StreamingStore"/> in shape):
/// the media servers and computers known and found, a server's folders walked down and back up,
/// their tracks played where they are (the queue gets their addresses as paths), the sign-in a
/// computer asks for, and the pictures the entries name, fetched only for what is on screen and
/// kept for the session. Every build has it (the Store's too).
/// </summary>
/// <remarks>
/// Nothing goes out to the network until the section is opened (<see cref="SetVisible"/>): then
/// the servers known at once (<c>network_servers</c>), and a search for more (<c>network_discover</c>,
/// about 3 s), as on every later opening and on "Search again".
/// </remarks>
public sealed partial class NetworkStore : ObservableObject
{
    /// <summary>A folder walked into: what <c>network_browse</c> was asked for, its title, and its entries once they came.</summary>
    private sealed record Level(string? Folder, string Title, string? Art)
    {
        public IReadOnlyList<NetEntry>? Entries { get; set; }

        /// <summary>Where its list was scrolled to when a folder in it was opened: going back up lands there.</summary>
        public double Place { get; set; }
    }

    private readonly PlayerApi api;
    private readonly PlayerStore player;
    private readonly UiSettings settings;
    private readonly IUiDispatcher ui;
    private readonly List<Level> levels = [];
    private readonly ConcurrentDictionary<string, Task<string?>> art = new();
    /// <summary>What the pictures kept may come to (characters of data: URLs).</summary>
    private const long ArtBudget = 48L << 20;
    private readonly ConcurrentQueue<(string Key, int Size)> artOrder = new();
    private long artSize;
    private int request;
    private bool listed;

    /// <summary>The section over <paramref name="api"/>, playing through <paramref name="player"/>, the order of a folder's tracks and the folders pinned kept in <paramref name="settings"/> (<c>net.sort</c>, <c>net.pins</c>).</summary>
    public NetworkStore(PlayerApi api, PlayerStore player, UiSettings settings, IUiDispatcher ui)
    {
        this.api = api;
        this.player = player;
        this.settings = settings;
        this.ui = ui;
        // (An order a media server can't have, by quality, is its own.)
        var kept = FolderSorts.Of(settings.String("net.sort", "name"));
        Sort = FolderSorts.Network.Contains(kept) ? kept : FolderSort.Name;
        Pins = NetPins.Of(settings.Raw("net.pins"));
        player.PropertyChanged += (_, e) =>
        {
            if (e.PropertyName == nameof(PlayerStore.Strings))
            {
                Words();
            }
        };
        Words();
    }

    private Strings S => player.Strings;

    /// <summary>The media servers and computers known, saved ones and those found, in the core's order.</summary>
    [ObservableProperty]
    public partial IReadOnlyList<NetServer> Servers { get; private set; } = [];

    /// <summary>Looking for servers on the network (the list's spinner).</summary>
    [ObservableProperty]
    public partial bool Searching { get; private set; }

    /// <summary>The server whose folders are shown; null: the list of servers.</summary>
    [ObservableProperty]
    [NotifyPropertyChangedFor(nameof(IsOpen))]
    public partial NetServer? Open { get; private set; }

    /// <summary>A server is open (a plain yes/no for the UI's bindings).</summary>
    public bool IsOpen => Open is not null;

    /// <summary>The folder shown is being read.</summary>
    [ObservableProperty]
    public partial bool Loading { get; private set; }

    /// <summary>The last command's failure, in words.</summary>
    [ObservableProperty]
    public partial string? Error { get; private set; }

    /// <summary>The sign-in form to show (a computer wants a user name and password; or "Add a computer").</summary>
    [ObservableProperty]
    public partial NetSignIn? SignIn { get; private set; }

    // What the screen shows, worded.

    [ObservableProperty]
    public partial IReadOnlyList<NetServerItem> ServerRows { get; private set; } = [];

    [ObservableProperty]
    public partial IReadOnlyList<NetFolderItem> FolderRows { get; private set; } = [];

    [ObservableProperty]
    public partial IReadOnlyList<NetTrackItem> TrackRows { get; private set; } = [];

    /// <summary>The way back up: "Network", the server, then each folder walked into.</summary>
    [ObservableProperty]
    public partial IReadOnlyList<string> Crumbs { get; private set; } = [];

    /// <summary>The folder shown: its title (the server's name at its top); "" with the list of servers.</summary>
    [ObservableProperty]
    public partial string Heading { get; private set; } = "";

    /// <summary>"2 folders, 12 tracks"</summary>
    [ObservableProperty]
    public partial string HeadingFacts { get; private set; } = "";

    /// <summary>The picture of the folder shown: its own, else its first track's; null: none.</summary>
    [ObservableProperty]
    [NotifyPropertyChangedFor(nameof(HasOpenArt))]
    public partial string? OpenArt { get; private set; }

    public bool HasOpenArt => OpenArt is not null;

    /// <summary>The folder shown has tracks: Play, Shuffle and Add to queue are offered.</summary>
    [ObservableProperty]
    public partial bool HasTracks { get; private set; }

    /// <summary>
    /// The order of a media server's folder's tracks (<c>net.sort</c>, as on Android): the
    /// server's own (<see cref="FolderSort.Name"/>), or as the Tracks list sorts them, by the tags
    /// the server sent (<see cref="FolderSorts.Network"/>: no Format). The rows, Play, Shuffle and
    /// Add to queue take them in it. A computer's shares list their files by name: no choice there.
    /// </summary>
    [ObservableProperty]
    public partial FolderSort Sort { get; set; }

    /// <summary>The order can be chosen: a media server's folder with more than one track.</summary>
    [ObservableProperty]
    public partial bool CanSort { get; private set; }

    /// <summary>What the section says when it shows nothing (no servers, an empty folder); null when it shows something.</summary>
    [ObservableProperty]
    public partial string? Nothing { get; private set; }

    // MARK: The servers

    /// <summary>
    /// The section is on screen: the servers known (once, at once), then a search for more. Off
    /// screen, answers still on their way are let in, but nothing new is asked.
    /// </summary>
    public void SetVisible(bool on)
    {
        if (on)
        {
            _ = ShowAsync();
        }
    }

    private async Task ShowAsync()
    {
        if (!listed)
        {
            await ListAsync();
        }
        await DiscoverAsync();
    }

    /// <summary>The servers known now (<c>network_servers</c>: no search).</summary>
    public async Task ListAsync()
    {
        try
        {
            var servers = await OnUi(api.NetworkServersAsync());
            listed = true;
            Servers = servers;
        }
        catch (Exception e)
        {
            Error = ErrorOf(e);
        }
    }

    /// <summary>Looks for servers on the network ("Search again"; about 3 s). One search at a time.</summary>
    public async Task DiscoverAsync()
    {
        if (Searching)
        {
            return;
        }
        Searching = true;
        try
        {
            var servers = await OnUi(api.NetworkDiscoverAsync());
            listed = true;
            Servers = servers;
        }
        catch (Exception e)
        {
            Error = ErrorOf(e);
        }
        finally
        {
            Searching = false;
        }
    }

    /// <summary>A saved server forgotten (a computer's password with it); its folders close if they are shown, and those pinned go.</summary>
    public async Task ForgetAsync(NetServer server)
    {
        if (!server.Saved)
        {
            return;
        }
        try
        {
            await OnUi(api.NetworkForgetAsync(server.Id));
        }
        catch (Exception e)
        {
            Error = ErrorOf(e);
            return;
        }
        // (Pinned, they would open as a guest, or not at all.)
        SetPins([.. Pins.Where(p => p.Server != server.Id)]);
        if (Open?.Id == server.Id)
        {
            Close();
        }
        await ListAsync();
    }

    partial void OnServersChanged(IReadOnlyList<NetServer> value) => Words();

    partial void OnSearchingChanged(bool value) => Words();

    // MARK: The folders

    /// <summary>A server's top: a media server's first folders, a computer's shared folders.</summary>
    public Task OpenServerAsync(NetServer server)
    {
        CancelRequest();
        Error = null;
        levels.Clear();
        levels.Add(new Level(null, server.Name, null));
        Open = server;
        return BrowseAsync();
    }

    /// <summary>
    /// Where the list of the folder shown is scrolled to: the page says so as it leaves it (into a
    /// folder in it, or to another section), and puts the list there when the folder shows again.
    /// </summary>
    public double Place
    {
        get => levels.Count > 0 ? levels[^1].Place : 0;
        set
        {
            if (levels.Count > 0)
            {
                levels[^1].Place = value;
            }
        }
    }

    /// <summary>A folder of the one shown, walked into.</summary>
    public Task OpenFolderAsync(NetEntry folder)
    {
        if (Open is null || !folder.IsFolder)
        {
            return Task.CompletedTask;
        }
        CancelRequest();
        Error = null;
        levels.Add(new Level(folder.Id, folder.Title, folder.Art));
        return BrowseAsync();
    }

    /// <summary>Up one folder (its entries as they were: not asked again); from a server's top, back to the servers.</summary>
    public void Up()
    {
        CancelRequest();
        if (levels.Count > 1)
        {
            levels.RemoveAt(levels.Count - 1);
            if (levels[^1].Entries is null)
            {
                // (It never came: asked again.)
                _ = BrowseAsync();
                return;
            }
            Words();
        }
        else
        {
            Close();
        }
    }

    /// <summary>Back to crumb <paramref name="crumb"/> of <see cref="Crumbs"/>: 0 the servers, 1 the server's top, then the folders.</summary>
    public void GoTo(int crumb)
    {
        if (crumb <= 0)
        {
            Close();
            return;
        }
        while (levels.Count > crumb)
        {
            if (levels.Count - 1 == crumb)
            {
                Up();
                return;
            }
            levels.RemoveAt(levels.Count - 1);
        }
    }

    /// <summary>Back to the list of servers.</summary>
    public void Close()
    {
        CancelRequest();
        levels.Clear();
        Open = null;
        Words();
    }

    private void CancelRequest()
    {
        request++;
        Loading = false;
    }

    /// <summary>
    /// The deepest folder read (the newest asked for wins). Failed, it is left: the folder above
    /// shows again (from a server's top, or a pinned folder whose folders above were never read, the
    /// servers), with what went wrong; a computer that wants a user name and password asks for them
    /// instead.
    /// </summary>
    private async Task BrowseAsync()
    {
        if (Open is not { } server || levels.Count == 0)
        {
            return;
        }
        var level = levels[^1];
        int mine = ++request;
        wanted = null;
        Loading = true;
        Words();
        try
        {
            var entries = await OnUi(api.NetworkBrowseAsync(server.Id, level.Folder));
            if (mine != request)
            {
                return;
            }
            level.Entries = entries;
        }
        catch (Exception e)
        {
            if (mine != request)
            {
                return;
            }
            var error = PlayerApi.EngineErrorOf(e);
            var path = Steps();
            // (In words while the server is open: a pinned folder's may not be in the list.)
            string words = ErrorText(error);
            levels.Remove(level);
            if (levels.Count == 0 || levels[^1].Entries is null)
            {
                levels.Clear();
                Open = null;
            }
            if (error.Code == "networkLogin" && (error.Server ?? server.Host) is { Length: > 0 } host)
            {
                // (By the name in the list only: a pin restored from a backup brings a name of its
                // own, and an account is given to the computer at the address.)
                string? name = Servers.FirstOrDefault(s => s.Id == server.Id || string.Equals(s.Host, host, StringComparison.OrdinalIgnoreCase))?.Name;
                wanted = path.Count > 0 ? (server.Id, path) : null;
                SignIn = new NetSignIn(host, name != host ? name : null, path.Count > 0 ? path[0].Folder.Split('/')[0] : null);
            }
            else
            {
                Error = words;
            }
        }
        Loading = false;
        Words();
    }

    partial void OnOpenChanged(NetServer? value) => Words();

    partial void OnSortChanged(FolderSort value)
    {
        settings.Put("net.sort", value.Name());
        Words();
    }

    // MARK: Signing in to a computer

    /// <summary>"Add a computer": the form, empty.</summary>
    public void AskSignIn()
    {
        wanted = null;
        SignIn = new NetSignIn("");
    }

    /// <summary>
    /// "Change user name and password" of a saved computer: the form, its address and name filled
    /// in (the shared folder it was added with the core keeps). Taken, its shared folders open.
    /// </summary>
    public void ChangeSignIn(NetServer server)
    {
        if (!server.IsComputer || server.Host is not { Length: > 0 } host)
        {
            return;
        }
        wanted = null;
        SignIn = new NetSignIn(host, server.Name != host ? server.Name : null);
    }

    /// <summary>The form is up (the page has it): asked for no more.</summary>
    public void SignInShown() => SignIn = null;

    /// <summary>
    /// The form's computer checked with its account and saved (an empty user name: a guest): the
    /// server on success (it is in the list), else what went wrong, in words (the form stays).
    /// </summary>
    public async Task<(NetServer? Server, string? Error)> AddComputerAsync(string host, string user, string password, string? name, string? share)
    {
        string address = host.Trim();
        if (address.Length == 0)
        {
            return (null, null);
        }
        try
        {
            var server = await OnUi(api.NetworkAddSmbAsync(address, user.Trim(), password, Optional(name), Optional(share)));
            Servers = Servers.Any(s => s.Id == server.Id) ? [.. Servers.Select(s => s.Id == server.Id ? server : s)] : [.. Servers, server];
            Error = null;
            return (server, null);
        }
        catch (Exception e)
        {
            return (null, ErrorOf(e));
        }
    }

    private static string? Optional(string? text) => text?.Trim() is { Length: > 0 } t ? t : null;

    // MARK: Pictures

    /// <summary>
    /// The picture <paramref name="key"/> names (an entry's <see cref="NetEntry.Art"/>), as a
    /// <c>data:</c> URL; null: none. Asked once (rows on screen ask, the answers are kept up
    /// to <see cref="ArtBudget"/>, the oldest let go first and asked again if wanted); one that
    /// failed is asked again next time.
    /// </summary>
    public async Task<string?> ArtAsync(string key)
    {
        var mine = false;
        var asking = art.GetOrAdd(key, k =>
        {
            mine = true;
            return api.NetworkArtAsync(k);
        });
        try
        {
            var picture = await asking.ConfigureAwait(false);
            if (mine && picture is not null)
            {
                artOrder.Enqueue((key, picture.Length));
                Interlocked.Add(ref artSize, picture.Length);
                while (Interlocked.Read(ref artSize) > ArtBudget && artOrder.TryDequeue(out var old))
                {
                    art.TryRemove(old.Key, out _);
                    Interlocked.Add(ref artSize, -old.Size);
                }
            }
            return picture;
        }
        catch (Exception)
        {
            art.TryRemove(new KeyValuePair<string, Task<string?>>(key, asking));
            return null;
        }
    }

    // MARK: Playing

    /// <summary>The folder's tracks from <paramref name="from"/> on, the queue being the folder's tracks.</summary>
    public Task PlayAsync(IReadOnlyList<NetEntry> tracks, int from = 0)
    {
        var list = tracks.Where(t => t.IsTrack).ToList();
        return from < 0 || from >= list.Count ? Task.CompletedTask : player.PlayPathsAsync(Hand(list), from);
    }

    public Task ShuffleAsync(IReadOnlyList<NetEntry> tracks)
    {
        var list = tracks.Where(t => t.IsTrack).ToList();
        return list.Count == 0 ? Task.CompletedTask : player.PlayShuffledAsync(Hand(list));
    }

    public Task EnqueueAsync(IReadOnlyList<NetEntry> tracks)
    {
        var list = tracks.Where(t => t.IsTrack).ToList();
        return list.Count == 0 ? Task.CompletedTask : player.EnqueueAsync(Hand(list));
    }

    /// <summary>The tracks' addresses for the queue, its rows told their titles, artists and lengths.</summary>
    private List<string> Hand(List<NetEntry> tracks)
    {
        player.RememberTracks(tracks.Select(t => (t.Id, t.Title, t.Artist, t.Duration ?? 0)));
        return [.. tracks.Select(t => t.Id)];
    }

    /// <summary>The tracks of the folder shown.</summary>
    public IReadOnlyList<NetEntry> Tracks => [.. TrackRows.Select(r => r.Entry)];

    public void HideError() => Error = null;

    // MARK: Words

    private NetServer? ServerOf(string server) =>
        (Open is { } open ? Servers.Append(open) : Servers).FirstOrDefault(s => s.Id == server || string.Equals(s.Host, server, StringComparison.OrdinalIgnoreCase));

    /// <summary>A failure in words, the server named as the list names it (not by its id).</summary>
    private string ErrorOf(Exception e) => ErrorText(PlayerApi.EngineErrorOf(e));

    private string ErrorText(EngineError error)
    {
        if (error.Server is { } server && ServerOf(server) is { } known)
        {
            error = error with { Server = known.Name };
        }
        return S.ErrorText(error);
    }

    private void Words()
    {
        var s = S;
        string network = s.T("nav.network");
        string offline = s.T("net.offline");
        ServerRows = [.. Servers.Select(v => new NetServerItem(v, s.T(v.IsComputer ? "net.computer" : "net.mediaServer"), v.Online ? "" : offline))];
        PinWords(offline);
        Nothing = null;
        HeadingFacts = "";
        if (Open is not null && levels.Count > 0)
        {
            var level = levels[^1];
            IReadOnlyList<string> crumbs = [network, .. levels.Select(l => l.Title)];
            // (Told only when it moves: the page scrolls to the folder's place then, not for a folder pinned.)
            if (!crumbs.SequenceEqual(Crumbs))
            {
                Crumbs = crumbs;
            }
            Heading = level.Title;
            var entries = level.Entries ?? [];
            var folders = entries.Where(e => e.IsFolder).ToList();
            var served = entries.Where(e => e.IsTrack).ToList();
            // A media server's tracks in the order chosen (its own, unless another is); a share's
            // are files by name, with no tags to sort by.
            var sort = Open.IsComputer ? FolderSort.Name : Sort;
            var tracks = FolderSorts.SortNetTracks(served, sort, TextOrder.Of(s));
            string server = Open.Id;
            FolderRows = [.. folders.Select(f => new NetFolderItem(f, IsPinned(server, f.Id)))];
            TrackRows = [.. tracks.Select((t, i) => new NetTrackItem(
                t,
                i,
                s.Num(t.TrackNumber ?? i + 1),
                t.Duration is double d && d > 0 ? Format.Clock(d) : "",
                t.Format ?? ""))];
            HasTracks = tracks.Count > 0;
            CanSort = !Open.IsComputer && tracks.Count > 1;
            OpenArt = level.Art ?? tracks.FirstOrDefault(t => t.Art is not null)?.Art;
            if (level.Entries is not null)
            {
                HeadingFacts = s.List(folders.Count > 0 ? s.Tn("lib.nFolders", folders.Count) : null, tracks.Count > 0 ? s.Tn("lib.nTracks", tracks.Count) : null);
                Nothing = folders.Count + tracks.Count == 0 ? s.T("net.empty") : null;
            }
        }
        else
        {
            Crumbs = [network];
            Heading = "";
            FolderRows = [];
            TrackRows = [];
            HasTracks = false;
            CanSort = false;
            OpenArt = null;
            Nothing = Servers.Count == 0 && !Searching && listed ? s.T("net.none") : null;
        }
    }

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

    private async Task OnUi(Task call)
    {
        try
        {
            await call.ConfigureAwait(false);
        }
        finally
        {
            await ui.Resume();
        }
    }
}
