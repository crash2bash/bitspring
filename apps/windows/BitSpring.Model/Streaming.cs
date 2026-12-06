namespace BitSpring.Model;

// Qobuz and TIDAL as the `streaming_*` commands answer them (api.ts's StreamingStatus, Account,
// STrack, SAlbum, SPlaylist; crates/streaming), the shapes the lists take them in (api.ts's
// streamToLib, entryFromStream), and the sign-in page's rule (native.rs). The Apple app's
// Streaming.swift is the twin. Only the builds from the website have the services (cargo feature
// `streaming`); every other build's core answers `available: false` and the screens show none of it.

public sealed record StreamingAccount
{
    public string Service { get; set; } = "qobuz";
    public bool SignedIn { get; set; }
    public string? User { get; set; }
    /// <summary>What the service says of the account ("needPlan": no plan that streams lossless).</summary>
    public string? Note { get; set; }
}

public sealed record StreamingStatus
{
    /// <summary>This build has the services at all.</summary>
    public bool Available { get; set; }
    public IReadOnlyList<StreamingAccount> Accounts { get; set; } = [];
    /// <summary>"max" | "hires96" | "cd"</summary>
    public string Quality { get; set; } = "max";
}

/// <summary>A track of a service.</summary>
public sealed record STrack
{
    public required string Uri { get; set; }
    public string? Service { get; set; }
    public string Id { get; set; } = "";
    public string Title { get; set; } = "";
    public string? Artist { get; set; }
    public string? Album { get; set; }
    public string? AlbumId { get; set; }
    public string? AlbumArtist { get; set; }
    public string? Year { get; set; }
    public double Duration { get; set; }
    public int? TrackNumber { get; set; }
    public int? DiscNumber { get; set; }
    public string? Cover { get; set; }
    public string? Isrc { get; set; }
    public int? Bits { get; set; }
    public int? Rate { get; set; }
    public bool HiRes { get; set; }
    public bool Streamable { get; set; } = true;

    /// <summary>As a playlist line (api.ts's <c>entryFromStream</c>).</summary>
    public PlaylistEntry ToEntry() => new()
    {
        Uri = Uri,
        Title = Title,
        Artist = Artist,
        Album = Album,
        Duration = Duration > 0 ? Duration : null,
        Isrc = Isrc,
    };
}

/// <summary>An album of a service.</summary>
public sealed record SAlbum
{
    public required string Id { get; set; }
    public string? Service { get; set; }
    public string Title { get; set; } = "";
    public string Artist { get; set; } = "";
    public string? Year { get; set; }
    public string? Genre { get; set; }
    /// <summary>The artwork's address (an https URL from the real core; a local file from the stand-in).</summary>
    public string? Cover { get; set; }
    public int TrackCount { get; set; }
    public double Duration { get; set; }
    public int? Bits { get; set; }
    public int? Rate { get; set; }
    public bool HiRes { get; set; }
}

public sealed record SPlaylist
{
    public required string Id { get; set; }
    public string? Service { get; set; }
    public string Name { get; set; } = "";
    public int TrackCount { get; set; }
    public string? Cover { get; set; }
    public string? Owner { get; set; }
}

public sealed record StreamSearch
{
    public IReadOnlyList<SAlbum> Albums { get; set; } = [];
    public IReadOnlyList<STrack> Tracks { get; set; } = [];
}

public sealed record StreamAlbumPage
{
    public required SAlbum Album { get; set; }
    public IReadOnlyList<STrack> Tracks { get; set; } = [];
}

public sealed record StreamPlaylistPage
{
    public required SPlaylist Playlist { get; set; }
    public IReadOnlyList<STrack> Tracks { get; set; } = [];
}

/// <summary>The <c>streaming-login</c> event: the service's sign-in page, and the address it sends the browser back to once done.</summary>
public sealed record LoginPage
{
    public string Url { get; set; } = "";
    public string Redirect { get; set; } = "";
}

/// <summary>
/// The sign-in page's rule (native.rs): a navigation to the redirect address is the answer (sent
/// once, the navigation itself cancelled); the page closed before that is a "no" (null), sent once.
/// </summary>
public sealed class SignInRule(LoginPage page)
{
    public LoginPage Page { get; } = page;

    /// <summary>The answer has gone to the core.</summary>
    public bool Answered { get; private set; }

    public static bool IsRedirect(string? url, string redirect) =>
        url is not null && redirect.Length > 0 && url.StartsWith(redirect, StringComparison.Ordinal);

    /// <summary>A navigation about to happen: what to send the core (null: nothing), and whether to let it happen.</summary>
    public (string? Send, bool Allow) Navigation(string? url)
    {
        if (!IsRedirect(url, Page.Redirect))
        {
            return (null, true);
        }
        string? send = Answered ? null : url;
        Answered = true;
        return (send, false);
    }

    /// <summary>The page closed: whether to tell the core it was given up.</summary>
    public bool Closed()
    {
        bool tell = !Answered;
        Answered = true;
        return tell;
    }
}

/// <summary>The sections of a signed-in service (stream.tab).</summary>
public enum StreamTab
{
    Search,
    Favorites,
    Playlists,
}

public static class Streaming
{
    public static readonly IReadOnlyList<string> Services = ["qobuz", "tidal"];

    /// <summary>The qualities in the order offered, best first.</summary>
    public static readonly IReadOnlyList<string> Qualities = ["max", "hires96", "cd"];

    public static string ServiceName(string service) => service switch
    {
        "qobuz" => "Qobuz",
        "tidal" => "TIDAL",
        _ => service,
    };

    /// <summary>"qobuz" for qobuz:track:…, null for a file.</summary>
    public static string? ServiceOf(string? path)
    {
        if (path is null)
        {
            return null;
        }
        foreach (string service in Services)
        {
            if (path.StartsWith(service + ":track:", StringComparison.Ordinal))
            {
                return service;
            }
        }
        return null;
    }

    public static string Name(this StreamTab tab) => tab switch
    {
        StreamTab.Favorites => "favorites",
        StreamTab.Playlists => "playlists",
        _ => "search",
    };

    public static StreamTab ParseTab(string? name) => name switch
    {
        "favorites" => StreamTab.Favorites,
        "playlists" => StreamTab.Playlists,
        _ => StreamTab.Search,
    };

    extension(Strings s)
    {
        /// <summary>"Qobuz 24/96": a service's album or track as its badge says it ("Qobuz" when the format isn't known).</summary>
        public string StreamBadge(string? service, int? bits, int? rate, bool hiRes)
        {
            string name = ServiceName(service ?? "");
            string? res = rate is int r && r > 0 ? s.Resolution(bits, r) : hiRes ? "hi-res" : null;
            return res is null ? name : $"{name} {res}";
        }
    }
}
