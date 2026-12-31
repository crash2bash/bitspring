using System.Text.Json.Nodes;
using BitSpring.Model;

namespace BitSpring.Tests;

// The shared translations as this app reads them, the language picked as the web UI and the other
// apps pick it, the wording helpers, the queue's order and the settings file in the web UI's terms.

public sealed class StringsTests
{
    private static readonly Strings En = Texts.English;

    /// <summary>
    /// Every key the player and the title bar look up. A key missing from a language falls back
    /// to English, but none should: the dictionaries are complete, and this keeps them so.
    /// </summary>
    private static readonly string[] PlayerKeys =
    [
        "np.idle", "signal.bitPerfect", "signal.processing", "lamp.error", "lamp.noSignal", "lamp.clipping",
        "lamp.unchanged", "lamp.altered", "lamp.crossfade", "source.file", "source.bits", "source.waiting",
        "chain.file", "chain.test", "chain.engine", "chain.processing", "chain.unchanged", "chain.integer",
        "chain.float", "chain.hal", "chain.headphones", "chain.lossy", "chain.lossless", "verdict.empty",
        "verdict.dop", "verdict.bitPerfect", "verdict.network", "verdict.lossy", "verdict.processed",
        "verdict.changed", "unit.khz", "unit.mhz", "dev.choose", "transport.BuiltIn", "err.play", "err.devices",
        "err.dsp", "mixer.windows", "lib.nTracks", "dur.m", "dur.hm", "enh.off", "enh.lossyOnly",
        "enh.on.upsampling", "enh.on.eq", "enh.len.65536", "step.resampleLinear", "step.resample",
    ];

    public static TheoryData<string> Languages => [.. UiLocale.All.Select(l => l.Code)];

    [Theory]
    [MemberData(nameof(Languages))]
    public void EveryLanguageLoadsWithThePlayersKeys(string code)
    {
        var dictionary = Texts.Dictionaries.Of(code);
        Assert.True(dictionary.Count > 500, $"{code}.json didn't load");
        Assert.All(PlayerKeys, key => Assert.True(dictionary.ContainsKey(key), $"{code} lacks {key}"));
    }

    [Fact]
    public void PlaceholdersAndPlurals()
    {
        Assert.Equal("Couldn't play “Hurt”: no", En.T("err.play", ("name", "Hurt"), ("error", "no")));
        Assert.Equal("no.such.key", En.T("no.such.key"));
        Assert.Equal("6 channels", En.Tn("layout.channels", 6));
        Assert.Equal("1 channel", En.Tn("layout.channels", 1));
        Assert.Equal("a, b", En.List("a", null, "", "b"));
        Assert.Equal("4 трека", Texts.Russian.Tn("lib.nTracks", 4));
        Assert.Equal("5 треков", Texts.Russian.Tn("lib.nTracks", 5));
    }

    [Fact]
    public void TheWindowsOwnWordsComeInEnglishEverywhere()
    {
        Assert.Equal("WASAPI exclusive", En.WasapiMode(true));
        Assert.Equal("WASAPI shared", Texts.Russian.WasapiMode(false));
        Assert.Equal("Windows mixer", En.OsMixer());
    }

    [Fact]
    public void TheMoreKeyIsNamedInEveryLanguage()
    {
        Assert.Equal("More", Texts.English.T("native.more"));
        Assert.Equal("Ещё", Texts.Russian.T("native.more"));
        Assert.Equal("المزيد", Texts.Arabic.T("native.more"));
        foreach (var locale in UiLocale.All.Skip(1))
        {
            Assert.NotEqual("More", Texts.In(locale.Code).T("native.more"));
        }
    }

    [Fact]
    public void PluralCategories()
    {
        Assert.Equal("one", PluralRules.Category(1, "ru"));
        Assert.Equal("few", PluralRules.Category(3, "ru"));
        Assert.Equal("many", PluralRules.Category(5, "uk"));
        Assert.Equal("one", PluralRules.Category(21, "ru"));
        Assert.Equal("many", PluralRules.Category(12, "pl"));
        Assert.Equal("few", PluralRules.Category(22, "pl"));
        Assert.Equal("zero", PluralRules.Category(0, "ar"));
        Assert.Equal("two", PluralRules.Category(2, "ar"));
        Assert.Equal("many", PluralRules.Category(11, "ar"));
        Assert.Equal("one", PluralRules.Category(0, "fr"));
        Assert.Equal("other", PluralRules.Category(0, "en"));
        Assert.Equal("other", PluralRules.Category(1, "ja"));
        Assert.Equal("few", PluralRules.Category(3, "cs"));
    }

    [Fact]
    public void Numbers()
    {
        Assert.Equal("44,1", Texts.In("de").Num(44.1));
        Assert.Equal("5.64", En.Num(5.6448, maxFraction: 2));
        Assert.Equal("192", En.Khz(192000));
        Assert.Equal("176.4", En.Khz(176400));
        Assert.Equal("44.1", Texts.Arabic.Num(44.1));
    }

    [Fact]
    public void LongDurations()
    {
        Assert.Equal("23 min", En.LongDuration(1391));
        Assert.Equal("1 h 12 min", En.LongDuration(72 * 60));
    }

    [Fact]
    public void MatchesLikeTheDesktop()
    {
        Assert.Equal("pt-br", UiLocale.Match("pt-PT")?.Code);
        Assert.Equal("zh-hant", UiLocale.Match("zh-TW")?.Code);
        Assert.Equal("zh-hant", UiLocale.Match("zh-Hant-HK")?.Code);
        Assert.Equal("zh-hans", UiLocale.Match("zh-CN")?.Code);
        Assert.Equal("nb", UiLocale.Match("no")?.Code);
        Assert.Equal("nb", UiLocale.Match("nn-NO")?.Code);
        Assert.Equal("ru", UiLocale.Match("ru_RU")?.Code);
        Assert.Null(UiLocale.Match("sr-Latn"));
    }

    [Fact]
    public void TheFirstKnownSystemLanguageWins()
    {
        Assert.Equal("de", UiLocale.Pick(["sr-Latn", "de-AT", "fr"]).Code);
        Assert.Equal("en", UiLocale.Pick(["sr-Latn"]).Code);
        Assert.Equal("ar", UiLocale.Resolve(UiLocale.Auto, ["ar-EG"]).Code);
        Assert.Equal("ja", UiLocale.Resolve("ja", ["ar-EG"]).Code);
        Assert.Equal("en", UiLocale.Resolve("xx", ["ar-EG"]).Code);
    }

    [Fact]
    public void Formats()
    {
        Assert.Equal("4:11", Format.Clock(251));
        Assert.Equal("0:00", Format.Clock(-3));
        Assert.Equal("So What", Format.TrackName("/m/a/01 So What.flac"));
        Assert.Equal("I. Allegro", Format.TrackName(@"D:\Music\Quartet\01 I. Allegro.flac"));
        Assert.Equal("1999", Format.TrackName("/m/a/1999.flac"));
        Assert.Equal("FLAC", Format.FormatOf("/m/a/album.flac#cue:3-"));
        Assert.Null(Format.FormatOf("/m/a/noext"));
        Assert.Equal("DSD64", Format.DsdName(2_822_400));
        Assert.Equal("DSD256", Format.DsdName(12_288_000));
    }

    [Fact]
    public void TheEnhancersKey()
    {
        Assert.Equal("MP3 and AAC only", Enhancers.Summary(En, DspSettings.Defaults, null));
        Assert.Equal("off", Enhancers.Summary(En, DspSettings.Defaults with { Headroom = false }, null));
        Assert.Equal("upsampling", Enhancers.Summary(En, DspSettings.Defaults with { UpsampleKhz = 192 }, null));
        Assert.Contains(", ", Enhancers.Summary(En, DspSettings.Defaults with { UpsampleKhz = 192 }, "HD 650"), StringComparison.Ordinal);
    }
}

public sealed class UiSettingsTests
{
    [Fact]
    public async Task KeepsWhatItDoesntKnowAndSavesAtOnce()
    {
        string folder = Path.Join(Path.GetTempPath(), $"bitspring-settings-{Guid.NewGuid():N}");
        Directory.CreateDirectory(folder);
        try
        {
            string file = Path.Join(folder, UiSettings.FileName);
            File.WriteAllText(file, """{"look":"glass","dspByDevice":{"x":{"name":"Q7"}},"npFace":"signal"}""");
            var settings = new UiSettings(file);
            Assert.Equal("signal", settings.String("npFace", "cover"));
            Assert.Equal("off", settings.String("repeat", "off"));
            settings.Put("repeat", "all");
            settings.Put("shuffle", true);
            settings.Put("dopDevices", ["a", "b"]);
            await settings.FlushAsync();

            var again = UiSettings.InFolder(folder);
            Assert.Equal("all", again.String("repeat", ""));
            Assert.True(again.Bool("shuffle", false));
            Assert.Equal(["a", "b"], again.StringList("dopDevices"));
            Assert.Equal("glass", again.String("look", ""));
            var kept = again.Decoded("dspByDevice", ModelJson.Default.DictionaryStringDspEntry);
            Assert.Equal("Q7", kept?["x"].Name);
            // Missing keys read as the web UI's defaults.
            Assert.Equal(DspSettings.Defaults, kept?["x"].Settings);
        }
        finally
        {
            Directory.Delete(folder, recursive: true);
        }
    }

    /// <summary>Damaged, it is kept beside the new one: the next save would overwrite every setting in it.</summary>
    [Theory]
    [InlineData("""{"language":"ru","shuf""")]
    [InlineData("[]")]
    [InlineData("null")]
    [InlineData("")]
    public async Task AnUnreadableFileIsMovedAside(string text)
    {
        string folder = Path.Join(Path.GetTempPath(), $"bitspring-settings-{Guid.NewGuid():N}");
        Directory.CreateDirectory(folder);
        try
        {
            string file = Path.Join(folder, UiSettings.FileName);
            File.WriteAllText(file, text);
            // (A look for a snapshot moves nothing.)
            Assert.Equal("off", UiSettings.ReadFromFolder(folder).String("repeat", "off"));
            Assert.True(File.Exists(file));

            var settings = UiSettings.InFolder(folder);
            Assert.Equal("off", settings.String("repeat", "off"));
            Assert.False(File.Exists(file));
            string kept = Assert.Single(Directory.GetFiles(folder));
            Assert.Matches(@"^ui-settings\.json\.bad-\d+$", Path.GetFileName(kept));
            Assert.Equal(text, File.ReadAllText(kept));
            settings.Put("repeat", "all");
            await settings.FlushAsync();
            Assert.Equal("all", UiSettings.InFolder(folder).String("repeat", ""));
            Assert.Equal(text, File.ReadAllText(kept));
        }
        finally
        {
            Directory.Delete(folder, recursive: true);
        }
    }

    [Fact]
    public void NoFileYetLeavesNothingBehind()
    {
        string folder = Path.Join(Path.GetTempPath(), $"bitspring-settings-{Guid.NewGuid():N}");
        Assert.Equal("off", UiSettings.InFolder(folder).String("repeat", "off"));
        Assert.False(Directory.Exists(folder));
    }

    [Fact]
    public void WrongTypesReadAsTheFallback()
    {
        var settings = new UiSettings(new JsonObject { ["shuffle"] = "yes", ["crossfade"] = "3", ["dopDevices"] = new JsonArray(1, "a") });
        Assert.False(settings.Bool("shuffle", false));
        Assert.Equal(0, settings.Double("crossfade", 0));
        Assert.Equal(["a"], settings.StringList("dopDevices"));
    }
}

public sealed class QueueTests
{
    [Fact]
    public void AShuffledOrderLeadsWithTheOneAskedFor()
    {
        int[] order = PlayOrder.Shuffled(10, 4, new Random(1));
        Assert.Equal(4, order[0]);
        Assert.Equal(Enumerable.Range(0, 10), order.Order());
        Assert.Equal([1, 2, 0], PlayOrder.Straight([2, 0, 1]));
    }

    [Fact]
    public void AppendRemoveMove()
    {
        var q = QueueState.Empty.Replacing(["a", "b", "c"]) with { Index = 1 };
        q = q.Appending(["d"]);
        Assert.Equal([0, 1, 2, 3], q.Straight);
        var moved = q.Moving([3], 0);
        Assert.Equal(["d", "a", "b", "c"], moved.Paths);
        Assert.Equal(2, moved.Index);
        var (rest, current) = moved.Removing(2);
        Assert.True(current);
        Assert.Equal(-1, rest.Index);
        Assert.Equal(["d", "a", "c"], rest.Paths);
    }

    [Fact]
    public void RepeatCycles()
    {
        Assert.Equal(RepeatMode.All, PlayOrder.NextRepeat(RepeatMode.Off));
        Assert.Equal(RepeatMode.One, PlayOrder.NextRepeat(RepeatMode.All));
        Assert.Equal(RepeatMode.Off, PlayOrder.NextRepeat(RepeatMode.One));
    }
}
