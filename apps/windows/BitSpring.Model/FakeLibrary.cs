namespace BitSpring.Model;

/// <summary>
/// The stand-in core's library (the Apple app's FakeLibrary.design): the design mock's ten albums
/// (apps/windows/design/mock/win-library.html) with their artwork, in two library folders, shaped
/// as the core sends them: albums grouped and ordered as the engine does it, ids made its way.
/// "Strings in Winter" holds the player's four movements and an encore. Its folders can be
/// added, removed and skipped, and the library follows, as the core's would after a scan.
/// </summary>
public sealed class FakeLibrary
{
    /// <summary>The library folders: where the player's album is, and a drive of hi-res music.</summary>
    public const string Music = @"C:\Users\Alex\Music";

    public const string HiRes = @"E:\Hi-Res";

    /// <summary>A folder the scanning scene leaves out (the mock's "except Podcasts").</summary>
    public const string Podcasts = @"C:\Users\Alex\Music\Podcasts";

    /// <summary>One album as the design describes it.</summary>
    private sealed record Spec(string Root, string Artist, string Title, string Year, string Genre, int Rate, int? Bits, string Format, string Art, IReadOnlyList<(string Title, double Seconds)> Tracks, IReadOnlyList<string>? Paths = null, IReadOnlyList<double?>? Dr = null);

    private static readonly IReadOnlyList<Spec> Specs = MakeSpecs();

    private readonly List<string> folders;
    private readonly List<string> skipped;

    /// <summary>The design's library, in <paramref name="folders"/> (both, unless given), leaving <paramref name="skipped"/> out.</summary>
    public FakeLibrary(IEnumerable<string>? folders = null, IEnumerable<string>? skipped = null)
    {
        this.folders = [.. folders ?? [Music, HiRes]];
        this.skipped = [.. skipped ?? []];
        Rebuild();
    }

    /// <summary>The player's album's five files: the four the player's queue holds, then the encore.</summary>
    public static IReadOnlyList<string> PlayerAlbum => Specs.First(s => s.Title == "Strings in Winter").Paths!;

    public IReadOnlyList<string> Folders => folders;

    public IReadOnlyList<string> Skipped => skipped;

    public List<Album> Albums { get; private set; } = [];

    public List<LibTrack> Tracks { get; private set; } = [];

    /// <summary>Moves on every change of what the library holds, as the core's after a scan.</summary>
    public long Revision { get; private set; } = 1;

    /// <summary>[done, total] while a scan runs (the scanning scene's); null: at rest.</summary>
    public IReadOnlyList<int>? Scanning { get; set; }

    /// <summary>Files the last scan couldn't read.</summary>
    public int Failed { get; set; }

    /// <summary>The DR measured of each track, by path, and of the albums measured whole, by id.</summary>
    public Dictionary<string, Dynamics> TrackDynamics { get; } = [];

    public Dictionary<string, Dynamics> AlbumDynamics { get; } = [];

    /// <summary>The design's artwork of an album, by id: a file beside the app (linked in by the project).</summary>
    public string? CoverFile(string id) =>
        Specs.FirstOrDefault(s => AlbumId(s.Artist, s.Title) == id) is { } spec && Path.Join(AppContext.BaseDirectory, "DemoCovers", spec.Art + ".jpg") is { } file && File.Exists(file)
            ? file
            : null;

    public LibraryStatus Status() => new()
    {
        Folders = [.. folders],
        Skipped = [.. skipped],
        Scanning = Scanning,
        Albums = Albums.Count,
        Tracks = Tracks.Count,
        Failed = Failed,
        Revision = Revision,
    };

    public void Add(string folder)
    {
        if (!folders.Contains(folder))
        {
            folders.Add(folder);
            Rebuild();
        }
    }

    public void Remove(string folder)
    {
        if (folders.Remove(folder))
        {
            skipped.RemoveAll(s => FolderPlace.IsInside(s, folder));
            Rebuild();
        }
    }

    public void Skip(string folder)
    {
        if (!skipped.Contains(folder))
        {
            skipped.Add(folder);
            Rebuild();
        }
    }

    public void Unskip(string folder)
    {
        if (skipped.Remove(folder))
        {
            Rebuild();
        }
    }

    /// <summary>A rescan: nothing on the disk changed, yet the revision moves.</summary>
    public void Rescan() => Rebuild();

    /// <summary>The folders holding library tracks right inside <paramref name="path"/> (null: the library folders themselves).</summary>
    public List<LibrarySubfolder> Subfolders(string? path)
    {
        var dirs = Tracks.Select(t => FolderPlace.Parent(t.Path)).ToList();
        IEnumerable<string> found = path is null
            ? folders
            : dirs.Where(d => d != path && FolderPlace.IsInside(d, path))
                .Select(d => Path.Join(path, FolderPlace.Parts(d[path.Length..])[0]))
                .Distinct(StringComparer.Ordinal)
                .Order(StringComparer.OrdinalIgnoreCase);
        return [.. found.Select(f => new LibrarySubfolder
        {
            Path = f,
            Name = FolderPlace.Name(f),
            Tracks = Tracks.Count(t => FolderPlace.IsInside(t.Path, f)),
            HasSubfolders = dirs.Any(d => d != f && FolderPlace.IsInside(d, f)),
        })];
    }

    /// <summary>The engine's album id: FNV-1a of "artist\u001ftitle" in lower case, as 16 hex digits.</summary>
    public static string AlbumId(string artist, string title)
    {
        ulong h = 0xcbf29ce484222325;
        foreach (byte b in System.Text.Encoding.UTF8.GetBytes($"{artist.ToLowerInvariant()}\u001f{title.ToLowerInvariant()}"))
        {
            h ^= b;
            h *= 0x100000001b3;
        }
        return h.ToString("x16", System.Globalization.CultureInfo.InvariantCulture);
    }

    /// <summary>The albums and tracks the folders as they stand hold, grouped and ordered as the engine does it.</summary>
    private void Rebuild()
    {
        Revision++;
        var albums = new List<Album>();
        var tracks = new List<LibTrack>();
        TrackDynamics.Clear();
        AlbumDynamics.Clear();
        for (int n = 0; n < Specs.Count; n++)
        {
            var spec = Specs[n];
            string id = AlbumId(spec.Artist, spec.Title);
            var indices = new List<int>();
            for (int i = 0; i < spec.Tracks.Count; i++)
            {
                var (title, secs) = spec.Tracks[i];
                string path = spec.Paths?[i] ?? Path.Join(spec.Root, spec.Artist, $"{spec.Title} ({spec.Year})", $"{i + 1:00} {title}.{(spec.Format == "MP3" ? "mp3" : "flac")}");
                if (!folders.Any(f => FolderPlace.IsInside(path, f)) || skipped.Any(s => FolderPlace.IsInside(path, s)))
                {
                    continue;
                }
                bool lossless = spec.Format != "MP3";
                indices.Add(tracks.Count);
                tracks.Add(new LibTrack
                {
                    Path = path,
                    Title = title,
                    Artist = spec.Artist,
                    AlbumArtist = spec.Artist,
                    Album = spec.Title,
                    Genre = spec.Genre,
                    Year = spec.Year,
                    TrackNumber = i + 1,
                    Duration = secs,
                    SampleRate = spec.Rate,
                    Bits = spec.Bits,
                    Format = spec.Format,
                    Lossless = lossless,
                    HasCover = true,
                    Size = (long)(secs * spec.Rate * 6),
                    // (The "recently added" order is the design's: Paper Moons the newest.)
                    Mtime = 1_700_000_000 + (Specs.Count - n) * 86_400L,
                    AlbumId = id,
                    HiRes = lossless && (spec.Rate > 48000 || spec.Bits > 16),
                });
                if (spec.Dr?[i] is double dr)
                {
                    TrackDynamics[path] = new Dynamics { Dr = dr, Lra = 9, Lufs = -24 + dr / 2 - i * 0.4 };
                }
            }
            if (indices.Count == 0)
            {
                continue;
            }
            var own = indices.Select(i => tracks[i]).ToList();
            albums.Add(new Album
            {
                Id = id,
                Title = spec.Title,
                Artist = spec.Artist,
                Year = spec.Year,
                Genre = spec.Genre,
                Tracks = indices,
                Duration = own.Sum(t => t.Duration),
                MaxRate = spec.Rate,
                MaxBits = spec.Bits,
                Format = spec.Format,
                HiRes = own.Any(t => t.HiRes),
                HasCover = true,
                TrackCount = indices.Count,
            });
            if (spec.Dr is not null && own.Count == spec.Tracks.Count)
            {
                AlbumDynamics[id] = new Dynamics { Dr = 13, Lra = 9 };
            }
        }
        Albums = albums;
        Tracks = tracks;
    }

    private static List<Spec> MakeSpecs()
    {
        static IReadOnlyList<(string, double)> T(params string[] titles) => [.. titles.Select((t, i) => (t, 190.0 + i * 53 % 230))];
        string winter = Path.Join(Music, "Halvorsen Quartet", "Strings in Winter (2021)");
        return
        [
            new(Music, "Ada Marlow", "Paper Moons", "2017", "Jazz", 48000, 24, "FLAC", "design-paper-moons", T("Lanterns", "Paper Moons", "Night Market", "Slow Tide", "Origami")),
            new(Music, "Echo Field", "Signal Path", "2020", "Electronic", 44100, null, "MP3", "design-signal-path", T("Carrier", "Signal Path", "Phase", "Return")),
            new(Music, "Halvorsen Quartet", "Strings in Winter", "2021", "Chamber", 192000, 24, "FLAC", "strings-in-winter-design",
                [("I. Allegro", 251), ("II. Adagio", 438), ("III. Scherzo", 302), ("IV. Finale", 400), ("Encore: Vinterlys", 206)],
                Paths: [.. new[] { "01 I. Allegro", "02 II. Adagio", "03 III. Scherzo", "04 IV. Finale", "05 Encore Vinterlys" }.Select(f => Path.Join(winter, f + ".flac"))],
                Dr: [13, 12, 13, 12, 13]),
            new(HiRes, "Halvorsen Quartet", "Surround Sessions", "2023", "Chamber", 96000, 24, "FLAC", "design-surround-sessions", T("Front", "Centre", "Rear", "Height")),
            new(Music, "Nordlys Ensemble", "Quiet Harbour", "2019", "Ambient", 44100, 16, "FLAC", "design-quiet-harbour", T("Moorings", "Fog Bell", "Low Light", "Harbour Lights")),
            new(Music, "Fennel", "City Rain", "2015", "Rock", 44100, 16, "FLAC", "design-city-rain", T("Umbrellas", "City Rain", "Neon", "Puddles")),
            new(HiRes, "Clara Voss", "Glasshouse", "2022", "Classical", 96000, 24, "FLAC", "design-glasshouse", T("Panes", "Glasshouse", "Glass Garden")),
            new(Music, "Ada Marlow", "Low Tide", "2012", "Jazz", 44100, 16, "FLAC", "design-low-tide", T("Low Tide", "Ebb", "Breakwater")),
            new(Music, "Echo Field", "After Hours", "2018", "Electronic", 48000, 24, "FLAC", "design-after-hours", T("After Hours", "Night Bus", "Static")),
            new(Music, "Ada Marlow", "Paper Moons II", "2019", "Jazz", 48000, 24, "FLAC", "design-paper-moons", T("Kites", "Paper Moons II", "Fold")),
        ];
    }
}
