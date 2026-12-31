using BitSpring.Model;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Media;
using Windows.UI.Text;

namespace BitSpring.App;

/// <summary>
/// What stage 7's XAML binds through (the playlists, the lyrics, the quality check, the blind
/// test, streaming): small functions from the stores' values to words, brushes and visibility.
/// </summary>
public static class MoreUi
{
    private static Brush Resource(string key) => (Brush)Application.Current.Resources[key];

    private static Strings Words => Session.Current.Store.Strings;

    // MARK: Playlists

    /// <summary>A line as a screen reader says it: "Frost, Halvorsen Quartet, 24/192".</summary>
    public static string LineName(string title, string artist, string badge) => Words.List(title, artist, badge);

    /// <summary>A line that isn't found is greyed.</summary>
    public static double LineOpacity(bool available) => available ? 1 : 0.55;

    public static FontStyle LineStyle(bool available) => available ? FontStyle.Normal : FontStyle.Italic;

    /// <summary>The heart shows on a favourite and on the line on show.</summary>
    public static double HeartOpacity(bool favorite, bool current) => favorite || current ? 1 : 0;

    /// <summary>The open playlist's lines can be moved and taken out (not a smart one's).</summary>
    public static bool LinesEditable() => !Session.Current.Playlists.IsSmart;

    // MARK: Lyrics

    /// <summary>The cover shows unless the lyrics are in its place.</summary>
    public static Visibility Unless(bool on) => Ui.Shown(!on);

    /// <summary>The lyrics key: a quiet fill while they show (the mock's key on).</summary>
    public static Brush KeyFill(bool on) => new SolidColorBrush(on ? Windows.UI.Color.FromArgb(0x1F, 0xFF, 0xFF, 0xFF) : Microsoft.UI.Colors.Transparent);

    public static string LyricsKeyName(Strings s, bool on) => s.T(on ? "lyrics.hide" : "lyrics.show");

    // MARK: Ratings

    /// <summary>The stars show where the ratings are on (the settings' switch).</summary>
    public static Visibility WhenRatings(bool on) => Ui.Shown(on);

    /// <summary>The rows' stars column: as wide as five small stars where the ratings are on, else none.</summary>
    public static GridLength RatingsColumn() => new(Session.Current.Settings.Ratings ? 85 : 0);

    /// <summary>A row's stars: where the ratings are on, on a file that can carry them.</summary>
    public static Visibility RatingsShown(bool markable) => Ui.Shown(markable && Session.Current.Settings.Ratings);

    /// <summary>The Now Playing screen's stars: the ratings on, a track that can carry them.</summary>
    public static Visibility NowStars(bool ratings, bool canMark) => Ui.Shown(ratings && canMark);

    // MARK: The quality check

    /// <summary>A track's badge: suspect in the caution colour, genuine as a quiet tick, the rest quiet words.</summary>
    public static Brush BadgeBrush(BadgeTone tone) => tone switch
    {
        BadgeTone.Suspect => new SolidColorBrush(Windows.UI.Color.FromArgb(0xFF, 0xFC, 0xE1, 0x00)),
        _ => Resource("MistBrush"),
    };

    public static Brush BadgeFill(BadgeTone tone) => tone switch
    {
        BadgeTone.Suspect => new SolidColorBrush(Windows.UI.Color.FromArgb(0x26, 0xFC, 0xE1, 0x00)),
        BadgeTone.Ok => new SolidColorBrush(Microsoft.UI.Colors.Transparent),
        _ => new SolidColorBrush(Windows.UI.Color.FromArgb(0x14, 0xFF, 0xFF, 0xFF)),
    };

    /// <summary>Genuine is a tick; the others say their verdict.</summary>
    public static string BadgeText(BadgeTone tone, string label) => tone == BadgeTone.Ok ? "" : label;

    public static Visibility BadgeTick(BadgeTone tone) => Ui.Shown(tone == BadgeTone.Ok);

    public static Visibility WhenBadge(BadgeTone tone) => Ui.Shown(tone != BadgeTone.None);

    /// <summary>The album page's line on the rip: in the caution colour when something is wrong with it.</summary>
    public static Brush FindingBrush(bool warns) => warns ? BadgeBrush(BadgeTone.Suspect) : Resource("MistDimBrush");

    public static bool Not(bool on) => !on;

    // MARK: The notices

    /// <summary>One notice at a time: this one, unless an earlier run's error report is up.</summary>
    public static bool WithoutCrash(bool wanted, bool crash) => wanted && !crash;

    public static Visibility WhenNoCrash(bool wanted, bool crash) => Ui.Shown(wanted && !crash);

    // MARK: Streaming

    public static Visibility WhenSignedIn(bool signedIn) => Ui.Shown(signedIn);

    public static Visibility WhenSignedOut(bool signedIn, bool available) => Ui.Shown(available && !signedIn);

    public static FontWeight Weight(bool on) => on ? FontWeights.SemiBold : FontWeights.Normal;

    /// <summary>"Search Qobuz"</summary>
    public static string SearchIn(Strings s, string service) => s.T("stream.searchIn", ("service", service));

    /// <summary>An InfoBar takes no room while it has nothing to say.</summary>
    public static Visibility WhenSet(object? thing) => Ui.Shown(thing is not null);

    public static string SignInTitle(Strings s, string service) => s.T("stream.signIn", ("service", service));

    /// <summary>Sign in, or the wait while the service's page is open.</summary>
    public static string SignInKey(Strings s, string service, bool signingIn) => signingIn ? s.T("stream.waiting") : SignInTitle(s, service);

    /// <summary>What the sign-in is, and the plan it needs (Streaming.svelte).</summary>
    public static string SignInText(Strings s, string service) =>
        s.Sentences(s.T("stream.signinText", ("service", Streaming.ServiceName(service))), s.T(service == "qobuz" ? "stream.needPlanQobuz" : "stream.needPlan"));

    /// <summary>The access is unofficial: the web player's way (Qobuz), the Android app's (TIDAL).</summary>
    public static string Unofficial(Strings s, string service) =>
        s.T(service == "qobuz" ? "stream.unofficialWeb" : "stream.unofficialAndroid", ("service", Streaming.ServiceName(service)));

    public static Visibility WhenLists(bool signedIn, bool open) => Ui.Shown(signedIn && !open);

    public static Visibility WhenPage(bool signedIn, bool open) => Ui.Shown(signedIn && open);

    public static Visibility WhenAny(IReadOnlyList<StreamAlbumItem> items) => Ui.Shown(items.Count > 0);

    public static Visibility WhenAnyTrack(IReadOnlyList<StreamTrackItem> items) => Ui.Shown(items.Count > 0);

    public static Visibility WhenAnyList(IReadOnlyList<StreamPlaylistItem> items) => Ui.Shown(items.Count > 0);

    /// <summary>Back: the chevron that points the way the page reads from.</summary>
    public static string BackGlyph(Strings s) => Ui.FlowOf(s) == FlowDirection.RightToLeft ? "" : "";

    // MARK: The network

    /// <summary>A media server's sign (an album), a computer's (a network drive).</summary>
    public static string ServerGlyph(bool computer) => computer ? "\uE8CE" : "\uE93C";

    /// <summary>A saved server not seen on the network now is drawn quieter.</summary>
    public static double ServerOpacity(bool online) => online ? 1 : 0.55;

    /// <summary>Under a server's name: what it is, and where ("Computer, nas.local").</summary>
    public static string ServerLine(string kind, string detail) => Words.List(kind, detail);

    /// <summary>A server as a screen reader says it: "Living room NAS, Computer, nas.local, Offline".</summary>
    public static string ServerName(string name, string kind, string detail, string badge) => Words.List(name, kind, detail, badge);

    /// <summary>A folder opens further: the chevron points the way the page reads.</summary>
    public static string ForwardGlyph() => Ui.FlowOf(Words) == FlowDirection.RightToLeft ? "\uE76B" : "\uE76C";

    /// <summary>A folder pinned as a screen reader says it: "hires, Living room NAS › Music, Offline".</summary>
    public static string PinName(string title, string where, string badge) => Words.List(title, where, badge);

    /// <summary>A folder's row as a screen reader says it: "hires", "Glasshouse, Clara Voss, Pinned".</summary>
    public static string FolderName(string title, string artist, bool pinned) => Words.List(title, artist, pinned ? Words.T("net.pinnedOne") : null);

    /// <summary>What the pin's key and its menu entry do: "Pin to Network", "Unpin".</summary>
    public static string PinWord(Strings s, bool pinned) => s.T(pinned ? "net.unpin" : "net.pin");

    /// <summary>The same for a row, made in the language of the moment.</summary>
    public static string PinEntry(bool pinned) => PinWord(Words, pinned);

    /// <summary>The pin to set, or the one to take out.</summary>
    public static string PinGlyph(bool pinned) => pinned ? "\uE77A" : "\uE718";

    /// <summary>"Servers" over them: with folders pinned above them, and any to head.</summary>
    public static Visibility WhenServersHead(bool pins, IReadOnlyList<NetServerItem> servers) => Ui.Shown(pins && servers.Count > 0);

    public static Visibility WhenServers(bool open) => Ui.Shown(!open);

    public static Visibility WhenFolder(bool open) => Ui.Shown(open);

    /// <summary>"Search again" and "Add a computer": with the list of servers.</summary>
    public static Visibility WhenServerKeys(bool open) => Ui.Shown(!open);

    /// <summary>The ring by the bar: while servers are looked for, or a folder is read.</summary>
    public static bool Busy(bool searching, bool loading) => searching || loading;

    public static Visibility WhenAnyFolder(IReadOnlyList<NetFolderItem> items) => Ui.Shown(items.Count > 0);

    public static Visibility WhenAnyNetTrack(IReadOnlyList<NetTrackItem> items) => Ui.Shown(items.Count > 0);
}
