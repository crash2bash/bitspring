using BitSpring.App.Theme;
using BitSpring.Model;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Media;

namespace BitSpring.App;

/// <summary>
/// The XAML's functions (<c>{x:Bind local:Ui.T(Store.Strings, 'nav.queue'), Mode=OneWay}</c>):
/// compiled bindings, no converters found by reflection. A binding with a property path among
/// its arguments runs again when that property changes, so a switch of language rewords
/// everything bound through <see cref="T"/>.
/// </summary>
public static class Ui
{
    /// <summary>The word for <paramref name="key"/> in <paramref name="strings"/>' language.</summary>
    public static string T(Strings strings, string key) => strings.T(key);

    public static Visibility Shown(bool on) => on ? Visibility.Visible : Visibility.Collapsed;

    public static Visibility Hidden(bool on) => on ? Visibility.Collapsed : Visibility.Visible;

    public static Visibility ShownIf(string? text) => string.IsNullOrEmpty(text) ? Visibility.Collapsed : Visibility.Visible;

    /// <summary>A title-bar key's second word: there while the title bar has room for it.</summary>
    public static Visibility ShownIfRoomy(string? text, bool compact) => compact ? Visibility.Collapsed : ShownIf(text);

    public static Visibility ShownIfAny(int count) => count > 0 ? Visibility.Visible : Visibility.Collapsed;

    /// <summary>Something is loaded (playing, paused, or finished and kept).</summary>
    public static bool IsSet(NowPlaying? now) => now is not null;

    /// <summary>The seek bar moves a track with a length.</summary>
    public static bool CanSeek(NowPlaying? now, double duration) => now is not null && duration > 0;

    /// <summary>The play key: not while a track is being started, and only with something to play.</summary>
    public static bool CanPlay(bool loading, NowPlaying? now, int queued) => !loading && (now is not null || queued > 0);

    public static bool IsRepeating(RepeatMode mode) => mode != RepeatMode.Off;

    // (x:Bind can't nest one function in another's arguments: these are the pairs it needs.)

    public static Brush RepeatBrush(RepeatMode mode) => KeyBrush(IsRepeating(mode));

    public static double RepeatDot(RepeatMode mode) => Opaque(IsRepeating(mode));

    public static Visibility WhenIdle(NowPlaying? now) => Shown(now is null);

    public static Visibility WhenLoaded(NowPlaying? now) => Shown(now is not null);

    public static Visibility WhenNone(int count) => Shown(count == 0);

    /// <summary>A mark that fades in and out (the keys' "on" dots): through the element's own opacity transition.</summary>
    public static double Opaque(bool on) => on ? 1 : 0;

    /// <summary>The right-to-left languages turn the whole window around (the timeline and the transport keep their way).</summary>
    public static FlowDirection FlowOf(Strings strings) => strings.Locale.Rtl ? FlowDirection.RightToLeft : FlowDirection.LeftToRight;

    // MARK: Brushes

    private static Brush Resource(string key) => (Brush)Application.Current.Resources[key];

    /// <summary>A queue row's title and number: the state's colour on the entry playing.</summary>
    public static Brush RowTitle(bool current) => Resource(current ? "LiveBrush" : "PorcelainBrush");

    public static Brush RowNumber(bool current) => Resource(current ? "LiveBrush" : "MistDimBrush");

    /// <summary>The title with nothing playing is quiet: mist.</summary>
    public static Brush TitleBrush(NowPlaying? now) => Resource(now is null ? "MistBrush" : "PorcelainBrush");

    /// <summary>A key that is on (shuffle, repeat): the state's colour; off, mist.</summary>
    public static Brush KeyBrush(bool on) => Resource(on ? "LiveBrush" : "MistBrush");

    /// <summary>The output key's dot: brass where the output plays (or can play) bit-perfect, violet where it processes.</summary>
    public static Brush DotBrush(SignalState state) => new SolidColorBrush(Palette.Live(state == SignalState.None ? SignalState.BitPerfect : state));

    // MARK: Glyphs (Segoe Fluent Icons)

    public const string PlayGlyph = "";
    public const string PauseGlyph = "";

    public static string PlayPause(bool playing) => playing ? PauseGlyph : PlayGlyph;

    public static string RepeatGlyph(RepeatMode mode) => mode == RepeatMode.One ? "" : "";

    public static string HeartGlyph(bool on) => on ? "" : "";

    // MARK: Words for the keys

    public static string PlayLabel(Strings s, bool playing) => s.T(playing ? "common.pause" : "common.play");

    public static string RepeatLabel(Strings s, RepeatMode mode) => s.T($"repeat.{mode.Name()}");

    public static string HeartLabel(Strings s, bool on) => s.T(on ? "fav.remove" : "fav.add");

    /// <summary>"Shuffle (S)"-style hints: the key's name and its shortcut.</summary>
    public static string WithKey(string label, string key) => $"{label} ({key})";

    public static string PlayHint(Strings s, bool playing) => WithKey(PlayLabel(s, playing), s.T("keys.space"));

    public static string PrevHint(Strings s) => WithKey(s.T("common.prev"), "Ctrl+←");

    public static string NextHint(Strings s) => WithKey(s.T("common.next"), "Ctrl+→");

    /// <summary>The cover's name for a screen reader: "Cover of Strings in Winter".</summary>
    public static string CoverLabel(Strings s, NowPlaying? now) =>
        now is null ? "" : s.T("common.cover", ("album", now.Album ?? now.Title));

    /// <summary>With nothing playing, what the web UI says under the title: how to start, and the promise.</summary>
    public static string IdleHint(Strings s, NowPlaying? now) => now is null ? s.Sentences(s.T("np.hint"), s.T("np.promise")) : "";

    // MARK: The title bar's panels (placeholders until stage 5)

    /// <summary>"For FiiO Q7": whose processing the Enhancers panel shows.</summary>
    public static string ForDevice(Strings s, string outputName) => s.T("enh.forDevice", ("device", outputName));

    /// <summary>The key's state as a line of its own: "Off", "Upsampling, equalizer".</summary>
    public static string EnhancersLine(Strings s, string summary) =>
        summary.Length == 0 ? "" : char.ToUpper(summary[0], s.Locale.NumberCulture) + summary[1..];

    /// <summary>"Version 0.27.6"</summary>
    public static string VersionLine(Strings s) => s.T("upd.version", ("version", Session.Version));

    // MARK: The output list (read-only until stage 5)

    /// <summary>"FiiO Q7 (system default)", as the output picker names it.</summary>
    public static string DeviceTitle(Device device)
    {
        var s = Session.Current.Store.Strings;
        string name = s.DeviceLabel(device.Name);
        return device.IsDefault ? s.T("dev.default", ("name", name)) : name;
    }

    /// <summary>"up to 768 kHz", "no bit-perfect".</summary>
    public static string DeviceDetail(Device device)
    {
        var s = Session.Current.Store.Strings;
        string? upTo = device.Rates.Count > 0 ? s.T("dev.upTo", ("rate", s.Khz(device.Rates.Max()))) : null;
        return s.List(upTo, device.BitPerfectCapable ? null : s.T("dev.noBitPerfect"));
    }

    public static Visibility IsPicked(Device device) => Shown(device.Uid == Session.Current.Store.Device?.Uid);
}
