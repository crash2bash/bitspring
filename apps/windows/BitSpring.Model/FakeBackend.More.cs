using System.Text;
using System.Text.Json;
using BitSpring.Core;

namespace BitSpring.Model;

// The stand-in core's playlists, quality and rip checks, blind test, streaming services and lyrics
// (the Apple app's FakePlaylists, FakeChecks, FakeStreaming): playlists as playlists.rs keeps them,
// smart ones picked by the rules of smart.rs, a verdict for every demo file with its spectrum, one
// for every album a CD could hold, a blind test with a hidden X that answers as the core's, a
// made-up Qobuz and TIDAL catalogue (the design's albums), and the design's lyrics (the network's
// media servers and shares are in FakeBackend.Network.cs). Nothing goes out: every answer is made
// here.
public sealed partial class FakeBackend
{
    /// <summary>Where the stand-in's sign-in page sends itself at the end (never opened: the stand-in signs in by itself).</summary>
    public const string SignInRedirect = "http://localhost:1/bitspring-demo-signin/";

    private const string StreamUser = "listener@example.com";

    private sealed record StoredPlaylist(string Id, string Name, long Updated, List<PlaylistEntry> Entries, SmartRules? Smart);

    private readonly List<StoredPlaylist> playlists = [];
    private int nextPlaylist = 1;
    private long playlistClock = 1_764_700_000;
    private readonly Dictionary<string, QualityReport> qualityCache = [];
    private readonly Dictionary<string, Dynamics> measured = [];
    private long measuredRev;
    private AbxSession? abx;
    private readonly Dictionary<string, StreamingAccount> accounts = [];
    private string streamQuality = "max";
    private readonly Dictionary<string, List<SAlbum>> streamAlbums = [];
    private readonly Dictionary<string, List<STrack>> streamAlbumTracks = [];
    private readonly Dictionary<string, List<string>> streamFavorites = [];
    private readonly Dictionary<string, List<SPlaylist>> streamPlaylists = [];
    private readonly Dictionary<string, List<STrack>> streamPlaylistTracks = [];
    private bool moreMade;

    /// <summary>The build has the streaming services (the website's builds do; set false for one that hasn't).</summary>
    public bool StreamingAvailable { get; set; } = true;

    /// <summary>A quality check may finish (false: they wait, so "Checking 1 of 5" stays on screen).</summary>
    public bool QualityFinishes { get; set; } = true;

    /// <summary>Signs a service in or out (the sign-in panel's scene: TIDAL out).</summary>
    public void SetSignedIn(string service, bool on)
    {
        lock (gate)
        {
            MakeMore();
            accounts[service] = new StreamingAccount { Service = service, SignedIn = on, User = on ? StreamUser : null };
        }
    }

    /// <summary>The stand-in's blind test, for tests: whether X is A in the trial asked now.</summary>
    public bool? AbxXIsA
    {
        get
        {
            lock (gate)
            {
                return abx?.XIsA;
            }
        }
    }

    private byte[]? MoreAnswer(string command, JsonElement args)
    {
        MakeMore();
        return command switch
        {
            "playlists_list" => Serialize(PlaylistList(), Json.ListPlaylistSummary),
            "playlist_get" => Serialize(PlaylistDetailOf(Text(args, "id")), Json.PlaylistDetail),
            "playlist_create" => Serialize(Summary(AddPlaylist(Text(args, "name"), Entries(args), Rules(args))), Json.PlaylistSummary),
            "playlist_update" => Serialize(Summary(UpdatePlaylist(args)), Json.PlaylistSummary),
            "playlist_add" => Serialize(Summary(AddEntries(Text(args, "id"), Entries(args) ?? [])), Json.PlaylistSummary),
            "playlists_with" => Serialize(playlists.Where(p => p.Smart is null && p.Entries.Any(e => e.Uri == Text(args, "uri"))).Select(p => p.Id).ToList(), Json.ListString),
            "playlist_remove_uri" => Serialize(Summary(RemoveUri(Text(args, "id"), Text(args, "uri"))), Json.PlaylistSummary),
            "playlist_delete" => DeletePlaylist(Text(args, "id")),
            "playlist_import_text" => Serialize(ImportText(Text(args, "text"), Text(args, "name")), Json.ListImported),
            "playlist_import_file" => Serialize(ImportFile(Text(args, "path")), Json.ListImported),
            "playlist_export" => Serialize(Export(args), Json.String),
            "quality_cached" => Serialize(args.GetProperty("paths").EnumerateArray().Select(p => qualityCache.GetValueOrDefault(p.GetString() ?? "")!).ToList(), Json.ListQualityReport),
            "quality_check" => Serialize(Check(Text(args, "path")), Json.QualityReport),
            "abx_start" => Serialize(AbxStart(args), Json.AbxInfo),
            "abx_listen" => AbxListen(Text(args, "which")),
            "abx_set_trials" => Serialize((double)AbxSetTrials(args.GetProperty("trials").GetInt32()), Json.Double),
            "abx_answer" => Serialize(AbxAnswer(args.GetProperty("isA").GetBoolean()), Json.AbxProgress),
            "abx_again" => AbxAgain(),
            "abx_stop" => AbxStop(),
            _ when command.StartsWith("streaming_", StringComparison.Ordinal) => StreamingAnswer(command, args),
            _ when command.StartsWith("network_", StringComparison.Ordinal) => NetworkAnswer(command, args),
            _ when command.StartsWith("update_", StringComparison.Ordinal) => UpdateAnswer(command),
            _ when command.StartsWith("crash_", StringComparison.Ordinal) => CrashAnswer(command),
            _ when command.StartsWith("rip_", StringComparison.Ordinal) => RipAnswer(command, args),
            _ => null,
        };
    }

    private static byte[] Serialize<T>(T value, System.Text.Json.Serialization.Metadata.JsonTypeInfo<T> type) => JsonSerializer.SerializeToUtf8Bytes(value, type);

    private static string Text(JsonElement args, string name) =>
        args.TryGetProperty(name, out var v) && v.ValueKind == JsonValueKind.String ? v.GetString() ?? "" : "";

    private static List<PlaylistEntry>? Entries(JsonElement args) =>
        args.TryGetProperty("entries", out var v) && v.ValueKind == JsonValueKind.Array ? v.Deserialize(Json.ListPlaylistEntry) : null;

    private static SmartRules? Rules(JsonElement args) =>
        args.TryGetProperty("smart", out var v) && v.ValueKind == JsonValueKind.Object ? v.Deserialize(Json.SmartRules) : null;

    private static CoreException Refusal(string code, string? detail = null, string? service = null, string? server = null)
    {
        var json = new System.Text.Json.Nodes.JsonObject { ["code"] = code };
        if (detail is not null)
        {
            json["detail"] = detail;
        }
        if (service is not null)
        {
            json["service"] = service;
        }
        if (server is not null)
        {
            json["server"] = server;
        }
        return CoreException.FromJson(Encoding.UTF8.GetBytes(json.ToJsonString()));
    }

    /// <summary>The design's playlists, verdicts and catalogue, made once (after the library: they name its files).</summary>
    private void MakeMore()
    {
        if (moreMade)
        {
            return;
        }
        moreMade = true;
        foreach (string service in Streaming.Services)
        {
            accounts[service] = new StreamingAccount { Service = service, SignedIn = service == "qobuz", User = service == "qobuz" ? StreamUser : null };
        }
        MakeCatalogue();
        if (Scene == FakeScene.Empty)
        {
            return;
        }
        var t = Library.Tracks;
        PlaylistEntry? Of(string title) => t.FirstOrDefault(x => x.Title == title) is { } track ? PlaylistEntry.Of(track) : null;
        IEnumerable<PlaylistEntry> AlbumOf(string album) => t.Where(x => x.Album == album).Select(PlaylistEntry.Of);
        // Oldest first: the list comes newest first.
        var tidal = streamPlaylistTracks.GetValueOrDefault("tidal-chamber") ?? [];
        AddPlaylist("Chamber picks", [.. tidal.Select(s => s.ToEntry())], null);
        AddPlaylist("Road trip",
        [
            .. AlbumOf("City Rain"), .. AlbumOf("Signal Path"), .. AlbumOf("After Hours"),
            new PlaylistEntry { Uri = Path.Join(FakeLibrary.Music, "Fennel", "Old Roads (2011)", "03 Mile Markers.flac"), Title = "Mile Markers", Artist = "Fennel", Album = "Old Roads", Duration = 247 },
            .. AlbumOf("Paper Moons"), .. AlbumOf("Paper Moons II"),
            new PlaylistEntry { Title = "Gas Station Coffee", Artist = "Echo Field", Album = "Night Drive", Duration = 212 },
            .. AlbumOf("Low Tide"),
        ], null);
        AddPlaylist("Jazz, newest first", [], new SmartRules { MatchAll = true, Rules = [new SmartRule { Field = "genre", Op = "contains", Value = "jazz" }], Sort = "added" });
        AddPlaylist("Silent evening",
        [
            .. new[] { Of("I. Allegro"), Of("Harbour Lights"), Of("Ebb") }.OfType<PlaylistEntry>(),
            new PlaylistEntry { Title = "Nocturne in Blue", Artist = "Clara Voss", Album = "Night Pieces", Duration = 374 },
            .. new[] { Of("Glass Garden"), Of("II. Adagio") }.OfType<PlaylistEntry>(),
        ], null);
        // The player's album was checked before: its verdicts are kept (II. Adagio made from a CD master).
        foreach (var track in t.Where(x => x.Album == "Strings in Winter"))
        {
            qualityCache[track.Path] = ReportOf(track);
        }
    }

    // MARK: Playlists

    private StoredPlaylist AddPlaylist(string name, List<PlaylistEntry>? entries, SmartRules? smart)
    {
        var p = new StoredPlaylist($"pl{nextPlaylist++}", UniqueName(name), playlistClock += 60, smart is null ? [.. Enrich(entries ?? [])] : [], smart);
        playlists.Add(p);
        return p;
    }

    /// <summary>A name not yet taken ("Jazz", "Jazz 2", …): playlists.rs's <c>unique_name</c>.</summary>
    private string UniqueName(string name, string? except = null)
    {
        string trimmed = name.Trim();
        string stem = trimmed.Length == 0 ? "New playlist" : trimmed;
        for (int n = 1; ; n++)
        {
            string candidate = n == 1 ? stem : $"{stem} {n}";
            if (!playlists.Any(p => p.Id != except && string.Equals(p.Name, candidate, StringComparison.OrdinalIgnoreCase)))
            {
                return candidate;
            }
        }
    }

    /// <summary>Lines made from file paths alone (the queue) get the library's tags.</summary>
    private IEnumerable<PlaylistEntry> Enrich(IEnumerable<PlaylistEntry> entries) =>
        entries.Select(e => e.Uri is { } uri && Library.Tracks.FirstOrDefault(t => t.Path == uri) is { } track ? PlaylistEntry.Of(track) with { Isrc = e.Isrc } : e);

    private List<PlaylistEntry> Resolved(StoredPlaylist p) =>
        p.Smart is { } rules ? [.. SmartSelect(rules).Select(PlaylistEntry.Of)] : p.Entries;

    private PlaylistSummary Summary(StoredPlaylist p)
    {
        var entries = Resolved(p);
        return new PlaylistSummary { Id = p.Id, Name = p.Name, Count = entries.Count, Duration = entries.Sum(e => e.Duration ?? 0), Updated = p.Updated, Smart = p.Smart is not null };
    }

    private List<PlaylistSummary> PlaylistList() => [.. playlists.OrderByDescending(p => p.Updated).Select(Summary)];

    private StoredPlaylist Find(string id) => playlists.FirstOrDefault(p => p.Id == id) ?? throw Refusal("playlistNotFound");

    private PlaylistDetail PlaylistDetailOf(string id)
    {
        var p = Find(id);
        var known = Library.Tracks.Select(t => t.Path).ToHashSet();
        // (A service's track plays where the build has the services, as playlists.rs says.)
        return new PlaylistDetail
        {
            Id = p.Id,
            Name = p.Name,
            Smart = p.Smart,
            Entries = [.. Resolved(p).Select(e => DetailEntry.Of(e, e.Uri is { } uri && (Streaming.ServiceOf(uri) is not null ? StreamingAvailable : known.Contains(uri))))],
        };
    }

    private StoredPlaylist Replace(StoredPlaylist old, StoredPlaylist next)
    {
        playlists[playlists.IndexOf(old)] = next;
        return next;
    }

    private StoredPlaylist UpdatePlaylist(JsonElement args)
    {
        var p = Find(Text(args, "id"));
        var next = p;
        if (args.TryGetProperty("name", out var n) && n.ValueKind == JsonValueKind.String && n.GetString()!.Trim() is { Length: > 0 } name && name != p.Name)
        {
            next = next with { Name = UniqueName(name, p.Id) };
        }
        if (Entries(args) is { } entries && p.Smart is null)
        {
            next = next with { Entries = entries };
        }
        if (Rules(args) is { } rules && p.Smart is not null)
        {
            next = next with { Smart = rules };
        }
        return Replace(p, next with { Updated = playlistClock += 60 });
    }

    private StoredPlaylist AddEntries(string id, List<PlaylistEntry> entries)
    {
        var p = Find(id);
        if (p.Smart is not null)
        {
            throw Refusal("playlistNotFound");
        }
        var seen = p.Entries.Select(e => e.Uri).OfType<string>().ToHashSet();
        var added = Enrich(entries).Where(e => e.Uri is null || seen.Add(e.Uri)).ToList();
        return added.Count == 0 ? p : Replace(p, p with { Entries = [.. p.Entries, .. added], Updated = playlistClock += 60 });
    }

    private StoredPlaylist RemoveUri(string id, string uri)
    {
        var p = Find(id);
        var kept = p.Entries.Where(e => e.Uri != uri).ToList();
        return kept.Count == p.Entries.Count ? p : Replace(p, p with { Entries = kept, Updated = playlistClock += 60 });
    }

    private byte[] DeletePlaylist(string id)
    {
        playlists.RemoveAll(p => p.Id == id);
        return Null;
    }

    /// <summary>Lines of text as a playlist: M3U (paths and <c>#EXTINF</c>), "Artist - Title", or paths.</summary>
    private List<Imported> ImportText(string text, string name)
    {
        var entries = new List<(PlaylistEntry Entry, bool Found)>();
        string? listName = null;
        (string? Artist, string Title, double? Secs)? pending = null;
        foreach (string raw in text.Split('\n'))
        {
            string line = raw.Trim();
            if (line.Length == 0 || line == "#EXTM3U")
            {
                continue;
            }
            if (line.StartsWith("#PLAYLIST:", StringComparison.Ordinal))
            {
                listName = line[10..].Trim();
                continue;
            }
            if (line.StartsWith("#EXTINF:", StringComparison.Ordinal))
            {
                string[] parts = line[8..].Split(',', 2);
                var (artist, title) = ArtistTitle(parts.Length > 1 ? parts[1] : "");
                pending = (artist, title, double.TryParse(parts[0], System.Globalization.CultureInfo.InvariantCulture, out double secs) && secs > 0 ? secs : null);
                continue;
            }
            if (line.StartsWith('#'))
            {
                continue;
            }
            if (Format.IsAudioPath(line))
            {
                if (Library.Tracks.FirstOrDefault(t => string.Equals(t.Path, line, StringComparison.OrdinalIgnoreCase)) is { } track)
                {
                    entries.Add((PlaylistEntry.Of(track), true));
                }
                else
                {
                    entries.Add((new PlaylistEntry { Title = pending?.Title ?? Format.TrackName(line), Artist = pending?.Artist, Duration = pending?.Secs }, false));
                }
                pending = null;
                continue;
            }
            var (a, ti) = ArtistTitle(line);
            if (Library.Tracks.FirstOrDefault(t => string.Equals(t.Title, ti, StringComparison.OrdinalIgnoreCase) && (a is null || string.Equals(t.Artist, a, StringComparison.OrdinalIgnoreCase))) is { } hit)
            {
                entries.Add((PlaylistEntry.Of(hit), true));
            }
            else
            {
                entries.Add((new PlaylistEntry { Title = ti, Artist = a }, false));
            }
        }
        if (entries.Count == 0)
        {
            throw Refusal("playlistNoTracks");
        }
        var p = AddPlaylist(listName ?? name, [.. entries.Select(e => e.Entry)], null);
        List<string> missing = [.. entries.Where(e => !e.Found).Take(100).Select(e => e.Entry.Artist is { } who ? $"{who} – {e.Entry.Title}" : e.Entry.Title)];
        return [new Imported { Id = p.Id, Name = p.Name, Total = entries.Count, Found = entries.Count(e => e.Found), Missing = missing }];
    }

    /// <summary>A playlist file picked: read when it is there (the stand-in reads, never writes, what it is given), else a believable list.</summary>
    private List<Imported> ImportFile(string path)
    {
        string name = Path.GetFileNameWithoutExtension(path);
        string text;
        try
        {
            text = File.Exists(path) && new FileInfo(path).Length < 1_000_000 ? File.ReadAllText(path) : "";
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            throw Refusal("playlistUnreadable", e.Message);
        }
        if (text.Trim().Length == 0)
        {
            text = "Ada Marlow - Lanterns\nFennel - Umbrellas\nClara Voss - Nocturne in Blue\nEcho Field - Night Bus";
        }
        return ImportText(text, name.Length > 0 ? name : "Imported playlist");
    }

    private static (string? Artist, string Title) ArtistTitle(string line)
    {
        foreach (string sep in new[] { " — ", " – ", " - " })
        {
            int at = line.IndexOf(sep, StringComparison.Ordinal);
            if (at > 0)
            {
                return (line[..at].Trim(), line[(at + sep.Length)..].Trim());
            }
        }
        return (null, line.Trim());
    }

    /// <summary>The playlist written where asked (the save dialog's file), in the format its extension (or <c>format</c>) says.</summary>
    private string Export(JsonElement args)
    {
        var p = Find(Text(args, "id"));
        string path = Text(args, "path");
        string ext = Text(args, "format") is { Length: > 0 } f ? f : Path.GetExtension(path).TrimStart('.').ToLowerInvariant();
        var entries = Resolved(p);
        static string Say(PlaylistEntry e) => e.Artist is { } a ? $"{a} - {e.Title}" : e.Title;
        static string Secs(PlaylistEntry e) => ((int)Math.Round(e.Duration ?? -1)).ToString(System.Globalization.CultureInfo.InvariantCulture);
        var o = new StringBuilder();
        switch (ext)
        {
            case "pls":
                o.Append("[playlist]\n");
                for (int i = 0; i < entries.Count; i++)
                {
                    o.Append($"File{i + 1}={entries[i].Uri}\nTitle{i + 1}={Say(entries[i])}\nLength{i + 1}={Secs(entries[i])}\n");
                }
                o.Append($"NumberOfEntries={entries.Count}\nVersion=2\n");
                break;
            case "xspf":
                static string X(string? s) => System.Security.SecurityElement.Escape(s ?? "");
                o.Append($"<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<playlist version=\"1\" xmlns=\"http://xspf.org/ns/0/\">\n  <title>{X(p.Name)}</title>\n  <trackList>\n");
                foreach (var e in entries)
                {
                    o.Append($"    <track><location>{X(e.Uri)}</location><title>{X(e.Title)}</title><creator>{X(e.Artist)}</creator></track>\n");
                }
                o.Append("  </trackList>\n</playlist>\n");
                break;
            case "csv":
                static string C(string? s) => s is not null && s.Contains(',') ? $"\"{s}\"" : s ?? "";
                o.Append("Title,Artist,Album,Duration\n");
                foreach (var e in entries)
                {
                    o.Append($"{C(e.Title)},{C(e.Artist)},{C(e.Album)},{(e.Duration is double d ? ((int)d).ToString(System.Globalization.CultureInfo.InvariantCulture) : "")}\n");
                }
                break;
            default:
                o.Append($"#EXTM3U\n#PLAYLIST:{p.Name}\n");
                foreach (var e in entries)
                {
                    o.Append($"#EXTINF:{Secs(e)},{Say(e)}\n{e.Uri}\n");
                }
                break;
        }
        if (path.Length == 0)
        {
            throw Refusal("other", "no file");
        }
        File.WriteAllText(path, o.ToString());
        return path;
    }

    /// <summary>smart.rs's <c>select</c> over the stand-in's library and marks.</summary>
    private List<LibTrack> SmartSelect(SmartRules rules)
    {
        long now = DateTimeOffset.UtcNow.ToUnixTimeSeconds();
        var picked = Library.Tracks.Where(t => rules.Rules.Count == 0 || (rules.MatchAll ? rules.Rules.All(r => Matches(t, r, now)) : rules.Rules.Any(r => Matches(t, r, now)))).ToList();
        static string Key(string? s) => (s ?? "").ToLowerInvariant();
        var albumOrder = Comparer<LibTrack>.Create((a, b) =>
        {
            int c = string.CompareOrdinal(Key(a.AlbumArtist ?? a.Artist), Key(b.AlbumArtist ?? b.Artist));
            c = c != 0 ? c : string.CompareOrdinal(Key(a.Album), Key(b.Album));
            c = c != 0 ? c : (a.DiscNumber ?? 0).CompareTo(b.DiscNumber ?? 0);
            c = c != 0 ? c : (a.TrackNumber ?? 0).CompareTo(b.TrackNumber ?? 0);
            return c != 0 ? c : string.CompareOrdinal(a.Path, b.Path);
        });
        static int Year(LibTrack t) => t.Year is { Length: >= 4 } y && int.TryParse(y[..4], out int n) ? n : -1;
        picked = rules.Sort switch
        {
            "artist" => [.. picked.OrderBy(t => Key(t.Artist), StringComparer.Ordinal).ThenBy(t => t, albumOrder)],
            "title" => [.. picked.OrderBy(t => Key(t.Title), StringComparer.Ordinal)],
            "year" => [.. picked.OrderBy(Year).ThenBy(t => t, albumOrder)],
            "added" => [.. picked.OrderByDescending(t => t.Mtime).ThenBy(t => t, albumOrder)],
            "duration" => [.. picked.OrderByDescending(t => t.Duration)],
            "rating" => [.. picked.OrderByDescending(t => marks.GetValueOrDefault(t.Path)?.Rating ?? 0).ThenBy(t => t, albumOrder)],
            "favorited" => [.. picked.OrderByDescending(t => marks.GetValueOrDefault(t.Path)?.At ?? 0).ThenBy(t => t, albumOrder)],
            "random" => [.. picked.OrderBy(_ => jitter.Next())],
            _ => [.. picked.Order(albumOrder)],
        };
        return rules.Limit is int limit ? [.. picked.Take(limit)] : picked;
    }

    private bool Matches(LibTrack t, SmartRule r, long now)
    {
        string value = r.Value.Trim();
        bool Text(string? s)
        {
            string a = (s ?? "").ToLowerInvariant(), v = value.ToLowerInvariant();
            return r.Op switch
            {
                "contains" => a.Contains(v, StringComparison.Ordinal),
                "notContains" => !a.Contains(v, StringComparison.Ordinal),
                "is" => a == v,
                "isNot" => a != v,
                "startsWith" => a.StartsWith(v, StringComparison.Ordinal),
                _ => false,
            };
        }
        bool Number(double? n)
        {
            if (n is not double x || !double.TryParse(value.Replace(',', '.'), System.Globalization.NumberStyles.Float, System.Globalization.CultureInfo.InvariantCulture, out double v))
            {
                return false;
            }
            return r.Op switch
            {
                "is" => Math.Abs(x - v) < 1e-6,
                "isNot" => Math.Abs(x - v) >= 1e-6,
                "greater" => x > v,
                "less" => x < v,
                _ => false,
            };
        }
        bool Flag(bool b) => r.Op == "isTrue" ? b : r.Op == "isFalse" && !b;
        var mark = marks.GetValueOrDefault(t.Path) ?? new Mark();
        return r.Field switch
        {
            "title" => Text(t.Title),
            "artist" => Text(t.Artist),
            "album" => Text(t.Album),
            "albumArtist" => Text(t.AlbumArtist ?? t.Artist),
            "genre" => Text(t.Genre),
            "format" => Text(t.Format),
            "quality" => Text(qualityCache.TryGetValue(t.Path, out var q) ? (Quality.Suspect.Contains(q.Verdict.Kind) ? "suspect" : q.Verdict.Kind == "genuine" ? "genuine" : "unclear") : "unchecked"),
            "year" => Number(t.Year is { Length: >= 4 } y && double.TryParse(y[..4], System.Globalization.CultureInfo.InvariantCulture, out double yy) ? yy : null),
            "sampleRate" => Number(t.SampleRate / 1000.0),
            "bits" => Number(t.Bits),
            "duration" => Number(t.Duration / 60),
            "added" => r.Op == "withinDays" && long.TryParse(value, out long days) && now - t.Mtime <= days * 86_400,
            "dr" => Number(DynamicsOf(t.Path)?.Dr),
            "lra" => Number(DynamicsOf(t.Path)?.Lra),
            "rating" => Number(mark.Rating),
            "favorite" => Flag(mark.Fav),
            "albumFavorite" => Flag(albumMarks.ContainsKey(t.AlbumId)),
            "hiRes" => Flag(t.HiRes),
            "lossless" => Flag(t.Lossless),
            _ => false,
        };
    }

    private Dynamics? DynamicsOf(string path) => measured.GetValueOrDefault(path) ?? Library.TrackDynamics.GetValueOrDefault(path);

    // MARK: The quality check

    private QualityReport Check(string path)
    {
        if (!QualityFinishes)
        {
            throw Refusal("other", "still checking");
        }
        var track = Library.Tracks.FirstOrDefault(t => t.Path == path) ?? throw Refusal("other", "not a file of the library");
        var report = ReportOf(track);
        qualityCache[path] = report;
        if (!Library.TrackDynamics.ContainsKey(path) && !measured.ContainsKey(path))
        {
            measured[path] = DynamicsGuess(track);
            measuredRev++;
        }
        return report;
    }

    /// <summary>What the check says of a demo file: chosen by its album, its spectrum drawn to match.</summary>
    private static QualityReport ReportOf(LibTrack track)
    {
        int rate = track.SampleRate;
        int n = track.TrackNumber ?? 1;
        double nyquist = rate / 2.0;
        var r = new QualityReport
        {
            Verdict = new QualityVerdict { Kind = "genuine" },
            SampleRate = rate,
            Bits = track.Bits,
            EffectiveBits = track.Bits == 24 ? 24 : null,
            PeakDb = -0.4,
            AnalysedSecs = Math.Min(track.Duration, 600),
        };
        if (!track.Lossless)
        {
            return r with
            {
                Verdict = new QualityVerdict { Kind = "lossy" },
                Bits = null,
                EffectiveBits = null,
                CutoffHz = 16_000,
                Wall = true,
                Spectrum = Spectrum(nyquist, 16_000, Shape.Wall, n),
            };
        }
        QualityReport Set(string kind, double? cutoff, Shape shape) => r with
        {
            Verdict = new QualityVerdict { Kind = kind },
            CutoffHz = cutoff,
            Wall = shape == Shape.Wall,
            Spectrum = Spectrum(nyquist, cutoff, shape, n * 31 + rate),
        };
        return (track.Album, n) switch
        {
            // The design's report: II. Adagio was made from a CD master.
            ("Strings in Winter", 2) => Set("upsampled", 22_200, Shape.Wall) with { PeakDb = -10.9 },
            ("Strings in Winter", _) => Set("genuine", Math.Min(nyquist - 2_000, 38_000 + n * 1_500), Shape.Fade),
            ("Surround Sessions", 3) => Set("upsampled", 24_000, Shape.Mirror),
            ("Surround Sessions", _) => Set("upsampled", 22_050, Shape.Wall),
            ("After Hours", 2) => Set("fromLossy", 16_000, Shape.Wall) with { PeakDb = -0.1, Clipped = 14 },
            ("Glasshouse", 3) => Set("padded", 41_000, Shape.Fade) with { Verdict = new QualityVerdict { Kind = "padded", Bits = 16 }, EffectiveBits = 16 },
            ("Quiet Harbour", _) => Set("inconclusive", 15_500, Shape.Fade),
            ("City Rain", _) => Set("genuine", 19_800, Shape.Fade),
            _ => Set("genuine", null, Shape.Full),
        };
    }

    private enum Shape
    {
        Full,
        Fade,
        Wall,
        Mirror,
    }

    /// <summary>
    /// A plausible average spectrum, 400 points from 0 Hz to <paramref name="nyquist"/>: the music
    /// falling with frequency, then where it ends a wall, a gradual fade, or its mirror image; a
    /// floor of noise under it all.
    /// </summary>
    private static List<double> Spectrum(double nyquist, double? cutoff, Shape shape, int seed)
    {
        var random = new Random(seed + 99);
        double Ripple() => random.NextDouble() * 4 - 2;
        static double Music(double f) => -52 - 7.5 * Math.Log2(1 + f / 1200);
        const double Floor = -158;
        var output = new List<double>(400);
        for (int i = 0; i < 400; i++)
        {
            double f = (i + 0.5) / 400 * nyquist;
            double d = Music(f);
            switch (shape)
            {
                case Shape.Fade when cutoff is double c && f > c:
                    d -= (f - c) / 1000 * 7;
                    break;
                case Shape.Wall when cutoff is double c && f > c:
                    d = Floor;
                    break;
                case Shape.Mirror when cutoff is double c && f > c:
                    d = f < 2 * c ? Music(2 * c - f) - 72 : Floor;
                    break;
            }
            output.Add(Math.Max(Floor + Ripple() * 1.5, d + Ripple() * 0.6));
        }
        return output;
    }

    /// <summary>The DR, loudness range and loudness of a track: by its genre, a little different per track.</summary>
    private static Dynamics DynamicsGuess(LibTrack track)
    {
        double jitter = (Math.Abs(track.Path.Aggregate(17, (h, c) => h * 31 + c)) % 300) / 100.0 - 1.5;
        var (dr, lra, lufs) = track.Genre switch
        {
            "Classical" or "Chamber" => (14.0, 13.0, -21.0),
            "Jazz" => (12.0, 9.0, -17.0),
            "Ambient" => (11.0, 7.0, -19.0),
            "Rock" => (6.0, 4.0, -9.0),
            _ => (9.0, 6.0, -13.0),
        };
        return new Dynamics { Dr = dr + jitter, Lra = Math.Max(1, lra + jitter), Lufs = lufs - jitter, PeakDb = -0.3 - Math.Abs(jitter) / 3 };
    }

    // MARK: The rip check

    /// <summary>Earlier rip checks, by the album's first file (as the core keeps them).</summary>
    private readonly Dictionary<string, RipResult> ripCache = [];

    /// <summary>The files of the album that starts with <paramref name="path"/> were replaced under the same names (tests).</summary>
    public void FilesReplaced(string path) => ripCache.Remove(path);

    /// <summary>The rip check can't reach the database (offline).</summary>
    public bool RipOffline { get; set; }

    /// <summary>How far a rip check that runs has read (a test holds the check and sets it); null: none is reading.</summary>
    public IReadOnlyList<long>? RipReading { get; set; }

    private byte[]? RipAnswer(string command, JsonElement args)
    {
        List<string> paths = args.TryGetProperty("paths", out var list) ? [.. list.EnumerateArray().Select(p => p.GetString() ?? "")] : [];
        switch (command)
        {
            case "rip_cached":
                return JsonSerializer.SerializeToUtf8Bytes(paths.Count > 0 ? ripCache.GetValueOrDefault(paths[0]) : null, Json.RipResult);
            case "rip_progress":
                return JsonSerializer.SerializeToUtf8Bytes(RipReading is { } read ? [.. read] : null, Json.ListInt64);
            case "rip_check":
                var own = Library.Tracks.Where(t => paths.Contains(t.Path)).ToList();
                var result = RipOf(own);
                // (An album that isn't a CD's is found out before the database is asked.)
                if (RipOffline && result.Kind != "unfit")
                {
                    throw Refusal("serviceUnreachable", "The network is out of reach.", "CUETools Database");
                }
                if (paths.Count > 0)
                {
                    ripCache[paths[0]] = result;
                }
                return Serialize(result, Json.RipResult);
            default:
                return null;
        }
    }

    /// <summary>What the database says of a demo album, or that it isn't a rip it could look up.</summary>
    private static RipResult RipOf(List<LibTrack> album)
    {
        const long At = 1_764_800_000;
        return !Quality.RipFit(album) ? new RipResult { Kind = "unfit", Why = "format" }
            : album[0].Album switch
            {
                "City Rain" => new RipResult { Status = "partly", Known = 12, Tracks = [.. album.Select((_, i) => (bool?)(i != 1))], CheckedAt = At },
                "Quiet Harbour" => new RipResult { Status = "verified", Matching = 7, Known = 9, Offset = 6, CheckedAt = At },
                _ => new RipResult { Status = "unknown", CheckedAt = At },
            };
    }

    // MARK: The blind test

    private sealed class AbxSession(AbxKind kind, AbxPrepared prepared, int total, int seed)
    {
        private readonly Random random = new(seed);

        public AbxKind Kind { get; } = kind;
        public AbxPrepared Prepared { get; } = prepared;
        public int Total { get; set; } = total;
        public bool XIsA { get; set; } = new Random(seed).Next(2) == 0;
        public List<AbxTrial> Answers { get; } = [];

        public void NextX() => XIsA = random.Next(2) == 0;

        public AbxResult? Result
        {
            get
            {
                if (Answers.Count < Total)
                {
                    return null;
                }
                int correct = Answers.Count(a => a.Right);
                return new AbxResult { Correct = correct, Total = Total, P = Abx.PValue(correct, Total), Trials = [.. Answers] };
            }
        }
    }

    /// <summary>
    /// The test as the core prepares it (seconds in reality; here at once): the same file with the
    /// processing (B brought to A's loudness), the long filter against the standard one, or two
    /// editions (B a CD rip lined up and resampled to A's rate). It takes the output: what played stops.
    /// </summary>
    private AbxInfo AbxStart(JsonElement args)
    {
        TakePlayer(args);
        var kind = Text(args, "kind") switch
        {
            "files" => AbxKind.Files,
            "filters" => AbxKind.Filters,
            _ => AbxKind.Processing,
        };
        int trials = args.TryGetProperty("trials", out var t) && t.ValueKind == JsonValueKind.Number ? t.GetInt32() : 16;
        string a = Text(args, "a");
        double seconds = TrackOf(a).Duration;
        int rate = TrackOf(a).Rate;
        var prepared = kind switch
        {
            AbxKind.Filters => new AbxPrepared
            {
                Rate = 352_800,
                A = new AbxSide { Rate = rate, Bits = 16, Resampled = true, GainDb = -0.3 },
                B = new AbxSide { Rate = rate, Bits = 16, Resampled = true, GainDb = -0.3, Filter = new AbxFilter { Kind = "linear", Taps = 1_048_576 } },
                Likeness = 0.9999,
                Seconds = Math.Min(seconds, 180),
                Shortened = seconds > 180,
            },
            AbxKind.Files => new AbxPrepared
            {
                Rate = 96_000,
                A = new AbxSide { Rate = 96_000, Bits = 24, GainDb = -0.8 },
                B = new AbxSide { Rate = 44_100, Bits = 16, Resampled = true },
                OffsetMs = 212,
                Likeness = 0.92,
                Seconds = seconds,
            },
            _ => new AbxPrepared
            {
                Rate = rate,
                A = new AbxSide { Rate = rate, Bits = 24 },
                B = new AbxSide { Rate = rate, Bits = 24 },
                Likeness = 0.97,
                Seconds = seconds,
            },
        };
        abx = new AbxSession(kind, prepared, Math.Clamp(trials, 1, 100), 1959 + playlistClock.GetHashCode());
        active = false;
        finished = false;
        return new AbxInfo { Prepared = prepared, Trials = abx.Total };
    }

    private AbxSession Session() => abx ?? throw Refusal("other", "no blind test");

    private byte[] AbxListen(string which)
    {
        Session();
        return Null;
    }

    private int AbxSetTrials(int trials)
    {
        var s = Session();
        if (s.Answers.Count == 0)
        {
            s.Total = Math.Clamp(trials, 1, 100);
        }
        return s.Total;
    }

    private AbxProgress AbxAnswer(bool isA)
    {
        var s = Session();
        if (s.Answers.Count >= s.Total)
        {
            return new AbxProgress { Done = s.Total, Total = s.Total, Result = s.Result };
        }
        s.Answers.Add(new AbxTrial { XIsA = s.XIsA, SaidA = isA });
        s.NextX();
        return new AbxProgress { Done = s.Answers.Count, Total = s.Total, Result = s.Result };
    }

    private byte[] AbxAgain()
    {
        var s = Session();
        s.Answers.Clear();
        s.NextX();
        return Null;
    }

    private byte[] AbxStop()
    {
        abx = null;
        return Null;
    }

    // MARK: Streaming

    /// <summary>The design's catalogue: the Streaming mock's ten favourite albums on Qobuz (their artwork the design's), and a little of TIDAL.</summary>
    private void MakeCatalogue()
    {
        string? Art(string name) => CoverUrl(Path.Join(AppContext.BaseDirectory, "DemoCovers", name + ".jpg"));
        var specs = new (string Service, string Id, string Title, string Artist, string Year, string Genre, int Bits, int Rate, string Art, string[] Tracks)[]
        {
            ("qobuz", "0060254711", "Northern Light", "Clara Voss", "2022", "Classical", 24, 96_000, "design-glasshouse", ["Aurora", "Northern Light", "Polar Drift", "The Long Light"]),
            ("qobuz", "0060254712", "Quartets, Vol. 2", "Halvorsen Quartet", "2023", "Chamber", 24, 192_000, "design-surround-sessions", ["Quartet No. 3: I.", "Quartet No. 3: II.", "Quartet No. 3: III.", "Quartet No. 3: IV."]),
            ("qobuz", "0060254713", "Coastline", "Nordlys Ensemble", "2020", "Ambient", 24, 48_000, "design-quiet-harbour", ["Coastline", "Lighthouse", "Ferry Back"]),
            ("qobuz", "0060254714", "Late Set", "Echo Field", "2019", "Electronic", 16, 44_100, "design-after-hours", ["Late Set", "Night Bus", "Last Call"]),
            ("qobuz", "0060254715", "Driftwood", "Ada Marlow", "2021", "Jazz", 24, 96_000, "design-low-tide", ["Driftwood", "Shoreline", "Gulls", "Ebb and Flow"]),
            ("qobuz", "0060254716", "Neon Weather", "Fennel", "2018", "Rock", 16, 44_100, "design-city-rain", ["Neon Weather", "Wet Streets", "Taxi"]),
            ("qobuz", "0060254717", "Lantern Songs", "Ada Marlow", "2020", "Jazz", 24, 48_000, "design-paper-moons", ["Lantern Songs", "Paper Boats", "Kites Again"]),
            ("qobuz", "0060254718", "First Snow", "Halvorsen Quartet", "2024", "Chamber", 24, 192_000, "strings-in-winter-design", ["First Snow", "Frost", "Thaw"]),
            ("qobuz", "0060254719", "Carrier", "Echo Field", "2021", "Electronic", 24, 48_000, "design-signal-path", ["Carrier", "Sideband", "Noise Floor"]),
            ("qobuz", "0060254720", "Prism", "Clara Voss", "2024", "Classical", 24, 96_000, "design-glasshouse", ["Prism", "Refraction", "Spectrum"]),
            ("tidal", "201110", "Chamber Works", "Halvorsen Quartet", "2023", "Chamber", 24, 96_000, "design-surround-sessions", ["Front", "Centre", "Rear"]),
            ("tidal", "201111", "Glasshouse", "Clara Voss", "2022", "Classical", 24, 96_000, "design-glasshouse", ["Panes", "Glasshouse", "Glass Garden"]),
            ("tidal", "201112", "Strings in Winter", "Halvorsen Quartet", "2021", "Chamber", 24, 192_000, "strings-in-winter-design", ["II. Adagio", "Encore: Vinterlys"]),
            ("tidal", "201113", "Low Tide", "Ada Marlow", "2012", "Jazz", 16, 44_100, "design-low-tide", ["Breakwater"]),
        };
        int number = 19_512_574;
        foreach (var spec in specs)
        {
            string? cover = Art(spec.Art);
            bool hiRes = spec.Bits > 16 || spec.Rate > 48_000;
            var list = new List<STrack>();
            for (int i = 0; i < spec.Tracks.Length; i++)
            {
                number += 7;
                list.Add(new STrack
                {
                    Uri = $"{spec.Service}:track:{number}",
                    Service = spec.Service,
                    Id = number.ToString(System.Globalization.CultureInfo.InvariantCulture),
                    Title = spec.Tracks[i],
                    Artist = spec.Artist,
                    Album = spec.Title,
                    AlbumId = spec.Id,
                    AlbumArtist = spec.Artist,
                    Year = spec.Year,
                    Duration = 180 + (number * 37 % 240),
                    TrackNumber = i + 1,
                    DiscNumber = 1,
                    Cover = cover,
                    Isrc = $"NOX{spec.Year[2..]}{number % 100_000:00000}",
                    Bits = spec.Bits,
                    Rate = spec.Rate,
                    HiRes = hiRes,
                });
            }
            (streamAlbums.TryGetValue(spec.Service, out var albums) ? albums : streamAlbums[spec.Service] = []).Add(new SAlbum
            {
                Id = spec.Id,
                Service = spec.Service,
                Title = spec.Title,
                Artist = spec.Artist,
                Year = spec.Year,
                Genre = spec.Genre,
                Cover = cover,
                TrackCount = list.Count,
                Duration = list.Sum(t => t.Duration),
                Bits = spec.Bits,
                Rate = spec.Rate,
                HiRes = hiRes,
            });
            streamAlbumTracks[spec.Id] = list;
        }
        streamFavorites["qobuz"] = [.. streamAlbums["qobuz"].Select(a => a.Id)];
        streamFavorites["tidal"] = ["201110"];
        List<STrack> All(string service) => [.. streamAlbums[service].SelectMany(a => streamAlbumTracks[a.Id])];
        var q = All("qobuz");
        var t = All("tidal");
        void Playlist(string service, string id, string name, string owner, List<STrack> tracks)
        {
            (streamPlaylists.TryGetValue(service, out var lists) ? lists : streamPlaylists[service] = [])
                .Add(new SPlaylist { Id = id, Service = service, Name = name, TrackCount = tracks.Count, Cover = tracks.FirstOrDefault()?.Cover, Owner = owner });
            streamPlaylistTracks[id] = tracks;
        }
        Playlist("qobuz", "5501", "Sunday Morning", "Listener", [q[1], q[4], q[12], q[16], q[7]]);
        Playlist("qobuz", "5502", "Hi-Res Discoveries", "Qobuz", [q[2], q[10], q[0], q[5]]);
        Playlist("tidal", "uuid-7f3a", "Focus", "Listener", [t[0], t[5], t[3]]);
        // (The design's "Chamber picks" in the app's playlists: nine of TIDAL's.)
        streamPlaylistTracks["tidal-chamber"] = [.. t.Take(9)];
    }

    private byte[] StreamingAnswer(string command, JsonElement args)
    {
        string service = Text(args, "service");
        if (command == "streaming_status")
        {
            var status = StreamingAvailable
                ? new StreamingStatus { Available = true, Accounts = [.. Streaming.Services.Select(s => accounts[s])], Quality = streamQuality }
                : new StreamingStatus { Available = false };
            return Serialize(status, Json.StreamingStatus);
        }
        if (!StreamingAvailable)
        {
            // (stream_off.rs: the quality is taken and forgotten; everything else refused.)
            return command == "streaming_set_quality" ? Null : throw Refusal("streamingOff");
        }
        switch (command)
        {
            case "streaming_set_quality":
                if (Streaming.Qualities.Contains(Text(args, "quality")))
                {
                    streamQuality = Text(args, "quality");
                }
                return Null;
            case "streaming_login":
                // The stand-in has no sign-in page: the service lets the listener in by itself
                // (as Qobuz's own loopback does), and no page is ever opened.
                Usable(service, signIn: true);
                accounts[service] = new StreamingAccount { Service = service, SignedIn = true, User = StreamUser };
                return Serialize(Streaming.Services.Select(s => accounts[s]).ToList(), Json.ListStreamingAccount);
            case "streaming_login_result":
                return Null;
            case "streaming_logout":
                accounts[service] = new StreamingAccount { Service = service, SignedIn = false };
                return Null;
            case "streaming_search":
            {
                Usable(service);
                string q = Text(args, "query").ToLowerInvariant();
                var albums = streamAlbums[service].Where(a => $"{a.Title} {a.Artist}".Contains(q, StringComparison.OrdinalIgnoreCase)).ToList();
                var tracks = streamAlbums[service].SelectMany(a => streamAlbumTracks[a.Id]).Where(x => $"{x.Title} {x.Artist} {x.Album}".Contains(q, StringComparison.OrdinalIgnoreCase)).Take(20).ToList();
                return Serialize(new StreamSearch { Albums = albums, Tracks = tracks }, Json.StreamSearch);
            }
            case "streaming_album":
            {
                Usable(service);
                var album = streamAlbums[service].FirstOrDefault(a => a.Id == Text(args, "id")) ?? throw Refusal("other", "no such album");
                return Serialize(new StreamAlbumPage { Album = album, Tracks = streamAlbumTracks[album.Id] }, Json.StreamAlbumPage);
            }
            case "streaming_favorites":
                Usable(service);
                return Serialize(streamFavorites[service].Select(id => streamAlbums[service].First(a => a.Id == id)).ToList(), Json.ListSAlbum);
            case "streaming_playlists":
                Usable(service);
                return Serialize(streamPlaylists.GetValueOrDefault(service) ?? [], Json.ListSPlaylist);
            case "streaming_playlist":
            {
                Usable(service);
                var p = streamPlaylists.GetValueOrDefault(service)?.FirstOrDefault(x => x.Id == Text(args, "id")) ?? throw Refusal("other", "no such playlist");
                return Serialize(new StreamPlaylistPage { Playlist = p, Tracks = streamPlaylistTracks[p.Id] }, Json.StreamPlaylistPage);
            }
            case "streaming_import_playlist":
            {
                Usable(service);
                var p = streamPlaylists.GetValueOrDefault(service)?.FirstOrDefault(x => x.Id == Text(args, "id")) ?? throw Refusal("other", "no such playlist");
                var entries = streamPlaylistTracks[p.Id].Select(x => x.ToEntry()).ToList();
                var made = AddPlaylist(p.Name, entries, null);
                return Serialize(new Imported { Id = made.Id, Name = made.Name, Total = entries.Count, Found = entries.Count }, Json.Imported);
            }
            case "streaming_find_missing":
            {
                Usable(service);
                var p = Find(Text(args, "playlistId"));
                var known = Library.Tracks.Select(x => x.Path).ToHashSet();
                var catalogue = streamAlbums[service].SelectMany(a => streamAlbumTracks[a.Id]).ToList();
                var entries = p.Entries.ToList();
                int found = 0;
                for (int k = 0; k < entries.Count; k++)
                {
                    var e = entries[k];
                    // (Only what can't play: a file that isn't there, or a line never found.)
                    if (e.Uri is { } uri && (Streaming.ServiceOf(uri) is not null || known.Contains(uri)))
                    {
                        continue;
                    }
                    if (catalogue.FirstOrDefault(x => string.Equals(x.Title, e.Title, StringComparison.OrdinalIgnoreCase)) is { } hit)
                    {
                        entries[k] = hit.ToEntry();
                        found++;
                    }
                }
                Replace(p, p with { Entries = entries, Updated = playlistClock += 60 });
                return Serialize((double)found, Json.Double);
            }
            default:
                throw CoreException.Other($"unknown command {command}");
        }
    }

    /// <summary>The service a catalogue command may ask: one of the two, signed in.</summary>
    private void Usable(string service, bool signIn = false)
    {
        if (!Streaming.Services.Contains(service))
        {
            throw CoreException.Other($"unknown service: {service}");
        }
        if (!signIn && accounts[service].SignedIn != true)
        {
            throw Refusal("signInNeeded", service: Streaming.ServiceName(service));
        }
    }

    // MARK: Lyrics

    /// <summary>
    /// The design's words (a quartet sings none; this is for the screens): the first movement's
    /// timed, in an .lrc beside it; the second's untimed, in its tags; the third has none of its
    /// own and LRCLIB can't be reached for it; the others have none.
    /// </summary>
    private Lyrics? LyricsOf(string? path, bool online)
    {
        if (path == tracks[0].Path)
        {
            string[] words =
            [
                "Four of us waiting for the first note to form",
                "The cello begins where the evening was still",
                "And the violins answer from over the hill",
                "Count to the downbeat, breathe in and begin",
                "Every bow lifted, the room pulling in",
                "Strings in the winter, the long way home",
                "",
                "Hold it, the fermata, a breath in the air",
                "Then all of us falling, and nobody there",
                "Snow on the window, the kettle gone cold",
            ];
            double[] times = [14.2, 31.0, 49.6, 70.4, 84.8, 99.5, 112.0, 141.3, 157.9, 176.6];
            return new Lyrics { Synced = true, Source = "sidecar", Lines = [.. words.Select((w, i) => new LyricsLine { Time = times[i], Text = w })] };
        }
        if (path == tracks[1].Path)
        {
            return new Lyrics
            {
                Synced = false,
                Source = "embedded",
                Lines = [.. new[] { "Slow, the river under ice", "Carries what the summer said", "", "Every note a little light", "Left on for the ones ahead" }.Select(w => new LyricsLine { Text = w })],
            };
        }
        if (path == tracks[2].Path && online)
        {
            throw Refusal("serviceUnreachable", "The network is out of reach.", "LRCLIB");
        }
        return null;
    }
}
