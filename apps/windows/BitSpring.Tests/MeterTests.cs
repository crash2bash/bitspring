using BitSpring.Model;

namespace BitSpring.Tests;

// Display.svelte's ballistics, as the Apple and Android apps' tests check them: instant attack,
// 0.8 dB per 40 ms release, a 1.5 s peak hold; and the same at a display's own frame rate.

public sealed class MeterBallisticsTests
{
    [Fact]
    public void AttackIsInstantAndReleaseIsSlow()
    {
        var b = new MeterBallistics();
        b.Step([-10, -20], 0);
        Assert.Equal([-10, -20], b.Level);
        b.Step([-60, -60], 40);
        Assert.Equal(-10.8, b.Level[0], 9);
        Assert.Equal("−11", b.Figure(0));
    }

    [Fact]
    public void ThePeakHoldsThenSinks()
    {
        var b = new MeterBallistics();
        b.Step([-6, -6], 0);
        for (long t = 40; t <= 1500; t += 40)
        {
            b.Step([-60, -60], t);
        }
        Assert.Equal(-6, b.Hold[0]);
        b.Step([-60, -60], 1540);
        Assert.Equal(-6.4, b.Hold[0], 9);
        Assert.InRange(b.HoldSegment(0), 0, MeterBallistics.Segments - 1);
    }

    [Fact]
    public void ComesToRest()
    {
        var b = new MeterBallistics();
        b.Step([-3, -3], 0);
        long t = 0;
        while (!b.AtRest && t < 60_000)
        {
            t += 40;
            b.Step([], t);
        }
        Assert.True(b.AtRest);
        Assert.Equal(-1, b.HoldSegment(0));
        Assert.Equal("−∞", b.Figure(1));
    }

    [Fact]
    public void SixtyFramesASecondFallAsFastAsTwentyFive()
    {
        var web = new MeterBallistics();
        var display = new MeterBallistics();
        web.Step([-10, -10], 0);
        display.Advance([-10, -10], 0, 1000.0 / 60);
        // One second of silence: 25 frames of 40 ms, or 60 of a 60 Hz display.
        for (int i = 1; i <= 25; i++)
        {
            web.Step([], i * 40);
        }
        for (int i = 1; i <= 60; i++)
        {
            display.Advance([], i * 1000L / 60, 1000.0 / 60);
        }
        Assert.Equal(web.Level[0], display.Level[0], 6);
        Assert.Equal(-30, display.Level[0], 6);
    }

    [Fact]
    public void ALongStallDoesntDropTheMeterAtOnce()
    {
        var b = new MeterBallistics();
        b.Advance([-10, -10], 0, 40);
        // A frame five seconds late moves as five frames of 40 ms at most.
        b.Advance([], 5000, 5000);
        Assert.Equal(-14, b.Level[0], 6);
    }

    [Fact]
    public void Zones()
    {
        Assert.Equal(MeterZone.Hot, MeterBallistics.ZoneOf(MeterBallistics.Segments - 1));
        Assert.Equal(MeterZone.Warm, MeterBallistics.ZoneOf(MeterBallistics.Segments - 2));
        Assert.Equal(MeterZone.Cool, MeterBallistics.ZoneOf(0));
    }
}

public sealed class LevelMetersTests
{
    [Fact]
    public void TheMetersMoveWhilePlayingAndSettleAfter()
    {
        var meters = new LevelMeters(new PlayerApi(new FakeBackend(FakeScene.BitPerfect, new ManualTime())));
        long t = 0;
        for (int i = 0; i < 10; i++, t += 16)
        {
            Assert.True(meters.Frame(t, playing: true));
        }
        Assert.True(meters.Ballistics.Level[0] > MeterBallistics.Floor, "the quartet is heard");
        Assert.True(meters.Ballistics.Level[1] > MeterBallistics.Floor);
        bool more = true;
        for (; more && t < 60_000; t += 16)
        {
            more = meters.Frame(t, playing: false);
        }
        Assert.False(more);
        Assert.True(meters.Ballistics.AtRest);
    }
}
