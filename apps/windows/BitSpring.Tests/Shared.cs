using BitSpring.Model;

namespace BitSpring.Tests;

/// <summary>The translations as the app reads them (copied next to the tests from apps/desktop), in the languages the tests use.</summary>
internal static class Texts
{
    public static readonly Dictionaries Dictionaries = Dictionaries.Locate();

    // Named, never the system's: the machine running the tests may speak anything.
    public static readonly Strings English = In("en");
    public static readonly Strings Russian = In("ru");
    public static readonly Strings Arabic = In("ar");

    public static Strings In(string code) => new(UiLocale.OfCode(code)!, Dictionaries);
}

/// <summary>A clock that moves only when told: the stand-in's position runs by it.</summary>
internal sealed class ManualTime : TimeProvider
{
    private long ticks;

    public override long TimestampFrequency => TimeSpan.TicksPerSecond;

    public override long GetTimestamp() => ticks;

    public void Advance(TimeSpan by) => ticks += by.Ticks;
}

/// <summary>The scene's track and status, read from the stand-in as the player reads them.</summary>
internal static class Scenes
{
    public static async Task<(NowPlaying? Now, Status Status)> StateOf(FakeScene scene)
    {
        var api = new PlayerApi(new FakeBackend(scene, new ManualTime()));
        return (await api.NowPlayingAsync(), await api.StatusAsync());
    }
}
