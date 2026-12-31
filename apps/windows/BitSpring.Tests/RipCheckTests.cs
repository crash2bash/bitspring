using System.Text.Json;
using BitSpring.Model;

namespace BitSpring.Tests;

// A CD rip against other people's rips of the disc: the rules (the Apple app's RipRulesTests), and
// the album page's check over the stand-in core (AlbumChecksTests there).

public sealed class RipRulesTests
{
    private static readonly Strings En = Texts.English;

    private static LibTrack Track(int n, int rate = 44_100, int? bits = 16, int channels = 2, bool lossless = true) => new()
    {
        Path = $"/m/{n}.flac",
        Title = $"T{n}",
        Album = "A",
        TrackNumber = n,
        Duration = 200,
        SampleRate = rate,
        Bits = bits,
        Channels = channels,
        Format = "FLAC",
        Lossless = lossless,
        AlbumId = "a",
    };

    [Fact]
    public void WhatLooksLikeACdRip()
    {
        Assert.True(Quality.RipFit([Track(1), Track(2)]));
        Assert.False(Quality.RipFit([]));
        Assert.False(Quality.RipFit([Track(1), Track(2, bits: 24)]));
        Assert.False(Quality.RipFit([Track(1, rate: 48_000)]));
        Assert.False(Quality.RipFit([Track(1, channels: 1)]));
        Assert.False(Quality.RipFit([Track(1, bits: null, lossless: false)]));
    }

    [Fact]
    public void WhenItIsOfferedAndWhatItSays()
    {
        var unknown = new RipResult { Status = "unknown" };
        var partly = new RipResult { Status = "partly", Known = 12, Tracks = [true, false, null, false] };
        var different = new RipResult { Status = "different", Known = 5 };
        var unfit = new RipResult { Kind = "unfit", Why = "frames" };
        Assert.True(Quality.RipOffer(fit: true, null));
        Assert.True(Quality.RipOffer(fit: true, unknown));
        Assert.False(Quality.RipOffer(fit: true, partly));
        Assert.False(Quality.RipOffer(fit: true, unfit));
        Assert.False(Quality.RipOffer(fit: false, null));
        Assert.False(Quality.RipOffer(fit: false, unknown));
        Assert.Equal([false, true, false, true, false], new[] { 0, 1, 2, 3, 9 }.Select(i => Quality.RipMiss(partly, i)));
        Assert.False(Quality.RipMiss(null, 0));
        Assert.True(Quality.RipBad(partly));
        Assert.True(Quality.RipBad(different));
        Assert.False(Quality.RipBad(unknown));
        Assert.False(Quality.RipBad(unfit));
        Assert.False(Quality.RipBad(null));
        // By their numbers, else by their places.
        Assert.Equal([2, 4], Quality.RipBadTracks(partly, [1, 2, 3, null]));
        Assert.Equal([12, 14], Quality.RipBadTracks(partly, [11, 12, 13, 14]));

        Assert.Equal("tracks 2, 4 differ from other people's rips of this disc, the rest match. Those tracks were probably ripped with errors.", En.RipText(partly, [1, 2, 3, 4]));
        Assert.Equal(
            "verified. The audio is the same as in 1 other rip of this disc. It is another pressing: its audio is shifted by 6 samples.",
            En.RipText(new RipResult { Status = "verified", Matching = 1, Known = 3, Offset = -6 }, []));
        Assert.Equal("verified. The audio is the same as in 7 other rips of this disc.", En.RipText(new RipResult { Status = "verified", Matching = 7, Known = 9 }, []));
        Assert.Equal("it matches nothing in the database, which holds 5 rips of this disc.", En.RipText(different, []));
        Assert.StartsWith("this disc isn't in the database yet", En.RipText(unknown, []));
        Assert.StartsWith("not checked. A track isn't a whole number", En.RipText(unfit, []));
    }

    [Fact]
    public void EveryLanguageHasItsWords()
    {
        foreach (var locale in UiLocale.All)
        {
            var s = Texts.In(locale.Code);
            foreach (string key in (string[])["rip.check", "rip.ask", "rip.go", "rip.reading", "rip.label", "rip.pressing", "rip.unknown", "rip.unfit.frames", "rip.unfit.format", "rip.unfit.length", "rip.error", "rip.track", "rip.trackHelp"])
            {
                Assert.True(s.Has(key), $"{locale.Code}: {key}");
            }
            Assert.Contains("7", s.RipText(new RipResult { Status = "verified", Matching = 7 }, []));
            Assert.Contains("2", s.RipText(new RipResult { Status = "partly", Tracks = [true, false] }, [1, 2]));
        }
    }

    [Fact]
    public void TheCoresAnswersRead()
    {
        var checkedOne = JsonSerializer.Deserialize("""{"kind":"checked","status":"partly","matching":0,"known":12,"offset":0,"tracks":[true,false,null],"checkedAt":5}""", ModelJson.Default.RipResult)!;
        Assert.Equal(("checked", "partly", 12, 5L), (checkedOne.Kind, checkedOne.Status, checkedOne.Known, checkedOne.CheckedAt));
        Assert.Equal([true, false, null], checkedOne.Tracks);
        var unfit = JsonSerializer.Deserialize("""{"kind":"unfit","why":"format"}""", ModelJson.Default.RipResult)!;
        Assert.Equal(("unfit", "format"), (unfit.Kind, unfit.Why));
        Assert.Empty(unfit.Tracks);
    }
}

public sealed class RipCheckTests
{
    private static readonly Strings En = Texts.English;

    private static async Task OpenAsync(World w, string title)
    {
        w.Library.Open(w.Library.Shelf.Single(a => a.Title == title));
        await w.Library.RipLoadedAsync();
    }

    [Fact]
    public async Task AnAlbumThatIsntACdsIsNotOffered()
    {
        var w = await World.Loaded();
        await OpenAsync(w, "Strings in Winter");
        Assert.False(w.Library.CanCheckRip);
        Assert.Equal("", w.Library.RipLine);
        Assert.Equal(0, w.Count("rip_cached"));
        // Nor checked, should it be asked for.
        await w.Library.CheckRipAsync();
        Assert.Equal(0, w.Count("rip_check"));
    }

    [Fact]
    public async Task TheTracksThatDifferAreNamedAndMarked()
    {
        var w = await World.Loaded();
        await OpenAsync(w, "City Rain");
        // An earlier answer is asked for; the check itself waits for the listener.
        Assert.Equal(1, w.Count("rip_cached"));
        Assert.Equal(0, w.Count("rip_check"));
        Assert.True(w.Library.CanCheckRip);
        Assert.Equal("Verify the rip", w.Library.RipLabel);
        await w.Library.CheckRipAsync();
        Assert.Equal(w.Library.AlbumTracks.Select(t => t.Path), w.Last("rip_check").GetProperty("paths").EnumerateArray().Select(p => p.GetString()));
        Assert.Equal("Rip: track 2 differs from other people's rips of this disc, the rest match. That track was probably ripped with errors.", w.Library.RipLine);
        Assert.True(w.Library.RipWarns);
        Assert.Equal([false, true, false, false], w.Library.AlbumTracks.Select(t => t.RipDiffers));
        // Answered: not offered again, here or when the album opens anew.
        Assert.False(w.Library.CanCheckRip);
        Assert.False(w.Library.CheckingRip);
        await OpenAsync(w, "Glasshouse");
        Assert.Equal("", w.Library.RipLine);
        Assert.False(w.Library.RipWarns);
        await OpenAsync(w, "City Rain");
        Assert.StartsWith("Rip: track 2", w.Library.RipLine);
        Assert.Equal(1, w.Count("rip_check"));
        // In another language at once.
        w.Player.Strings = Texts.Russian;
        Assert.StartsWith(Texts.Russian.T("rip.label") + ": ", w.Library.RipLine);
        Assert.Equal(Texts.Russian.T("rip.check"), w.Library.RipLabel);
    }

    [Fact]
    public async Task WhatTheCoreKeptShowsAsTheAlbumOpens()
    {
        var w = await World.Loaded();
        await OpenAsync(w, "Quiet Harbour");
        await w.Library.CheckRipAsync();
        // Another run of the app, over the same core.
        var again = new LibraryStore(w.Api, w.Player, w.Settings, InlineDispatcher.Instance)
        {
            Background = work =>
            {
                work();
                return Task.CompletedTask;
            },
        };
        await again.LoadAsync();
        again.Open(again.Shelf.Single(a => a.Title == "Quiet Harbour"));
        await again.RipLoadedAsync();
        Assert.Equal("Rip: verified. The audio is the same as in 7 other rips of this disc. It is another pressing: its audio is shifted by 6 samples.", again.RipLine);
        Assert.False(again.RipWarns);
        Assert.False(again.CanCheckRip);
        Assert.Equal(1, w.Count("rip_check"));
    }

    [Fact]
    public async Task ADiscTheDatabaseDoesntHaveIsOfferedAgain()
    {
        var w = await World.Loaded();
        await OpenAsync(w, "Low Tide");
        await w.Library.CheckRipAsync();
        Assert.Equal("Rip: this disc isn't in the database yet, so there is nothing to compare it with.", w.Library.RipLine);
        Assert.False(w.Library.RipWarns);
        Assert.True(w.Library.CanCheckRip);
    }

    [Fact]
    public async Task TheDatabaseOutOfReach()
    {
        var w = await World.Loaded();
        w.Core.RipOffline = true;
        await OpenAsync(w, "City Rain");
        await w.Library.CheckRipAsync();
        Assert.Equal("Couldn't verify the rip: couldn't reach CUETools Database: The network is out of reach.", w.Library.RipError);
        Assert.Equal("", w.Library.RipLine);
        Assert.True(w.Library.CanCheckRip);
        Assert.False(w.Library.CheckingRip);
        // It is that album's: another's page doesn't say it.
        await OpenAsync(w, "Quiet Harbour");
        Assert.Null(w.Library.RipError);
        // Online again: checked, and the error goes.
        await OpenAsync(w, "City Rain");
        w.Core.RipOffline = false;
        await w.Library.CheckRipAsync();
        Assert.Null(w.Library.RipError);
        Assert.StartsWith("Rip: track 2", w.Library.RipLine);
    }

    [Fact]
    public async Task ItsProgressWhileAnotherAlbumIsLookedAt()
    {
        SlowCore? slow = null;
        var w = await World.Loaded(wrap: core => slow = new SlowCore(core));
        slow!.Held.Add("rip_check");
        await OpenAsync(w, "City Rain");
        w.Core.RipReading = [2, 4];
        var check = w.Library.CheckRipAsync();
        Assert.True(w.Library.CheckingRip);
        Assert.Equal("Reading track 0 of 4…", w.Library.RipLabel);
        await World.Until(() => w.Library.RipLabel == "Reading track 2 of 4…");
        // The database is being asked: none is reading, the last count stays.
        w.Core.RipReading = null;
        // Another album meanwhile: its key waits, with its own words; a second check isn't made.
        await OpenAsync(w, "Quiet Harbour");
        Assert.Equal("Verify the rip", w.Library.RipLabel);
        Assert.True(w.Library.CanCheckRip);
        Assert.True(w.Library.CheckingRip);
        await w.Library.CheckRipAsync();
        Assert.Equal(1, slow.Waiting);
        await slow.ReleaseAllAsync();
        await check;
        Assert.False(w.Library.CheckingRip);
        // The answer is the album's it was asked for.
        Assert.Equal("", w.Library.RipLine);
        Assert.All(w.Library.AlbumTracks, t => Assert.False(t.RipDiffers));
        await OpenAsync(w, "City Rain");
        Assert.StartsWith("Rip: track 2", w.Library.RipLine);
        Assert.Equal(En.T("rip.check"), w.Library.RipLabel);
    }

    [Fact]
    public async Task RippedAnewUnderTheSameNamesTheAnswerIsGone()
    {
        var w = await World.Loaded();
        await OpenAsync(w, "City Rain");
        await w.Library.CheckRipAsync();
        Assert.StartsWith("Rip: track 2", w.Library.RipLine);
        await OpenAsync(w, "Quiet Harbour");
        w.Core.FilesReplaced(w.Core.Library.Tracks.First(t => t.Album == "City Rain").Path);
        await OpenAsync(w, "City Rain");
        await w.Library.RipLoadedAsync();
        Assert.Equal("", w.Library.RipLine);
        Assert.True(w.Library.CanCheckRip);
        Assert.All(w.Library.AlbumTracks, t => Assert.False(t.RipDiffers));
    }
}
