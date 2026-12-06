using System.Text;
using BitSpring.Core;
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

/// <summary>The stand-in core, whose answers to some commands wait until let go (in the order asked); the core does them then.</summary>
internal sealed class SlowCore(FakeBackend core) : IBackend
{
    private readonly List<(string Command, string? Args, TaskCompletionSource<byte[]> Answer)> waiting = [];
    private readonly Dictionary<TaskCompletionSource<byte[]>, Task<byte[]>> done = [];

    public HashSet<string> Held { get; } = [];

    /// <summary>The core does a held command when asked (only its answer waits); else when let go.</summary>
    public bool DoneWhenAsked { get; set; }

    /// <summary>No output at all (a computer without any).</summary>
    public bool NoOutputs { get; set; }

    public int Waiting => waiting.Count;

    public Task<byte[]> InvokeAsync(string command, string? argsJson = null)
    {
        if (NoOutputs && command == "list_devices")
        {
            return Task.FromResult(Encoding.UTF8.GetBytes("[]"));
        }
        if (!Held.Contains(command))
        {
            return core.InvokeAsync(command, argsJson);
        }
        var answer = new TaskCompletionSource<byte[]>();
        waiting.Add((command, argsJson, answer));
        // (As the core does: what a start is numbered, or a stop took, counts from its arrival.)
        core.Arrived(command, argsJson);
        if (DoneWhenAsked)
        {
            done[answer] = core.InvokeAsync(command, argsJson);
        }
        return answer.Task;
    }

    /// <summary>The first held command (else the <paramref name="at"/>th) done by the core and answered.</summary>
    public async Task ReleaseAsync(int at = 0)
    {
        var (command, args, answer) = waiting[at];
        waiting.RemoveAt(at);
        try
        {
            var did = done.Remove(answer, out var already) ? already : core.InvokeAsync(command, args);
            answer.SetResult(await did);
        }
        catch (Exception e)
        {
            answer.SetException(e);
        }
    }

    public async Task ReleaseAllAsync()
    {
        while (waiting.Count > 0)
        {
            await ReleaseAsync();
        }
    }

    public IDisposable Subscribe(Action<CoreEvent> onEvent) => core.Subscribe(onEvent);
}
