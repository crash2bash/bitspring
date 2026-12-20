using System.Globalization;
using System.Text.RegularExpressions;

namespace BitSpring.Model;

/// <summary>Wording helpers that need no language: api.ts's clock(), filePath(), dsdName()... (the Apple app's Format.swift).</summary>
public static partial class Format
{
    /// <summary>The audio files the player opens, by extension (api.ts's AUDIO_EXTENSIONS, the core's own list): what the file picker offers.</summary>
    public static readonly IReadOnlyList<string> AudioExtensions =
        ["flac", "wav", "aif", "aiff", "m4a", "alac", "mp3", "ogg", "opus", "caf", "mka", "dsf", "dff", "ape", "wv", "tta", "iso", "dts"];

    /// <summary>The archives whose music the core lists and plays as a folder's, without unpacking them: offered where files are added to the queue, not where one track is picked.</summary>
    public static readonly IReadOnlyList<string> ArchiveExtensions = ["zip", "rar"];

    /// <summary>The path names an audio file, by its extension (api.ts's isAudioPath).</summary>
    public static bool IsAudioPath(string path)
    {
        int dot = path.LastIndexOf('.');
        return dot >= 0 && AudioExtensions.Contains(path[(dot + 1)..].ToLowerInvariant());
    }

    /// <summary>"4:11"</summary>
    public static string Clock(double secs)
    {
        long s = Math.Max(0, (long)Math.Floor(secs));
        return $"{s / 60}:{(s % 60).ToString("00", CultureInfo.InvariantCulture)}";
    }

    /// <summary>The file a path reads: a CUE track's path names its album's image file and its part of it.</summary>
    public static string FilePath(string path) => SacdPart().Replace(CuePart().Replace(path, ""), "");

    /// <summary>
    /// The archives <paramref name="path"/> may be a track of, outermost first: a track inside a zip
    /// or rar is listed as a file in a folder of the archive's name
    /// (<c>C:\Music\Album.zip\CD 1\01.flac</c>), which a folder with such a name looks like too.
    /// Whether one is there, as a file, says which it is.
    /// </summary>
    public static IReadOnlyList<string> ArchivesOf(string path)
    {
        string file = FilePath(path);
        return [.. ArchiveStep().Matches(file).Select(m => file[..(m.Index + m.Length - 1)])];
    }

    /// <summary>"FLAC" from a path; null without an extension.</summary>
    public static string? FormatOf(string path)
    {
        string file = FilePath(path);
        int dot = file.LastIndexOf('.');
        if (dot < 0 || file.AsSpan(dot).ContainsAny('/', '\\'))
        {
            return null;
        }
        string ext = file[(dot + 1)..].ToUpperInvariant();
        return ext.Length == 0 ? null : ext;
    }

    /// <summary>"DSD64", "DSD256" from a 1-bit rate (Hz).</summary>
    public static string DsdName(int rate)
    {
        double family = rate % 44100 == 0 ? 44100 : 48000;
        return "DSD" + Math.Round(rate / family, MidpointRounding.AwayFromZero).ToString(CultureInfo.InvariantCulture);
    }

    /// <summary>A file's name without its folder and extension.</summary>
    public static string FileName(string path)
    {
        string file = FilePath(path);
        string name = file[(file.LastIndexOfAny(['/', '\\']) + 1)..];
        int dot = name.LastIndexOf('.');
        return dot > 0 ? name[..dot] : name;
    }

    /// <summary>The file name without a leading track number ("01 So What" → "So What").</summary>
    public static string TrackName(string path)
    {
        string name = FileName(path);
        string trimmed = LeadingNumber().Replace(name, "");
        return trimmed.Length == 0 ? name : trimmed;
    }

    [GeneratedRegex(@"#cue:\d+-\d*$")]
    private static partial Regex CuePart();

    [GeneratedRegex(@"#sacd:\d+$")]
    private static partial Regex SacdPart();

    [GeneratedRegex(@"\.(?:zip|rar)[/\\]", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant)]
    private static partial Regex ArchiveStep();

    [GeneratedRegex(@"^\d{1,3}(?:[\s._-]+|$)")]
    private static partial Regex LeadingNumber();
}

/// <summary>Wording helpers in the UI language: api.ts's khz(), deviceLabel(), errorText()... (the Apple app's Strings extension in Format.swift).</summary>
public static class Words
{
    private static readonly Dictionary<string, string> DeviceKeys = new()
    {
        ["Speaker"] = "dev.speaker",
        ["Headphones"] = "dev.headphones",
        ["Dock"] = "dev.dock",
        ["Audio output"] = "dev.output",
    };

    /// <summary>Transports whose names are the same in every language; the others are translated.</summary>
    private static readonly Dictionary<string, string> TransportNames = new()
    {
        ["Usb"] = "USB",
        ["Bluetooth"] = "Bluetooth",
        ["Hdmi"] = "HDMI",
        ["DisplayPort"] = "DisplayPort",
        ["Thunderbolt"] = "Thunderbolt",
        ["AirPlay"] = "AirPlay",
    };

    private static readonly HashSet<string> TranslatedTransports = ["BuiltIn", "Aggregate", "Virtual", "Network"];

    extension(Strings s)
    {
        /// <summary>"44.1", "192" from Hz.</summary>
        public string Khz(double hz) => s.Num(hz / 1000);

        /// <summary>
        /// What the output runs at for the loaded track, as the output's key shows it
        /// (+page.svelte's <c>liveRate</c>: the device list's own rate is as old as the list):
        /// "96 kHz", "DSD256". Null with nothing loaded.
        /// </summary>
        public string? LiveRate(NowPlaying? now)
        {
            if (now?.Signal is not { } signal)
            {
                return null;
            }
            if (signal.Dop && signal.DsdRate is int dsd)
            {
                return Format.DsdName(dsd);
            }
            if (signal.DsdOut is int dsdOut)
            {
                return $"DSD{dsdOut}";
            }
            return signal.DeviceRate > 0 ? $"{s.Khz(signal.DeviceRate)} {s.T("unit.khz")}" : null;
        }

        /// <summary>A device name as shown: the built-in outputs the phone cores name themselves are translated.</summary>
        public string DeviceLabel(string name) =>
            DeviceKeys.TryGetValue(name.Trim(), out string? key) ? s.T(key) : name;

        public string TransportLabel(string transport) =>
            TransportNames.TryGetValue(transport, out string? name) ? name
            : TranslatedTransports.Contains(transport) ? s.T($"transport.{transport}")
            : transport;

        /// <summary>How Windows takes the samples: "WASAPI exclusive" (straight to the DAC) or "WASAPI shared" (through the Windows mixer).</summary>
        public string WasapiMode(bool exclusive) => s.T(exclusive ? "native.wasapiExclusive" : "native.wasapiShared");

        /// <summary>The system mixer that shared mode goes through.</summary>
        public string OsMixer() => s.T("mixer.windows");

        public string LayoutName(string layout)
        {
            if (layout == "Stereo")
            {
                return s.T("layout.stereo");
            }
            if (layout == "Mono")
            {
                return s.T("layout.mono");
            }
            if (layout.EndsWith(" ch", StringComparison.Ordinal) && int.TryParse(layout[..^3], NumberStyles.None, CultureInfo.InvariantCulture, out int n))
            {
                return s.Tn("layout.channels", n);
            }
            return layout;
        }

        /// <summary>Why DoP isn't used, in the UI language.</summary>
        public string DsdNoteText(DsdNote note) => note.Kind switch
        {
            "rate" => s.T("dsd.rate", ("device", s.DeviceLabel(note.Device ?? "")), ("rate", s.Num(note.Khz ?? 0)), ("dsd", note.Dsd)),
            "channels" => s.T("dsd.channels", ("n", s.Num(note.Channels ?? 0))),
            _ => s.T($"dsd.{note.Kind}"),
        };

        /// <summary>Why DSD output doesn't run, in the UI language.</summary>
        public string DsdOutNoteText(DsdOutNote note) => note.Kind switch
        {
            "rate" or "refused" => s.T($"dsdOutNote.{note.Kind}", ("device", s.DeviceLabel(note.Device ?? "")), ("rate", s.Num(note.Khz ?? 0)), ("dsd", note.Dsd)),
            _ => s.T($"dsdOutNote.{note.Kind}"),
        };

        /// <summary>An engine error in the UI language (api.ts's errorText).</summary>
        public string ErrorText(EngineError e)
        {
            string device = s.DeviceLabel(e.Device ?? "");
            static string? Whole(double? hz) => hz is double v ? ((long)v).ToString(CultureInfo.InvariantCulture) : null;
            return e.Code switch
            {
                "other" => e.Message ?? "",
                "rateRefused" => s.T("error.rateRefused", ("rate", s.Num(e.Khz ?? 0))),
                "rateStuck" => s.T("error.rateStuck", ("rate", s.Num(e.Khz ?? 0)), ("current", s.Num(e.Current ?? 0))),
                "resample" or "abxFilterRate" => s.T($"error.{e.Code}", ("from", Whole(e.From)), ("to", Whole(e.To))),
                "dopRefused" => s.T("error.dopRefused", ("device", device), ("dsd", e.Dsd), ("rate", s.Num(e.Khz ?? 0))),
                "otherFormat" => s.T("error.otherFormat", ("device", device), ("rate", s.Num(e.Khz ?? 0))),
                "noRates" => s.T("error.noRates", ("device", device)),
                "openFailed" => s.T("error.openFailed", ("device", device), ("detail", e.Detail)),
                "copyFailed" => s.T("error.copyFailed", ("name", e.Name), ("detail", e.Detail)),
                "rendererUnreachable" or "rendererSilent" => s.T($"error.{e.Code}", ("device", e.Device)),
                "rendererRefused" => s.T("error.rendererRefused", ("device", e.Device), ("detail", e.Detail)),
                "irChannels" => s.T("error.irChannels", ("channels", s.Num(e.Channels ?? 0))),
                "irTooLong" => s.T("error.irTooLong", ("seconds", s.Num(e.Seconds ?? 0))),
                "serviceUnreachable" => s.T("error.serviceUnreachable", ("service", e.Service), ("detail", e.Detail)),
                "networkLogin" => s.T("error.networkLogin", ("server", e.Server)),
                "networkUnreachable" => s.T("error.networkUnreachable", ("server", e.Server), ("detail", e.Detail)),
                _ => s.T($"error.{e.Code}", ("detail", e.Detail), ("service", e.Service)),
            };
        }

        /// <summary>A player error in the UI language: "Couldn't play “Hurt”: …" (err.play, err.devices).</summary>
        public string ErrorLine(UiError error) =>
            s.T(error.Key, ("name", error.Name), ("error", error.Cause is { } cause ? s.ErrorText(cause) : null));

        /// <summary>A long stretch of music, in whole minutes: "24 min", "1 h 12 min" (api.ts's longDuration).</summary>
        public string LongDuration(double secs)
        {
            int m = (int)Math.Round(secs / 60, MidpointRounding.AwayFromZero);
            return m >= 60 ? s.T("dur.hm", ("h", s.Num(m / 60)), ("m", s.Num(m % 60))) : s.T("dur.m", ("m", s.Num(m)));
        }
    }
}
