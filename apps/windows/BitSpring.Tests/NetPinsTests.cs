using System.Text.Json.Nodes;
using BitSpring.Model;

namespace BitSpring.Tests;

// Folders on the network pinned above the servers (Android's NetPinsTest.kt), then the Network
// section pinning and opening them over the stand-in core.

public sealed class NetPinsTests
{
    private static PinStep Step(string folder, string title) => new() { Folder = folder, Title = title };

    private static readonly NetPin Hires = new() { Server = "smb://nas.local", Kind = "smb", ServerName = "QNAP TS-220", Path = [Step("Music", "Music"), Step("Music/hires", "hires")] };
    private static readonly NetPin Jazz = new() { Server = "dlna:uuid:4d696e69", Kind = "dlna", ServerName = "MiniDLNA", Path = [Step("1", "Music"), Step("1$7", "Jazz")] };

    private static string Json(params NetPin[] pins)
    {
        var settings = new UiSettings(new JsonObject());
        settings.Put("net.pins", [.. pins], ModelJson.Default.ListNetPin);
        return settings.Raw("net.pins")!.ToJsonString();
    }

    [Fact]
    public void PinsComeBackAsStored()
    {
        Assert.Equal([Hires, Jazz], NetPins.Of(JsonNode.Parse(Json(Hires, Jazz))));
        Assert.Equal("Music/hires", Hires.Folder);
        Assert.Equal("hires", Hires.Title);
        // (The shape every platform reads and writes.)
        Assert.Equal(
            """[{"server":"smb://nas.local","kind":"smb","serverName":"QNAP TS-220","path":[{"folder":"Music","title":"Music"},{"folder":"Music/hires","title":"hires"}]}]""",
            Json(Hires));
    }

    [Fact]
    public void APinThatCantBeReadIsLeftOut()
    {
        string jazz = Json(Jazz)[1..^1];
        Assert.Equal(
            [Jazz],
            NetPins.Of(JsonNode.Parse($$"""[{"server":"smb://nas.local","kind":"smb","serverName":"QNAP","path":[]}, 42, null, {"server":"x"}, {"server":"x","kind":"smb","serverName":null,"path":[null]}, {{jazz}}]""")));
        // The same folder twice: once, where it first was.
        Assert.Equal([Hires, Jazz], NetPins.Of(JsonNode.Parse(Json(Hires, Jazz, Hires with { ServerName = "NAS" }))));
        Assert.Empty(NetPins.Of(null));
        Assert.Empty(NetPins.Of(JsonValue.Create("hires")));
    }

    [Fact]
    public void AFolderIsPinnedOnceAndUnpinnedByItsServerAndPlace()
    {
        var pins = NetPins.With(NetPins.With([], Hires), Jazz);
        // Pinned again (reached another way): it keeps its place.
        pins = NetPins.With(pins, Hires with { ServerName = "NAS" });
        Assert.Equal([Hires, Jazz], pins);
        // The same folder name on another server is another pin.
        Assert.Equal([Hires, Jazz], NetPins.Without(pins, "smb://other", "Music/hires"));
        Assert.Equal([Jazz], NetPins.Without(pins, "smb://nas.local", "Music/hires"));
    }
}

public sealed class NetworkPinsTests
{
    private static readonly Strings En = Texts.English;

    private const string Nas = "Living room NAS";

    private static NetworkStore Network(World w) => new(w.Api, w.Player, w.Settings, InlineDispatcher.Instance);

    private static async Task<(World W, NetworkStore Net)> Opened()
    {
        var w = await World.Loaded();
        var net = Network(w);
        net.SetVisible(true);
        return (w, net);
    }

    private static NetServer ServerNamed(NetworkStore net, string name) => net.Servers.Single(s => s.Name == name);

    private static async Task WalkAsync(NetworkStore net, string server, params string[] folders)
    {
        await net.OpenServerAsync(ServerNamed(net, server));
        foreach (string folder in folders)
        {
            await net.OpenFolderAsync(net.FolderRows.Single(f => f.Title == folder).Entry);
        }
    }

    [Fact]
    public async Task AFolderPinnedFromItsRowOpensInOneClickAndUpWalksBack()
    {
        var (w, net) = await Opened();
        Assert.False(net.HasPins);
        await WalkAsync(net, Nas);
        // A server's top is in the list already.
        Assert.False(net.CanPin);
        net.TogglePin();
        Assert.Empty(net.Pins);
        await WalkAsync(net, Nas, "Music");
        net.TogglePin(net.FolderRows.Single(f => f.Title == "Ada Marlow").Entry);
        Assert.Equal([true, false], net.FolderRows.Select(f => f.Pinned));
        Assert.False(net.OpenPinned);
        net.GoTo(0);
        var row = Assert.Single(net.PinRows);
        Assert.Equal(("Ada Marlow", $"{Nas} › Music", "", true), (row.Title, row.Where, row.Badge, row.Online));

        // At the next start, the same; its folders above it read only when gone up to.
        net = Network(w);
        Assert.Single(net.PinRows);
        net.SetVisible(true);
        int browsed = w.Count("network_browse");
        await net.OpenPinAsync(net.PinRows[0].Pin);
        Assert.Equal(browsed + 1, w.Count("network_browse"));
        Assert.Equal(["Network", Nas, "Music", "Ada Marlow"], net.Crumbs);
        Assert.Equal(["Driftwood (2021)"], net.FolderRows.Select(f => f.Title));
        Assert.True(net.OpenPinned);
        net.Up();
        Assert.Equal(["Ada Marlow", "Halvorsen Quartet"], net.FolderRows.Select(f => f.Title));
        Assert.True(net.FolderRows[0].Pinned);
        net.Up();
        Assert.Equal(["Music", "Backups"], net.FolderRows.Select(f => f.Title));
        net.Up();
        Assert.False(net.IsOpen);
    }

    [Fact]
    public async Task TheFolderOpenIsPinnedAndUnpinned()
    {
        var (w, net) = await Opened();
        await WalkAsync(net, Nas, "Music");
        Assert.True(net.CanPin);
        // (The page goes to its top when the crumbs change: not for a pin.)
        bool moved = false;
        net.PropertyChanged += (_, e) => moved |= e.PropertyName == nameof(NetworkStore.Crumbs);
        net.TogglePin();
        Assert.False(moved);
        Assert.True(net.OpenPinned);
        Assert.Equal(Nas, net.PinRows.Single().Where);
        net.TogglePin();
        Assert.False(net.OpenPinned);
        Assert.False(net.HasPins);
        Assert.Equal("[]", w.Settings.Raw("net.pins")!.ToJsonString());
        net.TogglePin();
        net.Unpin(net.Pins[0]);
        Assert.False(net.OpenPinned);
        Assert.False(net.HasPins);
    }

    [Fact]
    public async Task AServerForgottenTakesItsPins()
    {
        var (_, net) = await Opened();
        await WalkAsync(net, Nas, "Music");
        net.TogglePin();
        await WalkAsync(net, "MinimServer [Living room NAS]", "Album");
        net.TogglePin();
        Assert.Equal(["Music", "Album"], net.PinRows.Select(p => p.Title));
        await net.ForgetAsync(ServerNamed(net, Nas));
        Assert.Equal(["Album"], net.PinRows.Select(p => p.Title));
    }

    [Fact]
    public async Task AServerThatIsOffIsAskedByItsIdAndSaysSo()
    {
        var (w, _) = await Opened();
        var pin = new NetPin { Server = FakeBackend.OffServerId, Kind = "dlna", ServerName = "Twonky [Office]", Path = [new PinStep { Folder = "1", Title = "Music" }, new PinStep { Folder = "1$7", Title = "Jazz" }] };
        w.Settings.Put("net.pins", [pin], ModelJson.Default.ListNetPin);
        // Before any server is listed, too.
        var net = Network(w);
        var row = Assert.Single(net.PinRows);
        Assert.Equal((En.T("net.offline"), false), (row.Badge, row.Online));
        await net.OpenPinAsync(pin);
        Assert.Equal(FakeBackend.OffServerId, w.Last("network_browse").GetProperty("server").GetString());
        Assert.Equal("1$7", w.Last("network_browse").GetProperty("folder").GetString());
        Assert.Equal("couldn't reach Twonky [Office]: no answer from 192.168.1.40:9000", net.Error);
        // Back at the list, the pin still there.
        Assert.False(net.IsOpen);
        Assert.Single(net.PinRows);
    }

    [Fact]
    public async Task AComputerThatWantsASignInOpensThePinAfterIt()
    {
        var (w, net) = await Opened();
        var pin = new NetPin { Server = "smb://" + FakeBackend.StudioHost, Kind = "smb", ServerName = "Studio PC", Path = [new PinStep { Folder = "Masters", Title = "Masters" }] };
        w.Settings.Put("net.pins", [pin], ModelJson.Default.ListNetPin);
        net = Network(w);
        net.SetVisible(true);
        await net.OpenPinAsync(pin);
        // (The shared folder named: a computer may hide the list of them.)
        Assert.Equal(new NetSignIn(FakeBackend.StudioHost, "Studio PC", "Masters"), net.SignIn);
        Assert.Null(net.Error);
        Assert.False(net.IsOpen);
        net.SignInShown();
        var (studio, error) = await net.AddComputerAsync(FakeBackend.StudioHost, FakeBackend.NetworkUser, FakeBackend.NetworkPassword, null, "Masters");
        Assert.Null(error);
        await net.OpenSignedInAsync(studio!);
        Assert.Equal(["Network", "Studio PC", "Masters"], net.Crumbs);
        Assert.Equal(2, net.TrackRows.Count);
        // Added by hand, a computer opens at its shared folders.
        net.AskSignIn();
        await net.OpenSignedInAsync(studio!);
        Assert.Equal(["Masters"], net.FolderRows.Select(f => f.Title));
    }

    /// <summary>A pin brings a name of its own (a backup's): until its computer is in the list, the form names it by its address.</summary>
    [Fact]
    public async Task AComputerNotInTheListIsNamedByItsAddress()
    {
        var (w, _) = await Opened();
        var pin = new NetPin { Server = "smb://" + FakeBackend.StudioHost, Kind = "smb", ServerName = "Living room NAS", Path = [new PinStep { Folder = "Masters", Title = "Masters" }] };
        w.Settings.Put("net.pins", [pin], ModelJson.Default.ListNetPin);
        var net = Network(w);
        await net.OpenPinAsync(pin);
        Assert.Equal(new NetSignIn(FakeBackend.StudioHost, null, "Masters"), net.SignIn);
    }
}
