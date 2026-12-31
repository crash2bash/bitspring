namespace BitSpring.Model;

// Where in the library the queue was started (Android's PlayedFrom.kt, the Apple app's
// PlayedFrom.swift): an album's page, a folder, the track list, a playlist. A click on the
// playing track's cover (the bar at the foot's, Now Playing's) leads back there; a right-click
// offers the album, the artist and the folder whatever it was started from.

/// <summary>What the queue was started from: the kinds Android and the Apple app keep, in their words.</summary>
public enum PlayedFromKind
{
    Album,
    Folder,
    Tracks,
    Playlist,
}

/// <summary>
/// Where in the library the queue was started: its <see cref="Kind"/> and <see cref="Value"/>
/// (the album's id, the folder's path, the playlist's id; empty for the track list).
/// </summary>
public sealed record PlayedFrom(PlayedFromKind Kind, string Value = "")
{
    /// <summary>As kept in the settings (<c>playedFrom</c>, Android's very words): "folder\tC:\Music\…".</summary>
    public string Encoded => $"{Kind.ToString().ToLowerInvariant()}\t{Value}";

    /// <summary>What <see cref="Encoded"/> made; null for nothing, or a kind this app doesn't know.</summary>
    public static PlayedFrom? Decode(string? s)
    {
        if (string.IsNullOrEmpty(s))
        {
            return null;
        }
        int tab = s.IndexOf('\t', StringComparison.Ordinal);
        string kind = tab < 0 ? s : s[..tab];
        string value = tab < 0 ? "" : s[(tab + 1)..];
        PlayedFromKind? known = kind switch
        {
            "album" => PlayedFromKind.Album,
            "folder" => PlayedFromKind.Folder,
            "tracks" => PlayedFromKind.Tracks,
            "playlist" => PlayedFromKind.Playlist,
            _ => null,
        };
        return known is { } k ? new PlayedFrom(k, value) : null;
    }
}

/// <summary>Where a click on the playing track's cover leads.</summary>
public abstract record CoverPlace
{
    private CoverPlace()
    {
    }

    /// <summary>The track's album (also for anything started elsewhere: streaming, a file opened, the queue).</summary>
    public sealed record Album : CoverPlace;

    /// <summary>The folder its file is in, in the Folders section.</summary>
    public sealed record Folder : CoverPlace;

    /// <summary>The Tracks section.</summary>
    public sealed record Tracks : CoverPlace;

    /// <summary>The Network section, as it was left (a track found there is in no library).</summary>
    public sealed record Network : CoverPlace;

    /// <summary>That playlist's page.</summary>
    public sealed record Playlist(string Id) : CoverPlace;

    /// <summary>
    /// Back to where the queue was started, while the track playing still belongs to it: a track
    /// from elsewhere (added to the queue later) leads to its album. A folder counts the track's
    /// file anywhere below it; a playlist and the track list take what they were given. A track on
    /// the network leads to its section, whatever the queue was started from (Android's too).
    /// </summary>
    public static CoverPlace Of(PlayedFrom? from, string trackPath) => from?.Kind switch
    {
        _ when BitSpring.Model.Network.IsNetworkPath(trackPath) => new Network(),
        PlayedFromKind.Folder when from.Value.Length > 0 && FolderPlace.IsInside(Format.FilePath(trackPath), from.Value) => new Folder(),
        PlayedFromKind.Tracks => new Tracks(),
        PlayedFromKind.Playlist when from.Value.Length > 0 => new Playlist(from.Value),
        _ => new Album(),
    };
}
