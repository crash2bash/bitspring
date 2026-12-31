using System.Text.Json;
using BitSpring.Core;

namespace BitSpring.Model;

// The stand-in core's network (network.rs's commands): a media server with albums (the design's
// covers), a NAS whose shared folders let a guest in, a studio computer found on the network that
// wants a user name and password, and a saved media server that is off. Nothing goes out: the
// addresses are made up and never opened (the stand-in plays any path as a made-up track).
public sealed partial class FakeBackend
{
    /// <summary>The account the stand-in's studio computer takes (anything else: <c>networkLogin</c>).</summary>
    public const string NetworkUser = "listener";

    public const string NetworkPassword = "bitspring";

    /// <summary>The studio computer's host: found by a search, it asks for <see cref="NetworkUser"/> and <see cref="NetworkPassword"/>.</summary>
    public const string StudioHost = "192.168.1.31";

    public const string NasHost = "nas.local";

    public const string MediaServerId = "dlna:uuid:4d696e69-6d53-6572-7665-720000c0ffee";

    /// <summary>A saved media server that is off: browsing it answers <c>networkUnreachable</c>.</summary>
    public const string OffServerId = "dlna:uuid:54776f6e-6b79-4f66-6669-636500000b0b";

    private const string MediaBase = "http://192.168.1.20:9790/minimserver/*/Music";

    /// <summary>A picture as small as can be, for art whose demo cover isn't there (release builds carry none).</summary>
    private const string TinyPng = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII=";

    private sealed class FakeNetServer(string id, string kind, string name, string detail)
    {
        public string Id { get; } = id;
        public string Kind { get; } = kind;
        public string Name { get; set; } = name;
        public string Detail { get; } = detail;
        public bool Saved { get; set; }
        public bool Online { get; init; }

        /// <summary>Appears only once a search has found it (mDNS).</summary>
        public bool Discoverable { get; init; }

        /// <summary>Never found by a search: listed only once added by hand.</summary>
        public bool Unannounced { get; init; }

        /// <summary>Wants <see cref="NetworkUser"/> and <see cref="NetworkPassword"/>.</summary>
        public bool WantsLogin { get; init; }

        public bool SignedIn { get; set; }

        public string? Host => Kind == "smb" ? Id[Network.SmbScheme.Length..] : null;
    }

    private readonly List<FakeNetServer> netServers = [];
    /// <summary>Folders by server and folder id ("" a server's top).</summary>
    private readonly Dictionary<(string Server, string Folder), List<NetEntry>> netFolders = [];
    /// <summary>The pictures entries name, and the demo cover each stands for.</summary>
    private readonly Dictionary<string, string> netArt = [];
    private bool netMade;
    private bool netSearched;

    private byte[] NetworkAnswer(string command, JsonElement args)
    {
        MakeNetwork();
        switch (command)
        {
            case "network_servers":
                return Serialize(NetServersNow(), Json.ListNetServer);
            case "network_discover":
                netSearched = true;
                return Serialize(NetServersNow(), Json.ListNetServer);
            case "network_browse":
                return Serialize(Browse(Text(args, "server"), args.TryGetProperty("folder", out var f) && f.ValueKind == JsonValueKind.String ? f.GetString() : null), Json.ListNetEntry);
            case "network_add_smb":
                return Serialize(AddSmb(Text(args, "host"), Text(args, "user"), Text(args, "password"), Text(args, "name")), Json.NetServer);
            case "network_forget":
                Forget(Text(args, "server"));
                return Null;
            case "network_art":
                return Serialize(ArtOf(Text(args, "url")), Json.String);
            default:
                throw CoreException.Other($"unknown command {command}");
        }
    }

    private bool Shown(FakeNetServer s) => s.Saved || (!s.Unannounced && s.Online && (!s.Discoverable || netSearched));

    private List<NetServer> NetServersNow() =>
    [
        .. netServers.Where(Shown).Select(s => new NetServer
        {
            Id = s.Id,
            Kind = s.Kind,
            Name = s.Name,
            Detail = s.Detail,
            Saved = s.Saved,
            Online = s.Online && (!s.Discoverable || netSearched),
        }),
    ];

    private FakeNetServer? NetServerOf(string id) => netServers.FirstOrDefault(s => string.Equals(s.Id, id, StringComparison.OrdinalIgnoreCase));

    private List<NetEntry> Browse(string server, string? folder)
    {
        var s = NetServerOf(server) is { } known && Shown(known) ? known : throw CoreException.Other($"unknown server {server}");
        if (!s.Online)
        {
            throw Refusal("networkUnreachable", "no answer from 192.168.1.40:9000", server: s.Id);
        }
        if (s.WantsLogin && !s.SignedIn)
        {
            throw Refusal("networkLogin", server: s.Host);
        }
        string key = folder is null || (s.Kind == "dlna" && folder == "0") ? "" : folder.Trim('/');
        return netFolders.TryGetValue((s.Id, key), out var entries) ? entries : throw Refusal("networkUnreachable", $"no folder {key}", server: s.Host ?? s.Name);
    }

    private NetServer AddSmb(string host, string user, string password, string name)
    {
        string h = host.Trim();
        if (h.StartsWith(Network.SmbScheme, StringComparison.OrdinalIgnoreCase))
        {
            h = h[Network.SmbScheme.Length..];
        }
        h = h.TrimStart('\\').TrimEnd('/', '\\');
        if (h.Length == 0 || h.IndexOfAny(['/', '\\', ' ']) >= 0)
        {
            throw CoreException.Other("bad server address");
        }
        var s = NetServerOf(Network.SmbScheme + h) ?? throw Refusal("networkUnreachable", "no answer on port 445", server: h);
        if (s.WantsLogin && !(user.Trim() == NetworkUser && password == NetworkPassword))
        {
            throw Refusal("networkLogin", server: h);
        }
        s.SignedIn = true;
        s.Saved = true;
        if (name.Trim().Length > 0)
        {
            s.Name = name.Trim();
        }
        return NetServersNow().First(x => x.Id == s.Id);
    }

    private void Forget(string server)
    {
        if (NetServerOf(server) is { } s)
        {
            s.Saved = false;
            s.SignedIn = false;
        }
    }

    /// <summary>A demo cover as a data: URL (as network.rs's <c>network_art</c> answers), for the pictures the entries named.</summary>
    private string? ArtOf(string url)
    {
        if (!netArt.TryGetValue(url, out string? cover))
        {
            return null;
        }
        string file = Path.Join(AppContext.BaseDirectory, "DemoCovers", cover + ".jpg");
        return File.Exists(file) ? "data:image/jpeg;base64," + Convert.ToBase64String(File.ReadAllBytes(file)) : "data:image/png;base64," + TinyPng;
    }

    /// <summary>The servers and their folders, made once.</summary>
    private void MakeNetwork()
    {
        if (netMade)
        {
            return;
        }
        netMade = true;
        if (Scene == FakeScene.Empty)
        {
            // (A first start: nothing is found on the network; the NAS answers once added by hand.)
            netServers.Add(new FakeNetServer(Network.SmbScheme + NasHost, "smb", "Living room NAS", NasHost) { Online = true, Unannounced = true });
            MakeShares();
            return;
        }
        netServers.Add(new FakeNetServer(MediaServerId, "dlna", "MinimServer [Living room NAS]", "MinimServer 2.2") { Saved = true, Online = true });
        netServers.Add(new FakeNetServer(Network.SmbScheme + NasHost, "smb", "Living room NAS", NasHost) { Saved = true, Online = true });
        netServers.Add(new FakeNetServer(Network.SmbScheme + StudioHost, "smb", "Studio PC", StudioHost) { Online = true, Discoverable = true, WantsLogin = true });
        netServers.Add(new FakeNetServer(OffServerId, "dlna", "Twonky [Office]", "Twonky 8.5") { Saved = true, Online = false });
        MakeMediaServer();
        MakeShares();
    }

    /// <summary>The media server: albums and artists, the design's albums with their covers, every track's address its own http URL.</summary>
    private void MakeMediaServer()
    {
        var albums = new (string Title, string Artist, int Year, string Genre, string Format, string Cover, string[] Tracks)[]
        {
            ("Glasshouse", "Clara Voss", 2022, "Classical", "FLAC 24/96", "design-glasshouse", ["Panes", "Glasshouse", "Glass Garden", "Morning Frost"]),
            ("Quiet Harbour", "Nordlys Ensemble", 2020, "Ambient", "FLAC 16/44.1", "design-quiet-harbour", ["Harbour Lights", "Moorings", "Tide Table"]),
            ("Low Tide", "Ada Marlow", 2012, "Jazz", "FLAC 24/48", "design-low-tide", ["Breakwater", "Ebb", "Low Tide"]),
            ("Signal Path", "Echo Field", 2021, "Electronic", "DSF", "design-signal-path", ["Carrier", "Sideband", "Noise Floor"]),
        };
        var albumFolders = new List<NetEntry>();
        var byArtist = new Dictionary<string, List<NetEntry>>();
        int number = 0;
        foreach (var a in albums)
        {
            string id = $"album:{++number}";
            string dir = $"{MediaBase}/{Uri.EscapeDataString(a.Artist)}/{Uri.EscapeDataString(a.Title)}";
            string art = $"{dir}/cover.jpg";
            netArt[art] = a.Cover;
            var folder = new NetEntry { Kind = "folder", Id = id, Title = a.Title, Artist = a.Artist, Art = art };
            albumFolders.Add(folder);
            (byArtist.TryGetValue(a.Artist, out var list) ? list : byArtist[a.Artist] = []).Add(folder);
            string ext = a.Format == "DSF" ? "dsf" : "flac";
            netFolders[(MediaServerId, id)] =
            [
                .. a.Tracks.Select((t, i) => new NetEntry
                {
                    Kind = "track",
                    Id = $"{dir}/{Uri.EscapeDataString($"{i + 1:00} {t}.{ext}")}",
                    Title = t,
                    Artist = a.Artist,
                    Album = a.Title,
                    AlbumArtist = a.Artist,
                    Genre = a.Genre,
                    Year = a.Year,
                    TrackNumber = i + 1,
                    DiscNumber = 1,
                    Duration = 150 + ((number * 7 + i * 31) % 200),
                    Format = a.Format,
                    Art = art,
                }),
            ];
        }
        netFolders[(MediaServerId, "")] =
        [
            new NetEntry { Kind = "folder", Id = "albums", Title = "Album" },
            new NetEntry { Kind = "folder", Id = "artists", Title = "Artist" },
        ];
        netFolders[(MediaServerId, "albums")] = albumFolders;
        netFolders[(MediaServerId, "artists")] = [.. byArtist.Keys.Select(k => new NetEntry { Kind = "folder", Id = $"artist:{k}", Title = k })];
        foreach (var (artist, list) in byArtist)
        {
            netFolders[(MediaServerId, $"artist:{artist}")] = list;
        }
    }

    /// <summary>The NAS's shared folders (a guest may read them) and the studio computer's (behind a sign-in): files with their folder's cover.jpg.</summary>
    private void MakeShares()
    {
        string nas = Network.SmbScheme + NasHost;
        string studio = Network.SmbScheme + StudioHost;
        static string SmbUri(string host, string path) => $"{Network.SmbScheme}{host}/{string.Join('/', path.Split('/').Select(Uri.EscapeDataString))}";
        void Folder(string server, string host, string id, string[] folders, string[] files, string ext, string? cover)
        {
            string? art = null;
            if (cover is not null)
            {
                art = SmbUri(host, $"{id}/cover.jpg");
                netArt[art] = cover;
            }
            netFolders[(server, id)] =
            [
                .. folders.Select(f => new NetEntry { Kind = "folder", Id = $"{id}/{f}", Title = f }),
                .. files.Select(f => new NetEntry { Kind = "track", Id = SmbUri(host, $"{id}/{f}.{ext}"), Title = f, Format = ext.ToUpperInvariant(), Art = art }),
            ];
        }
        netFolders[(nas, "")] = [new NetEntry { Kind = "folder", Id = "Music", Title = "Music" }, new NetEntry { Kind = "folder", Id = "Backups", Title = "Backups" }];
        Folder(nas, NasHost, "Music", ["Ada Marlow", "Halvorsen Quartet"], [], "flac", null);
        Folder(nas, NasHost, "Music/Ada Marlow", ["Driftwood (2021)"], [], "flac", null);
        Folder(nas, NasHost, "Music/Ada Marlow/Driftwood (2021)", [], ["01 Driftwood", "02 Shoreline", "03 Gulls", "04 Ebb and Flow"], "flac", "design-low-tide");
        Folder(nas, NasHost, "Music/Halvorsen Quartet", ["Strings in Winter (2021)"], [], "flac", null);
        Folder(nas, NasHost, "Music/Halvorsen Quartet/Strings in Winter (2021)", [], ["01 I. Allegro", "02 II. Adagio", "03 III. Scherzo"], "flac", "strings-in-winter-design");
        Folder(nas, NasHost, "Backups", [], [], "flac", null);
        netFolders[(studio, "")] = [new NetEntry { Kind = "folder", Id = "Masters", Title = "Masters" }];
        Folder(studio, StudioHost, "Masters", [], ["Session 1 (DSD128)", "Session 2 (DSD128)"], "dsf", null);
    }
}
