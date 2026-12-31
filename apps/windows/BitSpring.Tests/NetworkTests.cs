using System.Text;
using System.Text.Json;
using BitSpring.Core;
using BitSpring.Model;

namespace BitSpring.Tests;

// The Network section over the stand-in core (FakeBackend.Network.cs): the servers listed then
// found, a media server's and a share's folders walked down and back up, their tracks played
// where they are, the sign-in a computer asks for, its errors in words, the pictures asked once.

public sealed class NetworkTests
{
    private static readonly Strings En = Texts.English;

    private static async Task<(World W, NetworkStore Net)> Opened(FakeScene scene = FakeScene.BitPerfect, Strings? strings = null)
    {
        var w = await World.Loaded(scene, strings);
        var net = new NetworkStore(w.Api, w.Player, w.Settings, InlineDispatcher.Instance);
        return (w, net);
    }

    private static NetServer ServerNamed(NetworkStore net, string name) => net.Servers.Single(s => s.Name == name);

    [Fact]
    public async Task NothingGoesOutUntilTheSectionOpensThenTheServersAreListedAndFound()
    {
        var (w, net) = await Opened();
        Assert.Equal(0, w.Core.Asked.Count(a => a.Command.StartsWith("network_", StringComparison.Ordinal)));
        net.SetVisible(true);
        Assert.Equal(1, w.Count("network_servers"));
        Assert.Equal(1, w.Count("network_discover"));
        Assert.False(net.Searching);
        Assert.Equal(["MinimServer [Living room NAS]", "Living room NAS", "Studio PC", "Twonky [Office]"], net.ServerRows.Select(r => r.Name));
        string media = En.T("net.mediaServer"), computer = En.T("net.computer");
        Assert.Equal([media, computer, computer, media], net.ServerRows.Select(r => r.KindName));
        Assert.Equal(["", "", "", En.T("net.offline")], net.ServerRows.Select(r => r.Badge));
        // The one found is not saved: it can't be forgotten.
        Assert.Equal([true, true, false, true], net.ServerRows.Select(r => r.Saved));
        Assert.Equal(["Network"], net.Crumbs);
        Assert.Null(net.Nothing);
        Assert.False(net.IsOpen);
        // Opened again: searched again.
        net.SetVisible(true);
        Assert.Equal(1, w.Count("network_servers"));
        Assert.Equal(2, w.Count("network_discover"));
    }

    [Fact]
    public async Task NothingOnTheNetwork()
    {
        var (_, net) = await Opened(FakeScene.Empty);
        net.SetVisible(true);
        Assert.Empty(net.ServerRows);
        Assert.Equal(En.T("net.none"), net.Nothing);
        Assert.NotEqual("net.none", net.Nothing);
        // A computer added by hand by its address: listed, and its shares open.
        var (added, error) = await net.AddComputerAsync("smb://nas.local/", "", "", null, null);
        Assert.Null(error);
        Assert.Equal("Living room NAS", added!.Name);
        Assert.Equal("nas.local", added.Host);
        Assert.True(added.Saved);
        Assert.Single(net.ServerRows);
        Assert.Null(net.Nothing);
        await net.OpenServerAsync(added);
        Assert.Equal(["Music", "Backups"], net.FolderRows.Select(f => f.Title));
    }

    [Fact]
    public async Task AMediaServersAlbumWalkedIntoAndPlayed()
    {
        var (w, net) = await Opened();
        net.SetVisible(true);
        await net.OpenServerAsync(ServerNamed(net, "MinimServer [Living room NAS]"));
        Assert.True(net.IsOpen);
        Assert.Equal(["Network", "MinimServer [Living room NAS]"], net.Crumbs);
        Assert.Equal(["Album", "Artist"], net.FolderRows.Select(f => f.Title));
        Assert.Empty(net.TrackRows);
        Assert.False(net.HasTracks);
        Assert.Equal("2 folders", net.HeadingFacts);
        Assert.Null(w.Last("network_browse").GetProperty("folder").GetString());

        await net.OpenFolderAsync(net.FolderRows[0].Entry);
        Assert.Equal(4, net.FolderRows.Count);
        Assert.True(net.FolderRows[0].HasArt);
        var glasshouse = net.FolderRows.Single(f => f.Title == "Glasshouse");
        await net.OpenFolderAsync(glasshouse.Entry);
        Assert.Equal(["Network", "MinimServer [Living room NAS]", "Album", "Glasshouse"], net.Crumbs);
        Assert.Equal("Glasshouse", net.Heading);
        Assert.Equal("4 tracks", net.HeadingFacts);
        Assert.True(net.HasTracks);
        Assert.Equal(glasshouse.Art, net.OpenArt);
        var row = net.TrackRows[1];
        Assert.Equal(("2", "Glasshouse", "Clara Voss", "Glasshouse", "FLAC 24/96"), (row.Number, row.Title, row.Artist, row.Album, row.Badge));
        Assert.Matches(@"^\d+:\d\d$", row.Time);

        await net.PlayAsync(net.Tracks, 1);
        var queue = w.Last("set_queue").GetProperty("paths").EnumerateArray().Select(p => p.GetString()!).ToList();
        Assert.Equal(4, queue.Count);
        Assert.All(queue, p => Assert.StartsWith("http://", p));
        Assert.Equal(net.TrackRows.Select(r => r.Entry.Id), queue);
        Assert.Equal(1, w.Last("set_queue").GetProperty("index").GetInt32());
        Assert.Equal("Glasshouse", w.Player.Label(queue[1]));

        // Back up: the album list as it was, not asked again.
        int browsed = w.Count("network_browse");
        net.Up();
        Assert.Equal(4, net.FolderRows.Count);
        Assert.Equal(["Network", "MinimServer [Living room NAS]", "Album"], net.Crumbs);
        Assert.Equal(browsed, w.Count("network_browse"));
        net.GoTo(1);
        Assert.Equal(["Album", "Artist"], net.FolderRows.Select(f => f.Title));
        net.GoTo(0);
        Assert.False(net.IsOpen);
        Assert.Equal(["Network"], net.Crumbs);
        Assert.Empty(net.FolderRows);
        Assert.Equal(browsed, w.Count("network_browse"));
    }

    [Fact]
    public async Task GoingBackUpLandsWhereTheListWasLeft()
    {
        var (_, net) = await Opened();
        net.SetVisible(true);
        // (No folder open: nowhere to be.)
        net.Place = 300;
        Assert.Equal(0, net.Place);
        await net.OpenServerAsync(ServerNamed(net, "MinimServer [Living room NAS]"));
        await net.OpenFolderAsync(net.FolderRows[0].Entry);
        net.Place = 1240;
        await net.OpenFolderAsync(net.FolderRows[2].Entry);
        // A folder just walked into starts at its top.
        Assert.Equal(0, net.Place);
        net.Place = 80;
        net.Up();
        Assert.Equal(1240, net.Place);
        Assert.Equal(4, net.FolderRows.Count);
        // By the path bar too; the servers forget it all.
        net.GoTo(1);
        Assert.Equal(0, net.Place);
        await net.OpenFolderAsync(net.FolderRows[0].Entry);
        Assert.Equal(0, net.Place);
        net.Place = 40;
        net.GoTo(0);
        Assert.Equal(0, net.Place);
    }

    [Fact]
    public async Task AnAlbumsFolderNamesItsArtist()
    {
        var (_, net) = await Opened();
        net.SetVisible(true);
        await net.OpenServerAsync(ServerNamed(net, "MinimServer [Living room NAS]"));
        Assert.All(net.FolderRows, f => Assert.Equal("", f.Artist));
        await net.OpenFolderAsync(net.FolderRows[0].Entry);
        Assert.Equal(["Clara Voss", "Nordlys Ensemble", "Ada Marlow", "Echo Field"], net.FolderRows.Select(f => f.Artist));
        // A server that names only the album's artist.
        Assert.Equal("Various", new NetFolderItem(new NetEntry { Kind = "folder", Id = "1", AlbumArtist = "Various" }).Artist);
    }

    [Fact]
    public async Task AMediaServersTracksInTheOrderChosen()
    {
        var (w, net) = await Opened();
        net.SetVisible(true);
        Assert.Equal(FolderSort.Name, net.Sort);
        await net.OpenServerAsync(ServerNamed(net, "MinimServer [Living room NAS]"));
        Assert.False(net.CanSort);
        await net.OpenFolderAsync(net.FolderRows[0].Entry);
        await net.OpenFolderAsync(net.FolderRows.Single(f => f.Title == "Glasshouse").Entry);
        // The server's own order first.
        Assert.True(net.CanSort);
        Assert.Equal(["Panes", "Glasshouse", "Glass Garden", "Morning Frost"], net.TrackRows.Select(r => r.Title));

        net.Sort = FolderSort.Title;
        Assert.Equal("title", w.Settings.String("net.sort", ""));
        Assert.Equal(["Glass Garden", "Glasshouse", "Morning Frost", "Panes"], net.TrackRows.Select(r => r.Title));
        // Each row says its own number; Play takes the rows as shown, from the one picked.
        Assert.Equal(["3", "2", "4", "1"], net.TrackRows.Select(r => r.Number));
        await net.PlayAsync(net.Tracks, net.TrackRows[1].Index);
        var queue = w.Last("set_queue").GetProperty("paths").EnumerateArray().Select(p => p.GetString()!).ToList();
        Assert.Equal(net.TrackRows.Select(r => r.Entry.Id), queue);
        Assert.Equal(1, w.Last("set_queue").GetProperty("index").GetInt32());

        net.Sort = FolderSort.Name;
        Assert.Equal(["Panes", "Glasshouse", "Glass Garden", "Morning Frost"], net.TrackRows.Select(r => r.Title));
        // Back at the servers: nothing to sort.
        net.GoTo(0);
        Assert.False(net.CanSort);
    }

    [Fact]
    public async Task AShareKeepsItsFilesByName()
    {
        var (w, net) = await Opened();
        w.Settings.Put("net.sort", "title");
        net = new NetworkStore(w.Api, w.Player, w.Settings, InlineDispatcher.Instance);
        Assert.Equal(FolderSort.Title, net.Sort);
        net.SetVisible(true);
        await net.OpenServerAsync(ServerNamed(net, "Living room NAS"));
        await net.OpenFolderAsync(net.FolderRows[0].Entry);
        await net.OpenFolderAsync(net.FolderRows.Single(f => f.Title == "Ada Marlow").Entry);
        await net.OpenFolderAsync(net.FolderRows.Single().Entry);
        Assert.Equal(4, net.TrackRows.Count);
        // (No tags to sort by: the order chosen is the media servers'.)
        Assert.False(net.CanSort);
        Assert.Equal("01 Driftwood", net.TrackRows[0].Title);

        // By quality, which a media server can't have: its own order.
        w.Settings.Put("net.sort", "format");
        Assert.Equal(FolderSort.Name, new NetworkStore(w.Api, w.Player, w.Settings, InlineDispatcher.Instance).Sort);
    }

    [Fact]
    public async Task AShareAddedToTheQueue()
    {
        var (w, net) = await Opened();
        net.SetVisible(true);
        await net.OpenServerAsync(ServerNamed(net, "Living room NAS"));
        Assert.Equal(["Music", "Backups"], net.FolderRows.Select(f => f.Title));
        await net.OpenFolderAsync(net.FolderRows[0].Entry);
        await net.OpenFolderAsync(net.FolderRows.Single(f => f.Title == "Ada Marlow").Entry);
        await net.OpenFolderAsync(net.FolderRows.Single().Entry);
        Assert.Equal("Music/Ada Marlow/Driftwood (2021)", w.Last("network_browse").GetProperty("folder").GetString());
        Assert.Equal(4, net.TrackRows.Count);
        Assert.Equal(("1", "01 Driftwood", "", "FLAC"), (net.TrackRows[0].Number, net.TrackRows[0].Title, net.TrackRows[0].Time, net.TrackRows[0].Badge));
        Assert.Equal("smb://nas.local/Music/Ada%20Marlow/Driftwood%20%282021%29/01%20Driftwood.flac", net.TrackRows[0].Entry.Id);
        int before = w.Player.Queue.Count;
        await net.EnqueueAsync(net.Tracks);
        Assert.Equal(before + 4, w.Player.Queue.Count);
        Assert.All(w.Player.Queue.Skip(before), p => Assert.StartsWith("smb://", p));
    }

    [Fact]
    public async Task AnEmptyFolderSaysSo()
    {
        var (_, net) = await Opened();
        net.SetVisible(true);
        await net.OpenServerAsync(ServerNamed(net, "Living room NAS"));
        await net.OpenFolderAsync(net.FolderRows.Single(f => f.Title == "Backups").Entry);
        Assert.Equal(En.T("net.empty"), net.Nothing);
        Assert.NotEqual("net.empty", net.Nothing);
        Assert.False(net.HasTracks);
        Assert.Equal("", net.HeadingFacts);
    }

    [Fact]
    public async Task AComputerThatWantsASignIn()
    {
        var (_, net) = await Opened();
        net.SetVisible(true);
        await net.OpenServerAsync(ServerNamed(net, "Studio PC"));
        // The form instead of an error, the host and name filled in; the list stays.
        Assert.Equal(new NetSignIn(FakeBackend.StudioHost, "Studio PC"), net.SignIn);
        Assert.False(net.SignIn!.IsNew);
        Assert.Null(net.Error);
        Assert.False(net.IsOpen);
        net.SignInShown();
        Assert.Null(net.SignIn);

        var (none, refused) = await net.AddComputerAsync(FakeBackend.StudioHost, FakeBackend.NetworkUser, "wrong", null, null);
        Assert.Null(none);
        // (Said with the server's name, not its address.)
        Assert.Equal(En.T("error.networkLogin", ("server", "Studio PC")), refused);
        Assert.StartsWith("Studio PC ", refused);
        var (studio, error) = await net.AddComputerAsync(FakeBackend.StudioHost, FakeBackend.NetworkUser, FakeBackend.NetworkPassword, "", " ");
        Assert.Null(error);
        Assert.True(studio!.Saved);
        Assert.True(ServerNamed(net, "Studio PC").Saved);
        await net.OpenServerAsync(studio);
        Assert.Equal(["Masters"], net.FolderRows.Select(f => f.Title));
    }

    [Fact]
    public async Task ASavedComputersAccountChanged()
    {
        var (w, net) = await Opened();
        net.SetVisible(true);
        // Offered for a computer that is saved: not for one only found, nor for a media server.
        Assert.Equal(["Living room NAS"], net.ServerRows.Where(r => r.CanChangeSignIn).Select(r => r.Name));
        var nas = ServerNamed(net, "Living room NAS");
        net.ChangeSignIn(nas);
        Assert.Equal(new NetSignIn("nas.local", "Living room NAS"), net.SignIn);
        Assert.False(net.SignIn!.IsNew);
        net.SignInShown();
        var (server, error) = await net.AddComputerAsync("nas.local", "alex", "secret", "Living room NAS", "");
        Assert.Null(error);
        // (No share named: the core keeps the one the computer was added with.)
        Assert.Equal(JsonValueKind.Null, w.Last("network_add_smb").GetProperty("share").ValueKind);
        await net.OpenSignedInAsync(server!);
        Assert.Equal(["Network", "Living room NAS"], net.Crumbs);
        // One known by its address alone has no name to fill in; a media server has no account.
        net.ChangeSignIn(new NetServer { Id = "smb://192.168.1.9", Kind = "smb", Name = "192.168.1.9", Saved = true });
        Assert.Equal(new NetSignIn("192.168.1.9"), net.SignIn);
        net.SignInShown();
        net.ChangeSignIn(ServerNamed(net, "MinimServer [Living room NAS]"));
        Assert.Null(net.SignIn);
    }

    [Fact]
    public async Task AddAComputerAsksForAnEmptyForm()
    {
        var (_, net) = await Opened();
        net.AskSignIn();
        Assert.True(net.SignIn!.IsNew);
    }

    [Fact]
    public async Task AServerThatIsOffIsSaidByName()
    {
        var (_, net) = await Opened();
        net.SetVisible(true);
        await net.OpenServerAsync(ServerNamed(net, "Twonky [Office]"));
        Assert.Equal("couldn't reach Twonky [Office]: no answer from 192.168.1.40:9000", net.Error);
        Assert.False(net.IsOpen);
        Assert.False(net.Loading);
        net.HideError();
        Assert.Null(net.Error);
    }

    [Fact]
    public async Task AForgottenServerGoes()
    {
        var (w, net) = await Opened();
        net.SetVisible(true);
        var nas = ServerNamed(net, "Living room NAS");
        await net.OpenServerAsync(nas);
        await net.ForgetAsync(nas);
        Assert.False(net.IsOpen);
        // (Still on the network: listed as found, no more as saved.)
        Assert.False(net.Servers.Single(s => s.Id == nas.Id).Saved);
        Assert.Equal(1, w.Count("network_forget"));
        // A server not saved can't be forgotten: nothing is asked.
        await net.ForgetAsync(ServerNamed(net, "Studio PC"));
        Assert.Equal(1, w.Count("network_forget"));
    }

    [Fact]
    public async Task APictureIsAskedOnceASession()
    {
        var (w, net) = await Opened();
        net.SetVisible(true);
        await net.OpenServerAsync(ServerNamed(net, "MinimServer [Living room NAS]"));
        await net.OpenFolderAsync(net.FolderRows[0].Entry);
        string key = net.FolderRows[0].Art!;
        string? first = await net.ArtAsync(key);
        string? again = await net.ArtAsync(key);
        Assert.Equal(1, w.Count("network_art"));
        Assert.Same(first, again);
        Assert.NotNull(Network.PictureBytes(first));
        // One never named by an entry: none.
        Assert.Null(await net.ArtAsync("http://elsewhere/cover.jpg"));
    }

    [Fact]
    public void PicturesFromDataUrls()
    {
        Assert.Equal([1, 2, 3], Network.PictureBytes("data:image/png;base64,AQID"));
        Assert.Null(Network.PictureBytes("data:image/png,AQID"));
        Assert.Null(Network.PictureBytes("data:image/png;base64,!!"));
        Assert.Null(Network.PictureBytes("https://example.com/a.jpg"));
        Assert.Null(Network.PictureBytes(null));
    }

    [Fact]
    public void NetworkTracksAreNotFiles()
    {
        foreach (string path in (string[])["http://192.168.1.20:9790/a/01%20x.flac", "smb://nas.local/Music/a.flac", "HTTPS://host/a.flac"])
        {
            Assert.True(Network.IsNetworkPath(path));
            Assert.False(MarksStore.Markable(path));
            Assert.False(Abx.IsFile(path));
            Assert.False(Abx.CanTestProcessing(path, "Living room", DspSettings.Defaults));
        }
        Assert.False(Network.IsNetworkPath("C:\\Music\\a.flac"));
        Assert.False(Network.IsNetworkPath("qobuz:track:1"));
        Assert.True(MarksStore.Markable("C:\\Music\\a.flac"));
        Assert.True(Abx.IsFile("C:\\Music\\a.flac"));
    }

    [Fact]
    public void TheErrorsReadWithTheirServer()
    {
        var login = PlayerApi.EngineErrorOf(CoreException.FromJson("""{"code":"networkLogin","server":"nas.local"}"""u8));
        Assert.Equal(("networkLogin", "nas.local"), (login.Code, login.Server));
        Assert.Equal(En.T("error.networkLogin", ("server", "nas.local")), En.ErrorText(login));
        Assert.StartsWith("nas.local ", En.ErrorText(login));
        var off = PlayerApi.EngineErrorOf(CoreException.FromJson(Encoding.UTF8.GetBytes("""{"code":"networkUnreachable","server":"NAS","detail":"timed out"}""")));
        Assert.Equal("couldn't reach NAS: timed out", En.ErrorText(off));
        Assert.Equal("нет связи с NAS: timed out", Texts.Russian.ErrorText(off));
        Assert.Equal("تعذّر الوصول إلى NAS: timed out", Texts.Arabic.ErrorText(off));
    }

    [Fact]
    public async Task RussianWords()
    {
        var (_, net) = await Opened(strings: Texts.Russian);
        net.SetVisible(true);
        Assert.Equal(["Сеть"], net.Crumbs);
        Assert.Equal(Texts.Russian.T("net.offline"), net.ServerRows.Single(r => r.Name == "Twonky [Office]").Badge);
        Assert.NotEqual(En.T("net.offline"), Texts.Russian.T("net.offline"));
        await net.OpenServerAsync(ServerNamed(net, "Living room NAS"));
        Assert.Equal("2 папки", net.HeadingFacts);
    }

    [Fact]
    public void EveryLanguageHasTheSectionsWords()
    {
        string[] keys =
        [
            "nav.network", "net.searching", "net.searchAgain", "net.add", "net.none", "net.offline", "net.mediaServer",
            "net.computer", "net.forget", "net.empty", "net.address", "net.addressHint", "net.user", "net.password",
            "net.share", "net.name", "net.optional", "net.guestHint", "net.shareHint", "net.connect", "net.signInTitle",
            "net.pinned", "net.servers", "net.pin", "net.unpin", "net.pinnedOne", "net.changeSignIn",
            "error.networkLogin", "error.networkUnreachable",
        ];
        foreach (var locale in UiLocale.All)
        {
            var s = Texts.In(locale.Code);
            foreach (string key in keys)
            {
                Assert.NotEqual(key, s.T(key));
            }
            Assert.Contains("{server}", s.T("net.signInTitle"));
            Assert.Contains("{server}", s.T("error.networkLogin"));
            Assert.Contains("{detail}", s.T("error.networkUnreachable"));
            if (locale != UiLocale.English)
            {
                // (Translated, not English left in.)
                foreach (string key in (string[])["nav.network", "net.searchAgain", "net.add", "net.guestHint", "error.networkLogin"])
                {
                    Assert.NotEqual(Texts.English.T(key), s.T(key));
                }
            }
        }
    }
}
