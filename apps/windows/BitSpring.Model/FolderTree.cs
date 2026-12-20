using System.Text.RegularExpressions;

namespace BitSpring.Model;

// The library's Folders section: the tracks by the folders their files are in, from the library
// folders down (Android's FolderTree.kt). Built from the library's own list (what the scan found),
// not from the disk: a folder shows once a scan has found music in it, a folder with no music in
// it (scans, artwork) never shows, and a CD image with a CUE sheet shows as its tracks.

/// <summary>A folder holding library tracks, itself or somewhere below.</summary>
public sealed partial class FolderNode
{
    private readonly List<FolderNode> folders = [];
    private readonly List<LibTrack> tracks = [];

    internal FolderNode(string path, FolderNode? parent)
    {
        Path = path;
        Parent = parent;
    }

    /// <summary>The folder's path (the one the files' paths start with).</summary>
    public string Path { get; }

    /// <summary>Its parent in the tree: null for a top folder (a library folder).</summary>
    public FolderNode? Parent { get; }

    public string Name => FolderPlace.Name(Path);

    /// <summary>The folders right inside, in name order.</summary>
    public IReadOnlyList<FolderNode> Folders => folders;

    /// <summary>The tracks whose files are right inside, in file name order (a CUE image's in sheet order).</summary>
    public IReadOnlyList<LibTrack> Tracks => tracks;

    /// <summary>How many tracks there are here and below, and how long they play.</summary>
    public int TrackCount { get; private set; }

    public double Duration { get; private set; }

    /// <summary>The best resolution here and below (bits null for lossy only), and whether any track is hi-res.</summary>
    public int? MaxBits { get; private set; }

    public int MaxRate { get; private set; }

    public bool HiRes { get; private set; }

    /// <summary>The one format of every track here and below ("FLAC"), or null when they differ.</summary>
    public string? Format { get; private set; }

    /// <summary>An album whose cover stands for the folder: the first one with a cover, its own files first.</summary>
    public string? CoverAlbum { get; private set; }

    /// <summary>Whether a track right here comes from a CD image cut by a CUE sheet.</summary>
    public bool Cue { get; private set; }

    /// <summary>The album when every track here and below is from one (its page can open), else null.</summary>
    public string? AlbumId { get; private set; }

    /// <summary>Every track here and below, in the order shown: the folders first, then the files here.</summary>
    public List<LibTrack> AllTracks() => AllTracks(t => t);

    /// <summary>
    /// Everything below, as <see cref="AllTracks()"/>, each folder's own tracks put in order by
    /// <paramref name="each"/> (the order chosen for a folder's tracks); the folders' order stays.
    /// </summary>
    public List<LibTrack> AllTracks(Func<IReadOnlyList<LibTrack>, IReadOnlyList<LibTrack>> each)
    {
        var into = new List<LibTrack>(TrackCount);
        Collect(into, each);
        return into;
    }

    /// <summary>The folders from the top down to this one (this one last).</summary>
    public List<FolderNode> Chain()
    {
        var chain = new List<FolderNode>();
        for (var f = this; f is not null; f = f.Parent)
        {
            chain.Add(f);
        }
        chain.Reverse();
        return chain;
    }

    private void Collect(List<LibTrack> into, Func<IReadOnlyList<LibTrack>, IReadOnlyList<LibTrack>> each)
    {
        foreach (var f in folders)
        {
            f.Collect(into, each);
        }
        into.AddRange(each(tracks));
    }

    internal FolderNode Child(string path)
    {
        var child = new FolderNode(path, this);
        folders.Add(child);
        return child;
    }

    internal void Add(LibTrack track) => tracks.Add(track);

    /// <summary>
    /// Keeps the better of the resolution so far and <paramref name="bits"/>/<paramref name="rate"/>,
    /// as a pair from one track (24/48 and 16/96 make 24/48): more bits first, then the higher rate.
    /// </summary>
    private void Best(int? bits, int rate)
    {
        int b = bits ?? 0;
        int now = MaxBits ?? 0;
        if (MaxRate == 0 || b > now || (b == now && rate > MaxRate))
        {
            MaxBits = bits;
            MaxRate = rate;
        }
    }

    /// <summary>Sorts everything below and works the sums out, the deepest folders first.</summary>
    internal void Finish(TextOrder order, Func<string, bool> hasCover)
    {
        foreach (var f in folders)
        {
            f.Finish(order, hasCover);
        }
        folders.Sort((a, b) => order.Compare(a.Name, b.Name) is int c and not 0 ? c : string.CompareOrdinal(a.Path, b.Path));
        var places = tracks.Select(t => new TrackPlace(t)).ToList();
        places.Sort((a, b) => TrackPlace.Compare(a, b, order));
        tracks.Clear();
        tracks.AddRange(places.Select(p => p.Track));

        var formats = new HashSet<string>();
        var albums = new HashSet<string>();
        bool mixed = false;
        bool albumless = false;
        foreach (var t in tracks)
        {
            TrackCount++;
            Duration += t.Duration;
            if (t.Lossless && t.SampleRate > 0)
            {
                Best(t.Bits, t.SampleRate);
            }
            HiRes |= t.HiRes;
            formats.Add(t.Format);
            if (t.AlbumId.Length == 0)
            {
                albumless = true;
            }
            else
            {
                albums.Add(t.AlbumId);
            }
            Cue |= t.Path.Contains("#cue:", StringComparison.Ordinal);
            if (CoverAlbum is null && t.AlbumId.Length > 0 && hasCover(t.AlbumId))
            {
                CoverAlbum = t.AlbumId;
            }
        }
        foreach (var f in folders)
        {
            TrackCount += f.TrackCount;
            Duration += f.Duration;
            if (f.MaxRate > 0)
            {
                Best(f.MaxBits, f.MaxRate);
            }
            HiRes |= f.HiRes;
            if (f.Format is null)
            {
                mixed = true;
            }
            else
            {
                formats.Add(f.Format);
            }
            if (f.AlbumId is null)
            {
                albumless = true;
            }
            else
            {
                albums.Add(f.AlbumId);
            }
            CoverAlbum ??= f.CoverAlbum;
        }
        Format = !mixed && formats.Count == 1 ? formats.First() : null;
        AlbumId = !albumless && albums.Count == 1 ? albums.First() : null;
    }

    /// <summary>A track's place in its folder: its file, that file's name, where it starts in the file.</summary>
    private sealed partial class TrackPlace(LibTrack track)
    {
        public LibTrack Track { get; } = track;
        public string File { get; } = BitSpring.Model.Format.FilePath(track.Path);
        public long Start { get; } = StartInFile(track.Path);

        /// <summary>The files of a folder in name order ("2" before "10"), a CUE or SACD image's tracks in its own order.</summary>
        public static int Compare(TrackPlace a, TrackPlace b, TextOrder order)
        {
            if (a.File == b.File)
            {
                return a.Start.CompareTo(b.Start) is int c and not 0 ? c : string.CompareOrdinal(a.Track.Path, b.Track.Path);
            }
            return order.Compare(FolderPlace.Name(a.File), FolderPlace.Name(b.File)) is int n and not 0 ? n : string.CompareOrdinal(a.File, b.File);
        }

        /// <summary>Where a track starts in its file: a CUE track's frame, a SACD image's track number; 0 for a whole file.</summary>
        private static long StartInFile(string path)
        {
            var m = CueStart().Match(path);
            if (!m.Success)
            {
                m = SacdTrack().Match(path);
            }
            return m.Success && long.TryParse(m.Groups[1].ValueSpan, out long n) ? n : 0;
        }

        [GeneratedRegex(@"#cue:(\d+)-")]
        private static partial Regex CueStart();

        [GeneratedRegex(@"#sacd:(\d+)$")]
        private static partial Regex SacdTrack();
    }
}

/// <summary>The tree: the top folders and every folder by its path.</summary>
public sealed class FolderTree
{
    public static readonly FolderTree Empty = new([], new Dictionary<string, FolderNode>());

    private readonly IReadOnlyDictionary<string, FolderNode> byPath;

    private FolderTree(IReadOnlyList<FolderNode> roots, IReadOnlyDictionary<string, FolderNode> byPath)
    {
        Roots = roots;
        this.byPath = byPath;
    }

    /// <summary>The library folders that hold tracks, in name order.</summary>
    public IReadOnlyList<FolderNode> Roots { get; }

    /// <summary>Where the section starts: with one library folder, inside it; with several, the list of them (null).</summary>
    public FolderNode? Start => Roots.Count == 1 ? Roots[0] : null;

    /// <summary>The folder at <paramref name="path"/>, if it holds tracks (itself or below).</summary>
    public FolderNode? Find(string? path) => path is not null ? byPath.GetValueOrDefault(path) : null;

    /// <summary>
    /// The folder at <paramref name="path"/>, or else the nearest folder above it still in the
    /// tree (a filter can leave a folder empty; a scan can take it away), or else the start.
    /// </summary>
    public FolderNode? Nearest(string? path)
    {
        if (path is null)
        {
            return Start;
        }
        string p = path;
        while (true)
        {
            if (byPath.TryGetValue(p, out var node))
            {
                return node;
            }
            string up = FolderPlace.Parent(p);
            if (up == p)
            {
                return Start;
            }
            p = up;
        }
    }

    /// <summary>The folder above <paramref name="node"/> as the section shows it: null for the start.</summary>
    public FolderNode? Up(FolderNode node) => node == Start ? null : node.Parent;

    /// <summary>The folder holding the file of the track at <paramref name="path"/> (a CUE track's: its image's), if in the tree.</summary>
    public FolderNode? FolderOf(string path) => byPath.GetValueOrDefault(FolderPlace.Parent(Format.FilePath(path)));

    /// <summary>
    /// The folder whose own files come after <paramref name="node"/>'s in the order "Play all" goes
    /// through the whole tree (<see cref="FolderNode.AllTracks()"/>): a folder's files after everything
    /// in its folders, the next library folder after the last of one. Folders with no files of their
    /// own are passed. Null after the last.
    /// </summary>
    public FolderNode? After(FolderNode node)
    {
        var next = NextInOrder(node);
        while (next is { Tracks.Count: 0 })
        {
            next = NextInOrder(next);
        }
        return next;
    }

    /// <summary>The deepest first folder of the one beside <paramref name="node"/>, or, from the last of them, the folder they are in.</summary>
    private FolderNode? NextInOrder(FolderNode node)
    {
        var beside = node.Parent?.Folders ?? Roots;
        int at = 0;
        while (at < beside.Count && beside[at] != node)
        {
            at++;
        }
        if (at >= beside.Count - 1)
        {
            // (The last one; or a node of another tree, which has no place in this one.)
            return at < beside.Count ? node.Parent : null;
        }
        var first = beside[at + 1];
        while (first.Folders.Count > 0)
        {
            first = first.Folders[0];
        }
        return first;
    }

    /// <summary>
    /// The search inside <paramref name="from"/> (everywhere for null): the folders whose names
    /// hold <paramref name="term"/>, and the tracks whose title, artist, album or file name do.
    /// </summary>
    public (List<FolderNode> Folders, List<LibTrack> Tracks) Search(FolderNode? from, string term)
    {
        var found = new List<FolderNode>();
        var tracks = new List<LibTrack>();
        void Walk(FolderNode f)
        {
            foreach (var c in f.Folders)
            {
                if (c.Name.Contains(term, StringComparison.OrdinalIgnoreCase))
                {
                    found.Add(c);
                }
                Walk(c);
            }
            tracks.AddRange(f.Tracks.Where(t => Matches(t, term)));
        }
        if (from is not null)
        {
            Walk(from);
        }
        else
        {
            foreach (var r in Roots)
            {
                if (r.Name.Contains(term, StringComparison.OrdinalIgnoreCase))
                {
                    found.Add(r);
                }
                Walk(r);
            }
        }
        return (found, tracks);
    }

    private static bool Matches(LibTrack t, string term) =>
        t.Title.Contains(term, StringComparison.OrdinalIgnoreCase)
        || (t.Artist?.Contains(term, StringComparison.OrdinalIgnoreCase) ?? false)
        || (t.AlbumArtist?.Contains(term, StringComparison.OrdinalIgnoreCase) ?? false)
        || (t.Album?.Contains(term, StringComparison.OrdinalIgnoreCase) ?? false)
        || FolderPlace.Name(Format.FilePath(t.Path)).Contains(term, StringComparison.OrdinalIgnoreCase);

    /// <summary>
    /// The tree of <paramref name="tracks"/> under <paramref name="libraryFolders"/>. A track
    /// outside all of them makes its own folder a top one. <paramref name="hasCover"/>: whether
    /// the album with this id has a cover to show.
    /// </summary>
    public static FolderTree Build(IEnumerable<LibTrack> tracks, IReadOnlyList<string> libraryFolders, TextOrder order, Func<string, bool> hasCover)
    {
        // The deepest library folder that holds a path is its top (one folder can sit inside another).
        var tops = libraryFolders
            .Select(f => f.TrimEnd('/', '\\') is { Length: > 0 } t && !t.EndsWith(':') ? t : f)
            .Distinct()
            .OrderByDescending(f => f.Length)
            .ToList();
        var byPath = new Dictionary<string, FolderNode>();
        var roots = new List<FolderNode>();

        FolderNode Node(string dir, string top)
        {
            if (byPath.TryGetValue(dir, out var known))
            {
                return known;
            }
            string up = FolderPlace.Parent(dir);
            // (A path that never reaches its top: a root of its own rather than a loop.)
            if (dir == top || up == dir)
            {
                var root = new FolderNode(dir, null);
                byPath[dir] = root;
                roots.Add(root);
                return root;
            }
            var node = Node(up, top).Child(dir);
            byPath[dir] = node;
            return node;
        }

        foreach (var t in tracks)
        {
            string dir = FolderPlace.Parent(Format.FilePath(t.Path));
            string top = tops.FirstOrDefault(f => FolderPlace.IsInside(dir, f)) ?? dir;
            Node(dir, top).Add(t);
        }
        foreach (var r in roots)
        {
            r.Finish(order, hasCover);
        }
        roots.Sort((a, b) => order.Compare(a.Name, b.Name) is int c and not 0 ? c : string.CompareOrdinal(a.Path, b.Path));
        return new FolderTree(roots, byPath);
    }
}
