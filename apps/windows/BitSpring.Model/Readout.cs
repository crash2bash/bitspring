using System.Globalization;

namespace BitSpring.Model;

/// <summary>What the signal lamp says: the file reaches the DAC untouched, it is processed, it failed, or nothing plays.</summary>
public enum Tone
{
    Off,
    Ok,
    Dsp,
    Alarm,
}

/// <summary>
/// What reaches the DAC, in the two colours that mean it: what the play key, the current queue
/// row, the output key's dot and the window's glow go by.
/// </summary>
public enum SignalState
{
    None,
    BitPerfect,
    Processed,
}

/// <summary>One node of the File → Engine → DAC → Headphones chain: its name and what it does there.</summary>
public sealed record ChainNode(string Name, string Detail);

/// <summary>
/// The signal card in words, worked out from what plays the way Display.svelte does it (and the
/// Apple app's Readout.swift, Android's Readout.kt): the lamp, the output and its mode, the big
/// numbers, the "File: …" line, the chain and the sentence that sums it up. A value: the store
/// makes a new one when anything it is made of changes.
/// </summary>
public sealed record Readout
{
    public Tone Tone { get; private init; }
    /// <summary>"Bit-perfect", "Processing", "No signal", "Ready to resume", ...</summary>
    public string Lamp { get; private init; } = "";
    /// <summary>"FiiO Q7, WASAPI exclusive"; null with nothing playing.</summary>
    public string? Place { get; private init; }
    /// <summary>The big numbers: the rate the DAC runs at ("192") and its bits ("32"). Null: nothing plays ("– –"), or DSD goes out (<see cref="Dsd"/>).</summary>
    public string? Rate { get; private init; }
    public string? Bits { get; private init; }
    /// <summary>"DSD128": what goes out as DoP instead of a rate and bits.</summary>
    public string? Dsd { get; private init; }
    /// <summary>"File: 192 kHz, 24-bit, FLAC"; the title of a track that waits to resume.</summary>
    public string Source { get; private init; } = "";
    /// <summary>File, Engine, the DAC, Headphones, each with what it does; null with nothing playing.</summary>
    public IReadOnlyList<ChainNode>? Chain { get; private init; }
    /// <summary>The three links between the four nodes: a reason when the link alters the signal, else null.</summary>
    public IReadOnlyList<string?> Links { get; private init; } = [null, null, null];
    /// <summary>The sentence under the chain: the promise ("The DAC gets exactly the samples stored in the file.") or what changes it ("Processed: …").</summary>
    public string Verdict { get; private init; } = "";
    /// <summary>"FLAC 192/24 → 192/32": the one-line form; null with nothing playing, and for the channel check.</summary>
    public string? Rates { get; private init; }
    /// <summary>The big numbers are the DAC's own format, so they can be captioned as such: in exclusive mode only (shared, they are the Windows mixer's format), and not over Bluetooth or AirPlay, nor to a virtual or aggregate device.</summary>
    public bool AtDac { get; private init; }

    /// <summary>
    /// The readout for <paramref name="now"/> as <paramref name="status"/> has it, on the output
    /// named <paramref name="deviceName"/>. <paramref name="playerError"/>: the player's own error
    /// (a track that didn't start), shown before the core's. <paramref name="testing"/>: what plays
    /// is the channel check, not a track. <paramref name="restoredTitle"/>: nothing is loaded, and
    /// the queue's track of that title waits to resume.
    /// </summary>
    public static Readout Of(NowPlaying? now, Status status, string deviceName, Strings s, string? playerError = null, bool testing = false, string? restoredTitle = null)
    {
        var signal = status.HasLiveSignal || testing ? now?.Signal : null;
        // (A DTS-CD is what the engine says, not its FLAC or WAV.)
        string? format = now is null ? null : signal?.SourceFormat ?? Format.FormatOf(now.Path);
        string? layout = signal is null || signal.Layout == "Stereo" ? null : s.LayoutName(signal.Layout);

        // The gain the track plays at. The signal path has it as it stood when the track started;
        // a track nobody measured before is measured as it loads, so the status says where it
        // stands now (once it speaks of this track).
        Level? trackLevel = null;
        if (now is not null && signal is not null)
        {
            if (status.Active && now.Rev == status.NowRev && status.Level is { } level)
            {
                trackLevel = level;
            }
            else if (signal.LevelBasis is { } basis && signal.LevelDb is double db)
            {
                trackLevel = new Level { Db = db, Basis = basis, Limited = signal.LevelLimited };
            }
        }

        var processing = new List<string>();
        if (signal is not null)
        {
            if (signal.DsdRate is int dsdRate && !signal.Dop)
            {
                processing.Add(s.T("step.dsdToPcm", ("dsd", Format.DsdName(dsdRate)), ("rate", s.Khz(signal.SourceRate))));
            }
            if (signal.Downmix is { } downmix)
            {
                processing.Add(s.T("step.downmix", ("from", s.LayoutName(signal.Layout)), ("to", s.LayoutName(downmix.To)), ("db", s.Num(downmix.GainDb))));
            }
            if (signal.Resampled)
            {
                (string, string?) rateIn = ("from", s.Khz(signal.SourceRate));
                (string, string?) rateOut = ("to", s.Khz(signal.DeviceRate));
                // A long filter is named, with its length where it has a choice of one.
                processing.Add(signal.UpsampleFilter switch
                {
                    UpsampleFilter.Apodizing => s.T("step.resampleApodizing", rateIn, rateOut),
                    null => s.T("step.resample", rateIn, rateOut),
                    var filter => s.T(
                        filter == UpsampleFilter.Linear ? "step.resampleLinear" : "step.resampleMinimum",
                        rateIn, rateOut, ("length", s.T($"enh.len.{signal.UpsampleTaps}"))),
                });
            }
            if (signal.Eq is { } eq)
            {
                processing.Add(s.T(signal.EqLinear ? "step.eqLinear" : "step.eq", ("name", eq)));
            }
            if (signal.Convolution is { } ir)
            {
                processing.Add(s.T("step.convolution", ("name", ir)));
            }
            if (signal.Crossfeed is { } crossfeed)
            {
                processing.Add(s.T($"step.crossfeed.{crossfeed.Name()}"));
            }
            if (signal.HeadroomDb is double headroom)
            {
                processing.Add(s.T(signal.HeadroomMeasured ? "step.headroom" : "step.headroomPending", ("db", s.Num(headroom))));
            }
            if (signal.RestoreFromHz is double hz)
            {
                processing.Add(s.T("step.restore", ("rate", s.Khz(hz))));
            }
            if (trackLevel is not null)
            {
                // A gain shows its sign: +2.1 dB lifts a quiet track, −6.3 dB tames a loud one.
                string db = (trackLevel.Db > 0.05 ? "+" : "") + s.Num(trackLevel.Db);
                string basis = trackLevel.Basis.Name();
                string limited = trackLevel.Limited && trackLevel.Basis != LevelBasis.Peak ? "Limited" : "";
                processing.Add(s.T($"step.level.{basis}{(trackLevel.Basis == LevelBasis.Unknown ? "" : limited)}", ("db", db)));
            }
            // The last thing done: everything above works on PCM, which is then encoded to DSD.
            if (signal.DsdOut is int dsdOut)
            {
                processing.Add(s.T(signal.DsdOutOrder == 5 ? "step.pcmToDsd5" : "step.pcmToDsd7", ("dsd", $"DSD{dsdOut}"), ("rate", s.Khz(signal.DeviceRate))));
            }
            // The player's own volume, for a DAC with none: the last thing done to the samples.
            if (status.VolumeDb is double volume)
            {
                processing.Add(s.T("step.volume", ("db", volume <= -120 ? "−∞" : s.Num(volume))));
            }
        }

        // The DAC gets the file's own samples: the path is bit-perfect and no software volume scales them.
        var held = now is null ? (SignalNow?)null : Signals.Now(now, status);
        bool exact = held?.BitPerfect == true && status.VolumeDb is null;
        string? decode = held?.SourceTruncated == true ? Truncation(s, signal) : null;
        string? toDac = null;
        if (signal is not null)
        {
            string all = s.List([.. processing, signal.Exclusive ? null : s.OsMixer()]);
            toDac = all.Length == 0 ? null : all;
        }
        string? output = signal?.Transport switch
        {
            "Bluetooth" => s.T("step.bluetooth"),
            "AirPlay" => s.T("step.airplay"),
            _ => null,
        };
        bool clipping = (status.PeakDb ?? -200) > -0.1;
        // What reaches the DAC as DSD in DoP: a DSD file as it is, or PCM encoded to DSD.
        string? dsdShown = signal switch
        {
            { Dop: true, DsdRate: int rate } => Format.DsdName(rate),
            { DsdOut: int encoded } => $"DSD{encoded}",
            _ => null,
        };
        string? error = playerError ?? (status.Error is { } e ? s.ErrorText(e) : null);

        (Tone tone, string lamp) =
            error is not null ? (Tone.Alarm, s.T("lamp.error"))
            : restoredTitle is not null ? (Tone.Off, s.T("signal.resumeReady"))
            : signal is null ? (Tone.Off, s.T("lamp.noSignal"))
            : testing ? (Tone.Ok, s.T("test.title"))
            : clipping ? (Tone.Alarm, s.T("lamp.clipping"))
            // For the seconds two tracks overlap, nothing is bit-perfect: the lamp says so.
            : status.Crossfading ? (Tone.Dsp, s.T("lamp.crossfade"))
            : exact ? (Tone.Ok, s.T("signal.bitPerfect"))
            : processing.Count > 0 ? (Tone.Dsp, s.T("signal.processing"))
            : signal.SourceLossy && signal.Exclusive ? (Tone.Ok, s.T("lamp.unchanged"))
            : (Tone.Dsp, s.T("lamp.altered"));

        // What the path does to the signal outside a crossfade.
        string Steady(Signal signal)
        {
            // Only a DSD file can go bit-perfect as DoP; PCM encoded to DSD is processing.
            if (exact && signal.Dop)
            {
                return s.T("verdict.dop");
            }
            // DSD output was chosen and PCM plays: said after whatever else is said.
            string? noDsdOut = signal.DsdOutNote is { } note ? s.T("verdict.noDsdOut", ("reason", s.DsdOutNoteText(note))) : null;
            if (exact)
            {
                return s.Sentences(s.T(signal.Transport == "Network" ? "verdict.network" : "verdict.bitPerfect"), noDsdOut);
            }
            string reasons = s.List(decode, toDac, output);
            if (reasons.Length == 0 && signal.SourceLossy)
            {
                return s.Sentences(s.T("verdict.lossy"), noDsdOut);
            }
            return s.Sentences(
                s.T(processing.Count > 0 ? "verdict.processed" : "verdict.changed", ("reasons", reasons)),
                clipping ? s.T("verdict.clip") : null,
                signal.DsdNote is { } dsdNote ? s.T("verdict.noDop", ("reason", s.DsdNoteText(dsdNote))) : null,
                noDsdOut);
        }

        string verdict =
            error is not null ? error
            : restoredTitle is not null ? s.T("signal.resumeHint")
            : signal is null ? s.T("verdict.empty")
            : testing ? s.T("verdict.test")
            : status.Crossfading ? s.Sentences(s.T("verdict.crossfade"), exact ? s.T("verdict.crossfadeAfter") : Steady(signal))
            : Steady(signal);

        var readout = new Readout
        {
            Tone = tone,
            Lamp = lamp,
            Verdict = verdict,
            Dsd = dsdShown,
            Links = [decode, toDac, output],
            Source = restoredTitle ?? s.T("source.waiting"),
        };
        if (signal is null)
        {
            return readout;
        }

        string source;
        if (testing)
        {
            source = s.T("source.test");
        }
        else if (signal.DsdRate is int fileDsd)
        {
            string mhz = $"{s.Num(fileDsd / 1e6, maxFraction: 2)} {s.T("unit.mhz")}";
            source = s.T("source.file", ("details", s.List(Format.DsdName(fileDsd), mhz, format, layout)));
        }
        else
        {
            string? bits = signal.SourceBits is int sb ? s.T("source.bits", ("bits", BitsOf(sb))) : null;
            source = s.T("source.file", ("details", s.List($"{s.Khz(signal.SourceRate)} {s.T("unit.khz")}", bits, format, layout)));
        }
        string from = signal.DsdRate is int d ? Format.DsdName(d) : signal.SourceBits is null ? s.Khz(signal.SourceRate) : $"{s.Khz(signal.SourceRate)}/{BitsOf(signal.SourceBits)}";
        string to = dsdShown is not null ? $"{dsdShown} DoP" : $"{s.Khz(signal.DeviceRate)}/{BitsOf(signal.DacBits)}";
        // (A DSD file as DoP: "DSF DSD64 DoP", not "DSD64 → DSD64 DoP".)
        bool same = to == from || to == $"{from} DoP";
        return readout with
        {
            Source = source,
            Chain =
            [
                new ChainNode(s.T("chain.file"), format ?? s.T("chain.test")),
                new ChainNode(s.T("chain.engine"), s.T(processing.Count > 0 ? "chain.processing" : "chain.unchanged")),
                new ChainNode(s.DeviceLabel(deviceName), s.T(signal.IntegerMode ? "chain.integer" : signal.DacFloat ? "chain.float" : "chain.hal")),
                new ChainNode(s.T("chain.headphones"), s.T(output is not null ? "chain.lossy" : "chain.lossless")),
            ],
            Place = s.List(s.DeviceLabel(deviceName), signal.Transport == "Network" ? s.TransportLabel(signal.Transport) : s.WasapiMode(signal.Exclusive)),
            Rate = dsdShown is null ? s.Khz(signal.DeviceRate) : null,
            Bits = dsdShown is null ? signal.DacBits?.ToString(CultureInfo.InvariantCulture) : null,
            Rates = testing ? null : string.Join(" ", new[] { format, same ? to : $"{from} → {to}" }.Where(p => p is not null)),
            // Only in exclusive mode: shared, the format is the Windows mixer's (32-bit float),
            // not what the DAC runs at.
            AtDac = signal.Exclusive && signal.Transport is not ("Bluetooth" or "AirPlay" or "Virtual" or "Aggregate"),
        };

        static string BitsOf(int? bits) => bits?.ToString(CultureInfo.InvariantCulture) ?? "?";
    }

    public bool Equals(Readout? other) =>
        other is not null && Tone == other.Tone && Lamp == other.Lamp && Place == other.Place && Rate == other.Rate
        && Bits == other.Bits && Dsd == other.Dsd && Source == other.Source && Verdict == other.Verdict && Rates == other.Rates
        && Links.SequenceEqual(other.Links)
        && (Chain is null ? other.Chain is null : other.Chain is not null && Chain.SequenceEqual(other.Chain));

    public override int GetHashCode() => HashCode.Combine(Tone, Lamp, Place, Rate, Bits, Source, Verdict);

    /// <summary>
    /// What a cut source loses: a float one is rounded to <see cref="Signal.SourceKeptBits"/> bits
    /// (with how far below full scale the difference lies, ~6 dB a bit), an integer one shorn down to them.
    /// </summary>
    internal static string Truncation(Strings s, Signal? signal)
    {
        string bits = (signal?.SourceBits ?? 32).ToString(CultureInfo.InvariantCulture);
        int to = signal?.SourceKeptBits ?? 24;
        string toText = to.ToString(CultureInfo.InvariantCulture);
        return signal?.SourceFloat == true
            ? s.T("step.roundFloat", ("bits", bits), ("to", toText), ("db", RoundingFloorDb(signal.SourceBits, to).ToString(CultureInfo.InvariantCulture)))
            : s.T("step.truncate", ("bits", bits), ("to", toText));
    }

    /// <summary>
    /// How far below full scale a float source's rounding to <paramref name="to"/> bits lies, floored
    /// so the claim holds: at most half the last bit, 2^-to (−6.02 dB a bit; 32 bits: −192.66 dB).
    /// A 64-bit float is rounded twice, to the engine's f32 samples (2^-25 at most below 1) and then
    /// to <paramref name="to"/> bits: 24 bits are then −140.97 dB, not −144.49.
    /// </summary>
    internal static int RoundingFloorDb(int? sourceBits, int to)
    {
        double error = Math.Pow(2, -to) + ((sourceBits ?? 32) > 32 ? Math.Pow(2, -25) : 0);
        return (int)Math.Floor(-20 * Math.Log10(error));
    }
}

/// <summary>The signal state of what plays, as the web page's <c>signalState</c> has it.</summary>
public static class Signals
{
    /// <summary>
    /// Bit-perfect when the DAC gets the file's own samples (no software volume, no crossfade
    /// under way); none when nothing plays.
    /// </summary>
    public static SignalState StateOf(NowPlaying? now, Status status)
    {
        if (!status.HasLiveSignal || now is null)
        {
            return SignalState.None;
        }
        return Now(now, status).BitPerfect && status.VolumeDb is null && !status.Crossfading ? SignalState.BitPerfect : SignalState.Processed;
    }

    /// <summary>
    /// As api.ts <c>signalNow</c>: a 32-bit file's significant bits are known only once some of
    /// it is decoded, which can be a moment after the start, so the status says where it stands
    /// (once it speaks of this track); else the signal's own count.
    /// </summary>
    public static SignalNow Now(NowPlaying now, Status status)
    {
        bool live = status.Active && status.NowRev == now.Rev;
        return new SignalNow(
            (live ? status.BitPerfect : null) ?? now.Signal.BitPerfect,
            (live ? status.SourceTruncated : null) ?? now.Signal.SourceTruncated);
    }
}

/// <summary>Whether the path is bit-perfect and the source loses bits on the way in, as it stands now.</summary>
public readonly record struct SignalNow(bool BitPerfect, bool SourceTruncated);
