namespace BitSpring.Model;

// Music on the network, browsed and played where it is (docs/network-sources.md): media servers
// (UPnP/DLNA) and computers with shared folders (SMB), as the `network_*` commands answer them
// (network.rs's NetServer and NetEntry). Unlike Qobuz and TIDAL, every build has them.

/// <summary>A media server or a computer with shared folders.</summary>
public sealed record NetServer
{
    /// <summary>"dlna:&lt;udn&gt;" or "smb://&lt;host&gt;".</summary>
    public required string Id { get; set; }

    /// <summary>"dlna" or "smb".</summary>
    public string Kind { get; set; } = "dlna";

    public string Name { get; set; } = "";

    /// <summary>The model ("Synology DS220+"), or the host's address.</summary>
    public string Detail { get; set; } = "";

    /// <summary>Kept between runs (a computer added by hand, a media server browsed before): it can be forgotten.</summary>
    public bool Saved { get; set; }

    /// <summary>Seen on the network now (a saved media server may not be).</summary>
    public bool Online { get; set; }

    public bool IsComputer => Kind == "smb";

    /// <summary>A computer's host ("nas.local"); null for a media server.</summary>
    public string? Host => Id.StartsWith(Network.SmbScheme, StringComparison.OrdinalIgnoreCase) ? Id[Network.SmbScheme.Length..] : null;
}

/// <summary>One entry of a folder: a folder to open, or a track to play.</summary>
public sealed record NetEntry
{
    /// <summary>"folder" or "track".</summary>
    public string Kind { get; set; } = "track";

    /// <summary>A folder's id (for <c>network_browse</c>), a track's address (its path in the queue).</summary>
    public required string Id { get; set; }

    /// <summary>A share's file shows its name without the extension.</summary>
    public string Title { get; set; } = "";
    public string? Artist { get; set; }
    public string? Album { get; set; }
    public string? AlbumArtist { get; set; }
    public string? Genre { get; set; }
    public int? Year { get; set; }
    public int? TrackNumber { get; set; }
    public int? DiscNumber { get; set; }

    /// <summary>Seconds (media servers say; shares don't).</summary>
    public double? Duration { get; set; }

    /// <summary>"FLAC 24/96", "DSF", "MP3".</summary>
    public string? Format { get; set; }

    /// <summary>A picture to ask <c>network_art</c> for (lazily: only rows on screen).</summary>
    public string? Art { get; set; }

    public bool IsFolder => Kind == "folder";

    public bool IsTrack => Kind == "track";
}

/// <summary>The rules of network addresses, apart from any screen.</summary>
public static class Network
{
    public const string SmbScheme = "smb://";

    /// <summary>
    /// A track that lives on the network (a media server's <c>http://</c> address, a share's
    /// <c>smb://</c>): played where it is, never a file here, so none of what only a file can have
    /// (a heart, stars, the quality check, a blind test, a folder to show) is offered for it.
    /// </summary>
    public static bool IsNetworkPath(string? path) =>
        path is not null
        && (path.StartsWith("http://", StringComparison.OrdinalIgnoreCase)
            || path.StartsWith("https://", StringComparison.OrdinalIgnoreCase)
            || path.StartsWith(SmbScheme, StringComparison.OrdinalIgnoreCase));

    /// <summary>
    /// The bytes of a picture <c>network_art</c> answered (<c>data:image/jpeg;base64,…</c>); null
    /// for anything else, or what doesn't read.
    /// </summary>
    public static byte[]? PictureBytes(string? dataUrl)
    {
        if (dataUrl is null || !dataUrl.StartsWith("data:", StringComparison.OrdinalIgnoreCase))
        {
            return null;
        }
        int comma = dataUrl.IndexOf(',', StringComparison.Ordinal);
        if (comma < 0 || !dataUrl.AsSpan(0, comma).EndsWith(";base64", StringComparison.OrdinalIgnoreCase))
        {
            return null;
        }
        try
        {
            byte[] bytes = Convert.FromBase64String(dataUrl[(comma + 1)..]);
            return bytes.Length > 0 ? bytes : null;
        }
        catch (FormatException)
        {
            return null;
        }
    }
}
