using BitSpring.Model;

namespace BitSpring.Tests;

// What the Enhancers panel offers and says, worked out without a screen (Enhancers.cs).

public sealed class EnhancersTests
{
    private static readonly Strings En = Texts.English;

    private static Device Dac(params double[] rates) => new() { Uid = "dac", Key = "dac", Name = "DAC", Rates = rates };

    [Fact]
    public void UpsamplingOffersTheRatesTheDacReaches()
    {
        // The Q7 takes 768 kHz: every choice.
        Assert.Equal([null, 192, 384, 768], Enhancers.UpsampleChoices(Dac(44100, 48000, 352800, 384000, 705600, 768000), null));
        // Up to 384 kHz (or 352.8: the 44.1 kHz family's): no 768.
        Assert.Equal([null, 192, 384], Enhancers.UpsampleChoices(Dac(44100, 48000, 352800), null));
        // A 48 kHz DAC keeps the lowest (it upsamples to its own top), and one chosen before stays.
        Assert.Equal([null, 192], Enhancers.UpsampleChoices(Dac(44100, 48000), null));
        Assert.Equal([null, 192, 768], Enhancers.UpsampleChoices(Dac(44100, 48000), 768));
        // Rates not known yet: all of them.
        Assert.Equal([null, 192, 384, 768], Enhancers.UpsampleChoices(Dac(), null));
        Assert.Equal([null, 192, 384, 768], Enhancers.UpsampleChoices(null, null));
    }

    [Fact]
    public void TheFooterNamesWhatBreaksBitPerfect()
    {
        // The defaults: the lossy correction on, lossless untouched.
        Assert.Equal("enh.footerLossy", Enhancers.FooterKey(DspSettings.Defaults, null));
        Assert.Equal("Lossless files go to the DAC bit-perfect, MP3 and AAC with corrections.", Enhancers.Footer(En, DspSettings.Defaults, null));
        var pure = DspSettings.Defaults with { Headroom = false };
        Assert.Equal("No processing is on: the signal goes to the DAC bit-perfect.", Enhancers.Footer(En, pure, null));
        Assert.Equal("off", Enhancers.Summary(En, pure, null));
        // The peak headroom alone changes nothing lossless.
        Assert.Equal("enh.footerPure", Enhancers.FooterKey(pure with { PeakHeadroom = true }, null));

        var upsampling = pure with { UpsampleKhz = 384 };
        Assert.Equal("Bit-perfect is off because of: upsampling. With that off, lossless files go to the DAC untouched again.", Enhancers.Footer(En, upsampling, null));
        var more = upsampling with { Crossfeed = Crossfeed.Light, Level = LevelMode.Album };
        Assert.Equal(["enh.on.upsampling", "enh.on.eq", "enh.on.crossfeed", "enh.on.level"], Enhancers.ActiveProcessing(more, "Room"));
        Assert.Equal("enh.footerOn", Enhancers.FooterKey(more, "Room"));
        Assert.Contains(En.List("upsampling", "equalizer", "crossfeed", "volume levelling"), Enhancers.Footer(En, more, "Room"), StringComparison.Ordinal);
    }

    [Fact]
    public void AFilterStepIsSaidWhileItsFilterIsTheOneChosen()
    {
        var linear = DspSettings.Defaults with { UpsampleKhz = 384, UpsampleFilter = UpsampleFilter.Linear, UpsampleTaps = 65536 };
        var shorter = new FilterStepped(UpsampleFilter.Linear, 65536);
        Assert.Equal("The processor could not keep up: the filter length was reduced to 64k.", Enhancers.FilterNotice(En, shorter, linear));
        Assert.Equal("The processor could not keep up: the standard filter is on.", Enhancers.FilterNotice(En, new FilterStepped(null, null), linear with { UpsampleFilter = null }));
        // Another filter picked since: nothing to say.
        Assert.Null(Enhancers.FilterNotice(En, shorter, linear with { UpsampleFilter = UpsampleFilter.Minimum }));
        Assert.Null(Enhancers.FilterNotice(En, null, linear));
        // A length that ends in an abbreviation's dot ends the sentence with it.
        string ru = Enhancers.FilterNotice(Texts.Russian, shorter, linear)!;
        Assert.DoesNotContain("..", ru, StringComparison.Ordinal);
        Assert.Contains(Texts.Russian.T("enh.len.65536").TrimEnd('.'), ru, StringComparison.Ordinal);
    }

    [Fact]
    public void TheDsdNotice()
    {
        var dsd256 = DspSettings.Defaults with { DsdOut = 256 };
        Assert.Equal("The processor could not keep up: output lowered to DSD128.", Enhancers.DsdNotice(En, new DsdStepped(128, 7, "rate"), dsd256 with { DsdOut = 128 }, null));
        Assert.Equal("The processor could not keep up: switched to the 5th-order modulator.", Enhancers.DsdNotice(En, new DsdStepped(256, 5, "order"), dsd256 with { DsdOrder = 5 }, null));
        Assert.Equal("The processor could not keep up: DSD output turned off.", Enhancers.DsdNotice(En, new DsdStepped(null, null, "off"), DspSettings.Defaults, null));
        // The DAC takes less than chosen.
        Assert.Equal("This device takes no more than DSD128 over DoP.", Enhancers.DsdNotice(En, null, dsd256, new Signal { DsdOut = 128 }));
        Assert.Null(Enhancers.DsdNotice(En, null, dsd256, new Signal { DsdOut = 256 }));
        Assert.Null(Enhancers.DsdNotice(En, null, DspSettings.Defaults, null));
    }

    [Fact]
    public void TheModulatorsSignalToNoise()
    {
        Assert.Equal(119, Enhancers.DsdSnr(64, 7));
        Assert.Equal(127, Enhancers.DsdSnr(128, 5));
        Assert.Equal(160, Enhancers.DsdSnr(256, 7));
    }

    [Fact]
    public void ProcessorLoad()
    {
        var filter = new Signal { UpsampleFilter = UpsampleFilter.Linear };
        Assert.Equal(7, Enhancers.LoadPercent(filter, 0.07)!.Value, 6);
        // The standard filter costs next to nothing: not shown.
        Assert.Null(Enhancers.LoadPercent(new Signal(), 0.07));
        Assert.Null(Enhancers.LoadPercent(filter, null));
        Assert.Equal("Processor load: 7% of one core", Enhancers.LoadText(En, 7));
        Assert.Equal("Processor load: 3.4% of one core", Enhancers.LoadText(En, 3.4));
        Assert.Equal("Processor load: 34% of one core", Enhancers.LoadText(En, 34.4));
    }

    [Fact]
    public void TheOutputsToCopyFrom()
    {
        var byDevice = new Dictionary<string, DspEntry>
        {
            ["q7"] = new() { Name = "FiiO Q7", Settings = DspSettings.Defaults },
            ["speakers"] = new() { Name = "Speakers (Realtek(R) Audio)", Settings = DspSettings.Defaults },
            // Kept by an earlier version, which kept no names.
            ["old-uid"] = new() { Name = "old-uid", Settings = DspSettings.Defaults },
        };
        var others = Enhancers.OtherOutputs(byDevice, "q7", En);
        Assert.Equal([new DspSource("old-uid", "Output used before"), new DspSource("speakers", "Speakers (Realtek(R) Audio)")], others);
        Assert.Equal(2, Enhancers.OtherOutputs(byDevice, "speakers", En).Count);
    }

    [Fact]
    public void TheLevellingLines()
    {
        Assert.Empty(Enhancers.LevellingLines(En, null));
        Assert.Empty(Enhancers.LevellingLines(En, new LoudnessStatus()));

        var part = Enhancers.LevellingLines(En, new LoudnessStatus { Analysed = 812, Tracks = 1026 });
        Assert.Equal([new LevellingLine("Library measured: 812 of 1,026", null, LevellingAction.Measure, "Measure the whole library")], part);

        var running = Enhancers.LevellingLines(En, new LoudnessStatus { Analysed = 812, Tracks = 1026, Running = [900, 1026], Untagged = 3 });
        var line = Assert.Single(running);
        Assert.Equal("Measuring the library: 900 of 1,026", line.Text);
        Assert.Equal(LevellingAction.StopMeasuring, line.Action);
        Assert.Equal(900.0 / 1026, line.Progress!.Value, 6);

        var done = Enhancers.LevellingLines(En, new LoudnessStatus { Analysed = 1026, Tracks = 1026, Untagged = 40, Tagged = [10, 2] });
        Assert.Equal(
            ["Library measured: 1,026 of 1,026", "Written to tags: 10. Couldn't write: 2.", "Measured, not yet in the files' tags: 40"],
            done.Select(l => l.Text));
        Assert.Equal([LevellingAction.None, LevellingAction.None, LevellingAction.WriteTags], done.Select(l => l.Action));

        var tagging = Enhancers.LevellingLines(En, new LoudnessStatus { Analysed = 1026, Tracks = 1026, Untagged = 40, Tagging = [5, 40] });
        Assert.Equal(LevellingAction.StopTags, tagging[^1].Action);
        Assert.Equal("Writing tags: 5 of 40", tagging[^1].Text);
    }

    [Fact]
    public void TheRemotesCodeIsReadFromTheCoresPicture()
    {
        // As the qrcode crate writes it.
        string svg = """<?xml version="1.0" standalone="yes"?><svg xmlns="http://www.w3.org/2000/svg" version="1.1" width="29" height="29" viewBox="0 0 29 29" shape-rendering="crispEdges"><rect x="0" y="0" width="29" height="29" fill="#fff"/><path fill="#000" d="M4 4h7v1H4V4M12 4h1v2H12V4"/></svg>""";
        var code = QrCode.Read(svg)!;
        Assert.Equal(29, code.Size);
        Assert.Equal([new QrCode.Module(4, 4, 7, 1), new QrCode.Module(12, 4, 1, 2)], code.Dark);
        Assert.Null(QrCode.Read(null));
        Assert.Null(QrCode.Read("<svg/>"));
        Assert.Null(QrCode.Read("""<svg viewBox="0 0 29 29"><path d="M4 4x"/></svg>"""));

        // The stand-in's picture reads the same way: 25 modules with a quiet zone of 4, 8 units each.
        var picture = QrCode.Read(QrCode.Picture())!;
        Assert.Equal(264, picture.Size);
        Assert.Contains(new QrCode.Module(32, 32, 8, 8), picture.Dark);
        Assert.True(picture.Dark.Count > 100);
    }
}
