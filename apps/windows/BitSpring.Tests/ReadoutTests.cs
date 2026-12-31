using BitSpring.Model;

namespace BitSpring.Tests;

// The signal readout in words for each stand-in scene, as the Apple app's ReadoutTests check it
// (and the web UI's Display.svelte says it), with Windows' own words for the output's mode.

public sealed class ReadoutTests
{
    private static readonly Strings En = Texts.English;

    [Fact]
    public async Task BitPerfectFlacToAUsbDac()
    {
        var (now, status) = await Scenes.StateOf(FakeScene.BitPerfect);
        var r = Readout.Of(now, status, "FiiO Q7", En);
        Assert.Equal(Tone.Ok, r.Tone);
        Assert.Equal("Bit-perfect", r.Lamp);
        Assert.Equal("FiiO Q7, WASAPI exclusive", r.Place);
        Assert.Equal("192", r.Rate);
        Assert.Equal("32", r.Bits);
        Assert.Null(r.Dsd);
        Assert.Equal("File: 192 kHz, 24-bit, FLAC", r.Source);
        Assert.Equal(
            [
                new ChainNode("File", "FLAC"),
                new ChainNode("Engine", "unchanged"),
                new ChainNode("FiiO Q7", "integer, direct"),
                new ChainNode("Headphones", "lossless"),
            ],
            r.Chain);
        Assert.Equal([null, null, null], r.Links);
        Assert.Equal("The DAC gets exactly the samples stored in the file.", r.Verdict);
        Assert.Equal("FLAC 192/24 → 192/32", r.Rates);
        Assert.Equal(SignalState.BitPerfect, Signals.StateOf(now, status));
    }

    [Fact]
    public async Task ARetainedTrackHasNoLiveSignalAfterFinishing()
    {
        var (now, loaded) = await Scenes.StateOf(FakeScene.BitPerfect);
        Assert.Equal(SignalState.BitPerfect, Signals.StateOf(now, loaded with { Paused = true }));
        // Finished and kept, and the idle status the core answers once it lets the DAC go.
        foreach (var ended in new[] { loaded with { Paused = true, Finished = true }, new Status() })
        {
            var r = Readout.Of(now, ended, "FiiO Q7", En);
            Assert.Equal(Tone.Off, r.Tone);
            Assert.Null(r.Rate);
            Assert.Null(r.Chain);
            Assert.Equal(SignalState.None, Signals.StateOf(now, ended));
        }
    }

    [Fact]
    public async Task ProcessedUpsampledWithTheLongFilter()
    {
        var (now, status) = await Scenes.StateOf(FakeScene.Processing);
        var r = Readout.Of(now, status, "FiiO Q7", En);
        Assert.Equal(Tone.Dsp, r.Tone);
        Assert.Equal("Processing", r.Lamp);
        Assert.Equal("176.4", r.Rate);
        Assert.Equal("File: 44.1 kHz, 16-bit, FLAC", r.Source);
        Assert.Equal(new ChainNode("Engine", "processing"), r.Chain?[1]);
        Assert.NotNull(r.Links[1]);
        Assert.Equal("Processed: 44.1 → 176.4 kHz, linear phase, 64k.", r.Verdict);
        Assert.Equal("FLAC 44.1/16 → 176.4/32", r.Rates);
        Assert.Equal(SignalState.Processed, Signals.StateOf(now, status));
    }

    [Fact]
    public async Task DsdAsDoP()
    {
        var (bp, status) = await Scenes.StateOf(FakeScene.BitPerfect);
        var now = bp! with
        {
            Path = @"D:\Music\a.dsf",
            Signal = bp.Signal with { DsdRate = 5_644_800, Dop = true, SourceBits = 1, DeviceRate = 176_400 },
        };
        var r = Readout.Of(now, status, "FiiO Q7", En);
        Assert.Equal(Tone.Ok, r.Tone);
        Assert.Null(r.Rate);
        Assert.Null(r.Bits);
        Assert.Equal("DSD128", r.Dsd);
        Assert.Equal("File: DSD128, 5.64 MHz, DSF", r.Source);
        Assert.Equal("The DAC gets the file's DSD stream bit for bit, packed as DoP.", r.Verdict);
        Assert.Equal("DSF DSD128 DoP", r.Rates);
        Assert.Equal("DSD128", En.LiveRate(now));
    }

    // A track of a DSD image with a CUE sheet reads as its image file.
    [Fact]
    public async Task DsdImageTrackAsDoP()
    {
        var (bp, status) = await Scenes.StateOf(FakeScene.BitPerfect);
        var now = bp! with
        {
            Path = @"D:\Music\Image.dff#cue:4537-9801",
            Signal = bp.Signal with { DsdRate = 5_644_800, Dop = true, SourceBits = 1, DeviceRate = 176_400 },
        };
        var r = Readout.Of(now, status, "FiiO Q7", En);
        Assert.Equal("DSD128", r.Dsd);
        Assert.Equal("File: DSD128, 5.64 MHz, DFF", r.Source);
        Assert.Equal("DFF DSD128 DoP", r.Rates);
    }

    [Fact]
    public async Task ALossyFileDecodedUnchanged()
    {
        var (bp, status) = await Scenes.StateOf(FakeScene.BitPerfect);
        var now = bp! with
        {
            Path = @"D:\Music\a.mp3",
            Signal = bp.Signal with { SourceRate = 44100, SourceBits = null, DeviceRate = 44100, SourceLossy = true, BitPerfect = false },
        };
        var r = Readout.Of(now, status, "FiiO Q7", En);
        Assert.Equal(Tone.Ok, r.Tone);
        Assert.Equal("Unchanged", r.Lamp);
        Assert.Equal("File: 44.1 kHz, MP3", r.Source);
        Assert.Equal("The file is lossy-compressed. The DAC gets the decoded signal unchanged.", r.Verdict);
    }

    [Fact]
    public void NothingPlaying()
    {
        var r = Readout.Of(null, new Status(), "FiiO Q7", En);
        Assert.Equal(Tone.Off, r.Tone);
        Assert.Equal("No signal", r.Lamp);
        Assert.Null(r.Rate);
        Assert.Null(r.Bits);
        Assert.Null(r.Chain);
        Assert.Null(r.Rates);
        Assert.Null(r.Place);
        Assert.Equal("Waiting for a track", r.Source);
        Assert.Equal("Add music to the queue and the signal path to your headphones will appear here.", r.Verdict);
    }

    [Fact]
    public async Task AnOutputErrorAndAPlayersOwn()
    {
        var (now, status) = await Scenes.StateOf(FakeScene.BitPerfect);
        var r = Readout.Of(now, status with { Error = new EngineError { Code = "deviceUnplugged" } }, "FiiO Q7", En);
        Assert.Equal(Tone.Alarm, r.Tone);
        Assert.Equal("Error", r.Lamp);
        Assert.Equal("the device was disconnected", r.Verdict);
        // The numbers still say what the track was going to the DAC as.
        Assert.Equal("192", r.Rate);

        // The player's own comes first.
        var own = Readout.Of(now, status, "FiiO Q7", En, "Couldn't play “II. Adagio”: no");
        Assert.Equal(Tone.Alarm, own.Tone);
        Assert.Equal("Couldn't play “II. Adagio”: no", own.Verdict);
    }

    [Fact]
    public async Task SharedModeGoesThroughTheWindowsMixer()
    {
        var (bp, status) = await Scenes.StateOf(FakeScene.BitPerfect);
        var now = bp! with { Signal = bp.Signal with { Exclusive = false, BitPerfect = false, IntegerMode = false, DacFloat = true } };
        var r = Readout.Of(now, status, "FiiO Q7", En);
        Assert.Equal(Tone.Dsp, r.Tone);
        Assert.Equal("FiiO Q7, WASAPI shared", r.Place);
        Assert.Equal("Changed: Windows mixer.", r.Verdict);
        Assert.Equal("float", r.Chain?[2].Detail);
        Assert.Equal(SignalState.Processed, Signals.StateOf(now, status));
    }

    [Fact]
    public async Task NoBitPerfectDuringACrossfadeOrUnderASoftwareVolume()
    {
        var (now, status) = await Scenes.StateOf(FakeScene.BitPerfect);
        var crossfading = status with { Crossfading = true };
        Assert.Equal("Crossfade", Readout.Of(now, crossfading, "FiiO Q7", En).Lamp);
        Assert.Equal(SignalState.Processed, Signals.StateOf(now, crossfading));
        var quieter = status with { VolumeDb = -6 };
        Assert.NotEqual("Bit-perfect", Readout.Of(now, quieter, "FiiO Q7", En).Lamp);
        Assert.Equal(SignalState.Processed, Signals.StateOf(now, quieter));
    }

    /// <summary>"To the DAC" over the figures only in exclusive mode (shared, they are the Windows
    /// mixer's format), and not over Bluetooth nor to a virtual device.</summary>
    [Fact]
    public async Task TheDacCaptionOnlyWhereTheDacsFormatIsKnown()
    {
        var (bp, status) = await Scenes.StateOf(FakeScene.BitPerfect);
        var exclusive = bp! with { Signal = bp.Signal with { Exclusive = true, Transport = "Usb" } };
        Assert.True(Readout.Of(exclusive, status, "FiiO Q7", En).AtDac);
        Assert.False(Readout.Of(exclusive with { Signal = exclusive.Signal with { Exclusive = false } }, status, "FiiO Q7", En).AtDac);
        Assert.False(Readout.Of(exclusive with { Signal = exclusive.Signal with { Transport = "Bluetooth" } }, status, "AirPods", En).AtDac);
        Assert.False(Readout.Of(exclusive with { Signal = exclusive.Signal with { Transport = "Virtual" } }, status, "Cable", En).AtDac);
    }

    /// <summary>A DTS-CD reads as what the engine says it is, not as the FLAC it hides in; a codec
    /// with no bit depth (DTS, MP3) shows none rather than "?".</summary>
    [Fact]
    public async Task ADtsCdIsNamedAndShowsNoBitDepth()
    {
        var (bp, status) = await Scenes.StateOf(FakeScene.BitPerfect);
        var dts = bp! with { Signal = bp.Signal with { SourceBits = null, SourceLossy = true, SourceFormat = "DTS-CD", Layout = "5.1" } };
        var r = Readout.Of(dts, status, "FiiO Q7", En);
        Assert.Equal("File: 192 kHz, DTS-CD, 5.1", r.Source);
        Assert.Equal("DTS-CD", r.Chain![0].Detail);
        Assert.StartsWith("DTS-CD 192 → ", r.Rates);
        Assert.DoesNotContain("?", r.Rates);
        // Without the engine's word: the file's own type.
        var plain = dts with { Signal = dts.Signal with { SourceFormat = null } };
        Assert.Equal("File: 192 kHz, FLAC, 5.1", Readout.Of(plain, status, "FiiO Q7", En).Source);
    }

    [Fact]
    public async Task TruncationGoesByTheEnginesSignificantBitsNotTheStoredWidth()
    {
        var (bp, status) = await Scenes.StateOf(FakeScene.BitPerfect);
        // 24-bit audio padded out to 32 (or a 32-bit float file): nothing is cut, still bit-perfect.
        var padded = bp! with { Signal = bp.Signal with { SourceBits = 32, SourceTruncated = false, BitPerfect = true } };
        var r = Readout.Of(padded, status, "FiiO Q7", En);
        Assert.Null(r.Links[0]);
        Assert.Equal("Bit-perfect", r.Lamp);
        Assert.Equal(SignalState.BitPerfect, Signals.StateOf(padded, status));

        // Real 32-bit integer audio: the status settles on cut, and the note names the width.
        var cut = status with { NowRev = padded.Rev, BitPerfect = false, SourceTruncated = true };
        r = Readout.Of(padded, cut, "FiiO Q7", En);
        Assert.Equal("32 bits truncated to 24", r.Links[0]);
        // A float file is rounded, not cut, and to what the engine says: a 32-bit integer DAC's 32.
        var rounded = padded with { Signal = padded.Signal with { SourceFloat = true, SourceKeptBits = 32 } };
        Assert.Equal("32-bit float rounded to 32 bits, a difference below −192 dB", Readout.Of(rounded, cut, "FiiO Q7", En).Links[0]);
        // A 64-bit float file is rounded twice (to the engine's f32 samples, then to 24 bits): −140 dB, not −144.
        var twice = padded with { Signal = padded.Signal with { SourceBits = 64, SourceFloat = true, SourceKeptBits = 24 } };
        Assert.Equal("64-bit float rounded to 24 bits, a difference below −140 dB", Readout.Of(twice, cut, "FiiO Q7", En).Links[0]);
        var narrow = padded with { Signal = padded.Signal with { SourceKeptBits = 16 } };
        Assert.Equal("32 bits truncated to 16", Readout.Of(narrow, cut, "FiiO Q7", En).Links[0]);
        Assert.NotEqual("Bit-perfect", r.Lamp);
        Assert.Equal(SignalState.Processed, Signals.StateOf(padded, cut));

        // A status about another track (an older rev) doesn't speak for this one.
        var other = cut with { NowRev = padded.Rev + 1 };
        Assert.Null(Readout.Of(padded, other, "FiiO Q7", En).Links[0]);
        Assert.Equal(SignalState.BitPerfect, Signals.StateOf(padded, other));
    }

    [Fact]
    public async Task InRussianAndArabic()
    {
        var (now, status) = await Scenes.StateOf(FakeScene.Processing);
        var ru = Readout.Of(now, status, "FiiO Q7", Texts.Russian);
        Assert.Equal("Файл: 44,1 кГц, 16 бит, FLAC", ru.Source);
        Assert.Equal("Файл", ru.Chain?[0].Name);
        var ar = Readout.Of(now, status, "FiiO Q7", Texts.Arabic);
        // Spec-sheet digits: Western, as the web UI and Android write them.
        Assert.Equal("176.4", ar.Rate);
        Assert.Contains("44.1", ar.Source, StringComparison.Ordinal);
        Assert.StartsWith("الملف", ar.Source, StringComparison.Ordinal);
    }

    [Fact]
    public async Task TheRateTheOutputRunsAt()
    {
        var (bp, _) = await Scenes.StateOf(FakeScene.BitPerfect);
        Assert.Equal("192 kHz", En.LiveRate(bp));
        Assert.Null(En.LiveRate(null));
        Assert.Equal("DSD256", En.LiveRate(bp! with { Signal = bp.Signal with { DsdOut = 256 } }));
    }

    /// <summary>A queue waiting to resume, nothing loaded: the card says so, with the track's name.</summary>
    [Fact]
    public void ReadyToResume()
    {
        var r = Readout.Of(null, new Status(), "FiiO Q7", En, restoredTitle: "II. Adagio");
        Assert.Equal(Tone.Off, r.Tone);
        Assert.Equal("Ready to resume", r.Lamp);
        Assert.Equal("II. Adagio", r.Source);
        Assert.Equal("Press play to resume from your saved position.", r.Verdict);
        Assert.Null(r.Rate);
        Assert.Null(r.Chain);
        // An error is said first.
        Assert.Equal("Error", Readout.Of(null, new Status(), "FiiO Q7", En, "no", restoredTitle: "II. Adagio").Lamp);
    }

    /// <summary>The left/right check: what to listen for, instead of what became of the tones.</summary>
    [Fact]
    public async Task TheChannelCheckSaysWhatToListenFor()
    {
        var (bp, status) = await Scenes.StateOf(FakeScene.BitPerfect);
        var tones = bp! with { Path = "", Signal = bp.Signal with { SourceRate = 48000, DeviceRate = 48000, BitPerfect = false } };
        // (Also before a status speaks of it.)
        foreach (var s in new[] { status, new Status() })
        {
            var r = Readout.Of(tones, s, "FiiO Q7", En, testing: true);
            Assert.Equal(Tone.Ok, r.Tone);
            Assert.Equal("Channel check", r.Lamp);
            Assert.Equal("Test signal", r.Source);
            Assert.Equal("First a low tone in the left ear, then a high one in the right. If it's the other way round, the channels are swapped.", r.Verdict);
            Assert.Null(r.Rates);
            Assert.Equal("48", r.Rate);
            Assert.Equal(new ChainNode("File", "test"), r.Chain![0]);
        }
        Assert.Equal("Error", Readout.Of(tones, status with { Error = new EngineError { Code = "deviceUnplugged" } }, "FiiO Q7", En, testing: true).Lamp);
    }
}
