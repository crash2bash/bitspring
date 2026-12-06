using System.Text;
using System.Text.Json.Nodes;
using BitSpring.Core;
using BitSpring.Model;

namespace BitSpring.Tests;

// The equalizer's saves while the core is slow to answer: what waits behind a save on its way,
// for which preset, and what the draft shows meanwhile (the stand-in core with some answers
// held back). Nothing here sounds: the stand-in plays nothing.

public sealed class EqSavesTests
{
    private static readonly Strings En = Texts.English;

    /// <summary>The stand-in core, whose answers to some commands wait until let go (in the order asked); the core does them then.</summary>
    private sealed class SlowCore(FakeBackend core) : IBackend
    {
        private readonly Queue<(string Command, string? Args, TaskCompletionSource<byte[]> Answer)> waiting = new();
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
            waiting.Enqueue((command, argsJson, answer));
            if (DoneWhenAsked)
            {
                done[answer] = core.InvokeAsync(command, argsJson);
            }
            return answer.Task;
        }

        /// <summary>The first held command done by the core and answered.</summary>
        public async Task ReleaseAsync()
        {
            var (command, args, answer) = waiting.Dequeue();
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

    private sealed record Scene(EqStore Eq, PlayerStore Player, FakeBackend Core, SlowCore Slow);

    private static async Task<Scene> Open(bool noOutputs = false)
    {
        var core = new FakeBackend(FakeScene.BitPerfect, new ManualTime());
        core.PlayEqOnQ7();
        var slow = new SlowCore(core) { NoOutputs = noOutputs };
        var player = new PlayerStore(new PlayerApi(slow), new UiSettings(noOutputs ? new JsonObject() : core.UiSettingsValues()), En, InlineDispatcher.Instance);
        player.AdoptQueue(core.SampleQueue, core.StartIndex);
        await player.LoadAsync();
        var eq = new EqStore(new PlayerApi(slow), player, InlineDispatcher.Instance);
        await eq.OpenAsync();
        core.Asked.Clear();
        return new Scene(eq, player, core, slow);
    }

    private static EqPreset? Kept(FakeBackend core, string id) => core.Eq.State.Preset(id)?.Preset;

    private static List<JsonNode> Saves(FakeBackend core) =>
        [.. core.Asked.Where(a => a.Command == "eq_save").Select(a => JsonNode.Parse(a.Args)!)];

    [Fact]
    public async Task AFieldTypedInGoesToTheBandAndPresetItWasFor()
    {
        var (eq, player, core, _) = await Open();
        eq.SelectedBand = 5;
        string? of = eq.DraftOf;
        double band2 = eq.Draft!.Bands[2].Freq;
        // The click that leaves the field chooses band 2 first: band 5 gets what was typed.
        eq.SelectedBand = 2;
        eq.PatchBandOf(of, 5, b => b with { Freq = 2000 });
        await eq.SettledAsync();
        Assert.Equal(2000, Kept(core, "eq1")?.Bands[5].Freq);
        Assert.Equal(band2, Kept(core, "eq1")?.Bands[2].Freq);
        // Another output's preset is shown since: nothing changes, there or here.
        player.PickDevice(FakeBackend.Speakers);
        await eq.ChooseAsync("eq3");
        var late = Kept(core, "eq3");
        eq.PatchBandOf(of, 0, b => b with { Freq = 5000 });
        eq.PatchOf(of, p => p with { Preamp = -9 });
        await eq.SettledAsync();
        Assert.Equal(late, Kept(core, "eq3"));
        Assert.Equal(2000, Kept(core, "eq1")?.Bands[5].Freq);
    }

    [Fact]
    public async Task EachPresetKeepsItsLastSaveWhileOneIsOnItsWay()
    {
        var (eq, player, core, slow) = await Open();
        slow.Held.Add("eq_save");
        eq.PatchBand(0, b => b with { Gain = 1 });
        eq.PatchBand(0, b => b with { Gain = 2 });
        // Another preset now, its own edit: preset 1's last save still goes.
        player.PickDevice(FakeBackend.Speakers);
        await eq.ChooseAsync("eq3");
        Assert.Equal("eq3", eq.DraftOf);
        eq.PatchBand(0, b => b with { Gain = 3 });
        await slow.ReleaseAllAsync();
        await eq.SettledAsync();
        var saves = Saves(core);
        Assert.Equal(["eq1", "eq1", "eq3"], saves.Select(s => (string?)s["id"]));
        Assert.All(saves, s => Assert.True((bool?)s["persist"]));
        Assert.Equal(2, Kept(core, "eq1")?.Bands[0].Gain);
        Assert.Equal(3, Kept(core, "eq3")?.Bands[0].Gain);
    }

    [Fact]
    public async Task AnAnswerOlderThanTheDraftsSaveDoesntPutTheDraftBack()
    {
        var (eq, _, core, slow) = await Open();
        slow.Held.Add("eq_save");
        eq.PatchBand(4, b => b with { Gain = 5 });
        // Compare answers first, with the preset as it was before that save.
        await eq.ToggleCompareAsync();
        Assert.True(eq.Bypass);
        Assert.Equal(5, eq.Draft?.Bands[4].Gain);
        await slow.ReleaseAllAsync();
        await eq.SettledAsync();
        Assert.Equal(5, eq.Draft?.Bands[4].Gain);
        Assert.Equal(5, Kept(core, "eq1")?.Bands[4].Gain);
        // Once answered, the draft follows the core again (another screen renamed it).
        core.Eq.Update("eq1", Kept(core, "eq1")! with { Name = "Den" });
        await eq.ToggleCompareAsync();
        Assert.Equal("Den", eq.Draft?.Name);
        Assert.Equal(5, eq.Draft?.Bands[4].Gain);
        Assert.True(eq.CanUndo);
    }

    [Fact]
    public async Task ADeletedPresetsWaitingSaveIsDropped()
    {
        var (eq, _, core, slow) = await Open();
        slow.Held.Add("eq_save");
        slow.DoneWhenAsked = true;
        eq.PatchBand(0, b => b with { Gain = 1 });
        eq.PatchBand(0, b => b with { Gain = 2 });
        await eq.RemoveAsync();
        await eq.RemoveAsync();
        Assert.Null(core.Eq.State.Preset("eq1"));
        await slow.ReleaseAllAsync();
        await eq.SettledAsync();
        // The save on its way was done before the delete; the one waiting is never sent (the
        // core would have made the preset again).
        Assert.Single(Saves(core));
        Assert.Null(core.Eq.State.Preset("eq1"));
        Assert.Equal(2, core.Eq.State.Presets.Count);
    }

    [Fact]
    public async Task AnotherOutputMidDragWritesTheDragAsHeardAndEndsIt()
    {
        var (eq, player, core, _) = await Open();
        eq.DragBand(5, 1200, 4, final: false);
        await eq.SettledAsync();
        Assert.Equal(0, core.Eq.Writes);
        player.PickDevice(FakeBackend.Speakers);
        await eq.ChooseAsync("eq3");
        await eq.SettledAsync();
        Assert.Equal(1200, Kept(core, "eq1")?.Bands[5].Freq);
        Assert.True((bool?)Saves(core).Last(s => (string?)s["id"] == "eq1")["persist"]);
        // The button let go now: nothing of that drag goes to this preset.
        var late = Kept(core, "eq3");
        int saves = Saves(core).Count;
        eq.Commit();
        await eq.SettledAsync();
        Assert.Equal(saves, Saves(core).Count);
        Assert.Equal(late, Kept(core, "eq3"));
        Assert.False(eq.CanUndo);
    }

    [Fact]
    public async Task AQuitSendsWhatWaitsWithoutTheUiThread()
    {
        var (eq, _, core, slow) = await Open();
        slow.Held.Add("eq_save");
        eq.PatchBand(0, b => b with { Gain = 1 });
        eq.PatchBand(0, b => b with { Gain = 2 });
        eq.DragBand(6, 3000, 1, final: false);
        var quit = eq.FlushForQuitAsync();
        Assert.False(quit.IsCompleted);
        // The save on its way is answered (off the UI thread); the one waiting follows, written.
        slow.Held.Clear();
        await slow.ReleaseAsync();
        await quit.WaitAsync(TimeSpan.FromSeconds(2), TestContext.Current.CancellationToken);
        var saves = Saves(core);
        Assert.Equal(2, saves.Count);
        Assert.True((bool?)saves[1]["persist"]);
        Assert.Equal(2, Kept(core, "eq1")?.Bands[0].Gain);
        Assert.Equal(3000, Kept(core, "eq1")?.Bands[6].Freq);
        // Nothing left to send.
        Assert.True(eq.FlushForQuitAsync().IsCompleted);
    }

    [Fact]
    public async Task WithNoOutputAPresetPickedIsStillChosen()
    {
        var (eq, player, core, _) = await Open(noOutputs: true);
        Assert.Equal("", player.Selected);
        await eq.ChooseAsync("eq3");
        var sent = JsonNode.Parse(core.Asked.Single(a => a.Command == "eq_bind_device").Args)!;
        Assert.Equal("", (string?)sent["deviceUid"]);
        Assert.Equal("eq3", eq.EditId);
        Assert.Equal("Late night", eq.Draft?.Name);
    }

    [Fact]
    public async Task ABalanceBeyondTheSliderIsKeptUntilMoved()
    {
        // (An imported ±10 dB: the slider shows its end, the preset keeps the value.)
        var (eq, _, core, _) = await Open();
        eq.Patch(p => p with { Balance = 10 });
        await eq.SettledAsync();
        int saves = Saves(core).Count;
        eq.Commit();
        await eq.SettledAsync();
        Assert.Equal(saves, Saves(core).Count);
        Assert.Equal(10, Kept(core, "eq1")?.Balance);
    }
}
