using System.Text.Json;
using BitSpring.Model;

namespace BitSpring.Tests;

// The sleep timer as the core tells of it and as the player shows it (Android's SleepTimerTest.kt),
// over the stand-in core, whose clock moves only when a test moves it.
public sealed class SleepTimerTests
{
    private sealed class Player
    {
        public readonly ManualTime Time = new();
        public readonly FakeBackend Core;
        public readonly SlowCore Slow;
        public readonly PlayerStore Store;

        private Player()
        {
            Core = new FakeBackend(FakeScene.BitPerfect, Time);
            Slow = new SlowCore(Core);
            Store = new PlayerStore(new PlayerApi(Slow), new UiSettings(Core.UiSettingsValues()), Texts.English, InlineDispatcher.Instance) { Clock = Time };
            Store.AdoptQueue(Core.SampleQueue, Core.StartIndex);
        }

        public static async Task<Player> Loaded()
        {
            var player = new Player();
            await player.Store.LoadAsync();
            player.Core.Asked.Clear();
            return player;
        }

        public async Task After(double seconds)
        {
            Time.Advance(TimeSpan.FromSeconds(seconds));
            await Store.RefreshAsync();
        }
    }

    private static SleepTimer? Read(string json) => JsonSerializer.Deserialize(json, ModelJson.Default.Status)!.Sleep;

    private static TimeSpan Ms(double ms) => TimeSpan.FromMilliseconds(ms);

    [Fact]
    public void TheStatusSaysNoneATimeOrTheEndOfTheTrack()
    {
        Assert.Null(Read("""{"sleep":null}"""));
        Assert.Null(Read("{}"));
        Assert.Equal(new SleepTimer { EndsAt = 1_800_000, LeftMs = 60_000 }, Read("""{"sleep":{"endsAt":1800000,"leftMs":60000}}"""));
        Assert.Equal(new SleepTimer(), Read("""{"sleep":{"endsAt":null,"leftMs":null}}"""));
    }

    [Fact]
    public void TheTimeLeftReachesZeroOnlyAtTheEnd()
    {
        var t = SleepCountdown.Of(new SleepTimer { EndsAt = 100_000, LeftMs = 60_000 }, Ms(40_000), null)!.Value;
        Assert.Equal(60, t.SecondsLeft(Ms(40_000)));
        Assert.Equal(60, t.SecondsLeft(Ms(40_001)));
        Assert.Equal(59, t.SecondsLeft(Ms(41_000)));
        Assert.Equal(1, t.SecondsLeft(Ms(99_999)));
        Assert.Equal(0, t.SecondsLeft(Ms(100_000)));
        Assert.Equal(0, t.SecondsLeft(Ms(500_000)));
        // The end of a track has no time.
        Assert.Null(SleepCountdown.Of(new SleepTimer(), Ms(0), null));
        Assert.Null(SleepCountdown.Of(null, Ms(0), null));
    }

    [Fact]
    public void EachLookIsAMomentAfterAnotherSecondIsUp()
    {
        var t = SleepCountdown.Of(new SleepTimer { EndsAt = 10_000, LeftMs = 10_000 }, Ms(0), null)!.Value;
        foreach (double now in new[] { 0, 0.5, 300, 999, 1000, 9_999.5 })
        {
            var next = Ms(now) + t.ToNextSecond(Ms(now));
            Assert.InRange(t.ToNextSecond(Ms(now)), Ms(1), Ms(1001));
            Assert.True(t.SecondsLeft(next) == t.SecondsLeft(Ms(now)) - 1 || t.ToNextSecond(Ms(now)) == Ms(1));
        }
        // Over, until the core says so: once a second, not over and over.
        Assert.Equal(Ms(501), t.ToNextSecond(Ms(10_500)));
    }

    /// <summary>Of one timer's answers the one that was quickest on its way counts: a second shown doesn't come back.</summary>
    [Fact]
    public void ASlowerAnswerDoesNotTurnTheCountdownBack()
    {
        var timer = new SleepTimer { EndsAt = 100_000, LeftMs = 60_000 };
        var quick = SleepCountdown.Of(timer, Ms(40_002), null);
        var slow = SleepCountdown.Of(timer with { LeftMs = 59_000 }, Ms(41_050), quick);
        Assert.Equal(quick, slow);
        Assert.Equal(59, slow!.Value.SecondsLeft(Ms(41_050)));
        // A quicker one puts it right.
        var right = SleepCountdown.Of(timer with { LeftMs = 58_000 }, Ms(42_000), slow);
        Assert.Equal(Ms(100_000), right!.Value.Due);
        // Set anew: another end, another countdown.
        Assert.Equal(Ms(642_000), SleepCountdown.Of(new SleepTimer { EndsAt = 642_000, LeftMs = 600_000 }, Ms(42_000), right)!.Value.Due);
    }

    /// <summary>What the core's <c>set_sleep_timer</c> is sent for each of the three.</summary>
    [Fact]
    public async Task TheCommandSaysMinutesTheEndOfTheTrackOrNeither()
    {
        var p = await Player.Loaded();
        await p.Store.SleepInAsync(30);
        await p.Store.SleepAfterTrackAsync();
        await p.Store.SleepOffAsync();
        Assert.Equal(
            [
                """{"minutes":30,"endOfTrack":false}""",
                """{"minutes":null,"endOfTrack":true}""",
                """{"minutes":null,"endOfTrack":false}""",
            ],
            p.Core.Asked.Where(a => a.Command == "set_sleep_timer").Select(a => a.Args));
    }

    [Fact]
    public async Task TheMusicPausesWhenTheMinutesAreOver()
    {
        var p = await Player.Loaded();
        var s = p.Store;
        Assert.False(s.SleepOn);
        Assert.Equal("", s.SleepTime);
        Assert.Equal("Pauses the music by itself.", s.SleepLine);
        await s.SleepInAsync(10);
        Assert.True(s.SleepOn);
        Assert.Equal("10:00", s.SleepTime);
        Assert.Equal("The music pauses in 10:00", s.SleepLine);
        await p.After(299.5);
        Assert.Equal("5:01", s.SleepTime);
        Assert.True(s.Playing);
        await p.After(300);
        Assert.Equal("0:01", s.SleepTime);
        await p.After(0.5);
        Assert.False(s.Playing);
        Assert.False(s.SleepOn);
        Assert.Equal("", s.SleepTime);
        // Paused where it was then, and there it stays; Play goes on, with no timer.
        string at = s.PositionText;
        await p.After(3600);
        Assert.Equal(at, s.PositionText);
        await s.TogglePauseAsync();
        Assert.True(s.Playing);
        await p.After(5);
        Assert.True(s.Playing);
    }

    [Fact]
    public async Task ATimerIsSetAnewAndTakenOff()
    {
        var p = await Player.Loaded();
        var s = p.Store;
        await s.SleepInAsync(120);
        Assert.Equal("120:00", s.SleepTime);
        await p.After(60);
        await s.SleepInAsync(15);
        Assert.Equal("15:00", s.SleepTime);
        await s.SleepOffAsync();
        Assert.False(s.SleepOn);
        await p.After(1000);
        Assert.True(s.Playing);
    }

    [Fact]
    public async Task AtTheTracksEndTheNextOneWaits()
    {
        var p = await Player.Loaded();
        var s = p.Store;
        Assert.True(s.CanSleepAfterTrack);
        await s.SleepAfterTrackAsync();
        Assert.True(s.SleepOn);
        Assert.Equal("", s.SleepTime);
        Assert.Equal("The music pauses when the track ends", s.SleepLine);
        await p.After(200);
        Assert.False(s.Playing);
        Assert.False(s.SleepOn);
        Assert.Equal("II. Adagio", s.Title);
        Assert.Equal("0:00", s.PositionText);
    }

    [Fact]
    public async Task NoTracksEndToWaitForOnceTheQueueHasPlayedOut()
    {
        var p = await Player.Loaded();
        var s = p.Store;
        await s.PlayIndexAsync(3);
        await p.After(1000);
        Assert.True(s.HasShown);
        Assert.False(s.CanSleepAfterTrack);
        await s.PlayIndexAsync(0);
        Assert.True(s.CanSleepAfterTrack);
        s.ClearQueue();
        Assert.False(s.CanSleepAfterTrack);
    }

    /// <summary>
    /// The window seen, the time left goes on between the statuses, and only it: nothing else of
    /// the player is told to be drawn again.
    /// </summary>
    [Fact]
    public async Task ItCountsDownByItselfAndTouchesNothingElse()
    {
        var p = await Player.Loaded();
        var s = p.Store;
        await s.SleepInAsync(10);
        s.SetVisible(true);
        // No status comes in from now on.
        p.Slow.Held.Add("status");
        s.PollNow();
        var changed = new HashSet<string?>();
        s.PropertyChanged += (_, e) => changed.Add(e.PropertyName);
        p.Time.Advance(TimeSpan.FromSeconds(5.4));
        for (int i = 0; i < 300 && s.SleepTime != "9:55"; i++)
        {
            await Task.Delay(10, TestContext.Current.CancellationToken);
        }
        Assert.Equal("9:55", s.SleepTime);
        Assert.Equal("The music pauses in 9:55", s.SleepLine);
        Assert.Equal([nameof(PlayerStore.SleepLine), nameof(PlayerStore.SleepTime)], changed.Order());
        // Out of sight it isn't counted; seen again, it is right at once.
        s.SetVisible(false);
        p.Time.Advance(TimeSpan.FromSeconds(60));
        await Task.Delay(1100, TestContext.Current.CancellationToken);
        Assert.Equal("9:55", s.SleepTime);
        s.SetVisible(true);
        Assert.Equal("8:55", s.SleepTime);
        s.SetVisible(false);
    }

    [Fact]
    public async Task ItSpeaksTheLanguagePicked()
    {
        var p = await Player.Loaded();
        await p.Store.SleepInAsync(20);
        p.Store.Strings = Texts.Russian;
        Assert.Equal("Пауза через 20:00", p.Store.SleepLine);
    }
}
