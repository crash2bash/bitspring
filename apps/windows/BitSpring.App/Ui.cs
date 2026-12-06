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

    /// <summary>A track is on show (loaded: playing, paused, or finished and kept; or waiting to resume).</summary>
    public static bool IsSet(NowPlaying? shown) => shown is not null;

    /// <summary>The seek bar moves a track with a length (waiting to resume, the place).</summary>
    public static bool CanSeek(NowPlaying? shown, double duration) => shown is not null && duration > 0;

    /// <summary>The previous key: a track on show, and not while the output's left/right check plays.</summary>
    public static bool CanPrev(NowPlaying? shown, bool testing) => shown is not null && !testing;

    /// <summary>The next key: something after, and not while the left/right check plays.</summary>
    public static bool CanNextKey(bool canNext, bool testing) => canNext && !testing;

    /// <summary>The seek bar, kept still while the left/right check plays.</summary>
    public static bool CanSeekNow(NowPlaying? shown, double duration, bool testing) => CanSeek(shown, duration) && !testing;

    /// <summary>Shuffle and repeat wait while the left/right check plays.</summary>
    public static bool NotTesting(bool testing) => !testing;

    /// <summary>The play key: not while a track is being started, and only with something to play.</summary>
    public static bool CanPlay(bool loading, NowPlaying? shown, int queued) => !loading && (shown is not null || queued > 0);

    public static bool IsRepeating(RepeatMode mode) => mode != RepeatMode.Off;

    // (x:Bind can't nest one function in another's arguments: these are the pairs it needs.)

    public static Brush RepeatBrush(RepeatMode mode) => KeyBrush(IsRepeating(mode));

    public static double RepeatDot(RepeatMode mode) => Opaque(IsRepeating(mode));

    /// <summary>Nothing on show: the way in (the hint, the keys that add music).</summary>
    public static Visibility WhenIdle(NowPlaying? shown) => Shown(shown is null);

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
    public static Brush TitleBrush(NowPlaying? shown) => Resource(shown is null ? "MistBrush" : "PorcelainBrush");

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

    /// <summary>The headphone hint's words: "There are ready-made correction profiles for WH-1000XM5."</summary>
    public static string EqHintText(Strings s, string? model) => model is null ? "" : s.T("eqHint.text", ("model", model));

    /// <summary>A key's name with its shortcut: "Undo (Ctrl+Z)".</summary>
    public static string KeyHint(Strings s, string key, string keys) => WithKey(s.T(key), keys);

    public static string PlayHint(Strings s, bool playing) => WithKey(PlayLabel(s, playing), s.T("keys.space"));

    public static string PrevHint(Strings s) => WithKey(s.T("common.prev"), "Ctrl+←");

    public static string NextHint(Strings s) => WithKey(s.T("common.next"), "Ctrl+→");

    /// <summary>The cover's name for a screen reader: "Cover of Strings in Winter".</summary>
    public static string CoverLabel(Strings s, NowPlaying? shown) =>
        shown is null ? "" : s.T("common.cover", ("album", shown.Album ?? shown.Title));

    /// <summary>With nothing playing, what the web UI says under the title: how to start, and the promise.</summary>
    public static string IdleHint(Strings s, NowPlaying? shown) => shown is null ? s.Sentences(s.T("np.hint"), s.T("np.promise")) : "";

    // MARK: The panels and the settings

    /// <summary><paramref name="text"/>, or the words of <paramref name="key"/> when there is none.</summary>
    public static string OrText(string? text, Strings s, string key) => string.IsNullOrEmpty(text) ? s.T(key) : text;

    /// <summary>The equalizer row's name for a screen reader: "Equalizer, off".</summary>
    public static string EqRowName(Strings s, string state) => s.List(s.T("enh.eq"), state);

    /// <summary>A key's words, then a sentence that may be there (a failure's).</summary>
    public static string Sentences(Strings s, string key, string? more) => s.Sentences(s.T(key), more);

    /// <summary>A whole number as the language writes it.</summary>
    public static string Number(Strings s, int n) => s.Num(n);

    public static double Fraction(double? value) => value ?? 0;

    public static Visibility ShownIfValue(double? value) => Shown(value is not null);

    /// <summary>Violet while something processes the signal, brass while it goes untouched: those two only say that.</summary>
    public static Brush SignalBrush(bool processing) => Resource(processing ? "VioletBrush" : "BrassBrush");

    // MARK: The output panel

    /// <summary>The outputs of this computer, as the panel lists them (the one played on ticked).</summary>
    public static IReadOnlyList<OutputRow> LocalOutputs(IReadOnlyList<Device> devices, Device? picked, Strings s) =>
        [.. devices.Where(d => !d.Network).Select(d => OutputRow.Of(d, picked, s))];

    /// <summary>The network players found (UPnP/DLNA, Chromecast), in a group of their own.</summary>
    public static IReadOnlyList<OutputRow> NetworkOutputs(IReadOnlyList<Device> devices, Device? picked, Strings s) =>
        [.. devices.Where(d => d.Network).Select(d => OutputRow.Of(d, picked, s))];

    /// <summary>"Looking for Sonos, WiiM, …": while no network player has answered.</summary>
    public static Visibility WhenNoNetworkPlayer(IReadOnlyList<Device> devices) => Shown(!devices.Any(d => d.Network));

    /// <summary>Exclusive access is a choice for this computer's outputs; a network player gets the file's samples over the network.</summary>
    public static Visibility WhenLocalOutput(Device? picked) => Shown(picked?.Network != true);

    public static Visibility WhenNetworkOutput(Device? picked) => Shown(picked?.Network == true);

    // MARK: Opening music

    /// <summary>The track's own keys (lyrics, the heart, its place in the library): with a track on show.</summary>
    public static Visibility WhenShown(NowPlaying? shown) => Shown(shown is not null);

    /// <summary>The lyrics key, only where the track has lyrics (their view comes with stage 7).</summary>
    public static Visibility WhenLyrics(NowPlaying? shown, bool hasLyrics) => Shown(shown is not null && hasLyrics);
}

/// <summary>
/// An output as the panel lists it (DevicePicker.svelte, the Mac's output popover): its name
/// ("FiiO Q7 (system default)"), what it is ("USB, up to 768 kHz, DSD256"; a network player's
/// model and protocol), the dot (brass where it can play bit-perfect, violet where it can't, mist
/// for a network player) and the tick on the one played on.
/// </summary>
public sealed record OutputRow(string Uid, string Title, string Detail, Brush Dot, bool Picked)
{
    public static OutputRow Of(Device d, Device? picked, Strings s)
    {
        string name = s.DeviceLabel(d.Name);
        string? upTo = d.Rates.Count > 0 ? s.T("dev.upTo", ("rate", s.Khz(d.Rates.Max()))) : null;
        IEnumerable<string?> kind = d.Network
            ? [d.Model, d.Protocol, upTo]
            : [s.TransportLabel(d.Transport), upTo, d.MaxDop is int dop ? $"DSD{dop}" : null];
        var dot = d.Network ? Palette.MistDim : Palette.Live(d.BitPerfectCapable ? SignalState.BitPerfect : SignalState.Processed);
        return new OutputRow(
            d.Uid,
            d.IsDefault ? s.T("dev.default", ("name", name)) : name,
            s.List([.. kind, d.BitPerfectCapable ? null : s.T("dev.noBitPerfect")]),
            new SolidColorBrush(dot),
            d.Uid == picked?.Uid);
    }

    public Visibility Tick => Ui.Shown(Picked);
}
