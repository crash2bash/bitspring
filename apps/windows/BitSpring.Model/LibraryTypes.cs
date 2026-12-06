using System.Text.Json.Serialization;

namespace BitSpring.Model;

// The library's data, as the `library_*` commands answer it (api.ts's `Album`, `LibTrack`,
// `LibraryStatus`, `LibrarySubfolder`, `Dynamics`; the Apple app's LibraryTypes.swift). The core
// serialises camelCase. Settable properties, as in Types.cs: the source generator then keeps the
// initial value of a field the JSON leaves out.

/// <summary>
/// An album of the library (<c>library_albums</c>): the engine groups tracks by album artist (or
/// artist) and title; an untagged folder of files is an album named after its folder.
/// </summary>
public sealed record Album
{
    /// <summary>Stable across rescans: worked out from artist and title.</summary>
    public required string Id { get; set; }
    public required string Title { get; set; }
    public string Artist { get; set; } = "";
    public string? Year { get; set; }
    public string? Genre { get; set; }
    /// <summary>Indices into the track list (<c>library_tracks</c>), in play order (disc, number, path).</summary>
    public IReadOnlyList<int> Tracks { get; set; } = [];
    public double Duration { get; set; }
    /// <summary>The best format on the album: its rate (Hz) and bits.</summary>
    public int MaxRate { get; set; }
    public int? MaxBits { get; set; }
    public string Format { get; set; } = "";
    public bool HiRes { get; set; }
    public bool HasCover { get; set; }
    public int TrackCount { get; set; }

    /// <summary>A lossy format: its badge is dimmed (AlbumTile.svelte).</summary>
    [JsonIgnore]
    public bool Lossy => Format is "MP3" or "AAC" or "Vorbis" or "Opus";
}

/// <summary>A file of the library (<c>library_tracks</c>).</summary>
public sealed record LibTrack
{
    public required string Path { get; set; }
    public required string Title { get; set; }
    public string? Artist { get; set; }
    public string? AlbumArtist { get; set; }
    public string? Album { get; set; }
    public string? Genre { get; set; }
    public string? Year { get; set; }
    public int? TrackNumber { get; set; }
    public int? DiscNumber { get; set; }
    public double Duration { get; set; }
    public int SampleRate { get; set; }
    public int? Bits { get; set; }
    public int Channels { get; set; } = 2;
    public string Format { get; set; } = "";
    public bool Lossless { get; set; }
    public bool HasCover { get; set; }
    public long Size { get; set; }
    /// <summary>When the file last changed (seconds since 1970): the "recently added" order.</summary>
    public long Mtime { get; set; }
    public string AlbumId { get; set; } = "";
    public bool HiRes { get; set; }

    /// <summary>Whose music it is: the album artist where there is one, else the track's.</summary>
    [JsonIgnore]
    public string ArtistOf => AlbumArtist ?? Artist ?? "";
}

/// <summary>The library's folders and scan (<c>library_status</c>, and the answer of every folder command).</summary>
public sealed record LibraryStatus
{
    public IReadOnlyList<string> Folders { get; set; } = [];
    /// <summary>Folders the scan leaves out, with everything in them.</summary>
    public IReadOnlyList<string> Skipped { get; set; } = [];
    /// <summary>The folders of <see cref="Folders"/> a phone always has: they can be skipped, not removed (none on Windows).</summary>
    public IReadOnlyList<string> Fixed { get; set; } = [];
    /// <summary>[done, total] while a scan runs.</summary>
    public IReadOnlyList<int>? Scanning { get; set; }
    public int Albums { get; set; }
    public int Tracks { get; set; }
    public int Failed { get; set; }
    /// <summary>Moves after every scan: the albums and tracks are fetched again only then.</summary>
    public long Revision { get; set; }
    /// <summary>Android only: folders whose CUE sheets the system hides.</summary>
    public IReadOnlyList<string> Hidden { get; set; } = [];

    /// <summary>The scan's progress, while one runs.</summary>
    [JsonIgnore]
    public (int Done, int Total)? Progress => Scanning is [int done, int total] ? (done, total) : null;
}

/// <summary>A folder holding library tracks (<c>library_subfolders</c>): what "Skip a folder" walks through.</summary>
public sealed record LibrarySubfolder
{
    public required string Path { get; set; }
    public string Name { get; set; } = "";
    /// <summary>Tracks in it, at any depth.</summary>
    public int Tracks { get; set; }
    public bool HasSubfolders { get; set; }
}

/// <summary>What was measured of the dynamics of a track, or of an album as a whole.</summary>
public sealed record Dynamics
{
    /// <summary>The DR figure (not rounded): how far the peaks stand above the loudest passages.</summary>
    public double? Dr { get; set; }
    /// <summary>Loudness range (LRA) in LU.</summary>
    public double? Lra { get; set; }
    /// <summary>Integrated loudness, LUFS.</summary>
    public double? Lufs { get; set; }
    /// <summary>True peak, dBFS.</summary>
    public double? PeakDb { get; set; }
}

/// <summary>The dynamics measured so far (<c>dynamics</c>); <see cref="Tracks"/> is null when nothing changed since the revision asked with.</summary>
public sealed record DynamicsUpdate
{
    public long Rev { get; set; }
    /// <summary>By track path.</summary>
    public IReadOnlyDictionary<string, Dynamics>? Tracks { get; set; }
    /// <summary>By album id, for the albums measured whole.</summary>
    public IReadOnlyDictionary<string, Dynamics>? Albums { get; set; }
}

/// <summary>Folder paths in the user's words (folderPlace.ts; the Apple app's FolderPlace).</summary>
public static class FolderPlace
{
    private static readonly char[] Separators = ['/', '\\'];

    public static IReadOnlyList<string> Parts(string path) => path.Split(Separators, StringSplitOptions.RemoveEmptyEntries);

    /// <summary>The folder's own name ("Music" of <c>C:\Users\Alex\Music</c>).</summary>
    public static string Name(string path) => Parts(path) is { Count: > 0 } parts ? parts[^1] : path;

    /// <summary>The folder a path is in; a root stays itself (<c>E:\</c>, <c>/</c>).</summary>
    public static string Parent(string path)
    {
        string trimmed = path.Length > 1 ? path.TrimEnd(Separators) : path;
        int cut = trimmed.LastIndexOfAny(Separators);
        if (cut < 0)
        {
            return path;
        }
        // "E:\Music" → "E:\"; "/Music" → "/".
        return cut == 0 || (cut == 2 && trimmed[1] == ':') ? trimmed[..(cut + 1)] : trimmed[..cut];
    }

    /// <summary>Whether <paramref name="path"/> is <paramref name="folder"/> or something inside it (<c>D:\a\bc</c> is not inside <c>D:\a\b</c>).</summary>
    public static bool IsInside(string path, string folder)
    {
        if (path == folder)
        {
            return true;
        }
        string f = folder.EndsWith('/') || folder.EndsWith('\\') ? folder : folder + (folder.Contains('\\') ? "\\" : "/");
        return path.StartsWith(f, StringComparison.Ordinal);
    }

    /// <summary>
    /// The folder all of an album's files are in, when it is one that can be skipped
    /// (Library.svelte's <c>albumFolder</c>): inside a library folder, not one itself.
    /// </summary>
    public static string? AlbumFolder(IReadOnlyList<string> paths, IReadOnlyList<string> folders)
    {
        if (paths.Count == 0)
        {
            return null;
        }
        string common = Parent(BitSpring.Model.Format.FilePath(paths[0]));
        foreach (string p in paths.Select(BitSpring.Model.Format.FilePath))
        {
            while (!IsInside(p, common) && Parent(common) != common)
            {
                common = Parent(common);
            }
        }
        bool inLibrary = folders.Any(f => f != common && IsInside(common, f));
        return inLibrary && !folders.Contains(common) ? common : null;
    }
}
