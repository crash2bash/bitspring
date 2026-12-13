using System.Text.Json.Nodes;
using BitSpring.Model;

namespace BitSpring.Tests;

// Bit-perfect mode, per output (Android's BitPerfectModeTest.kt): where it is offered, what the
// switch keeps and sends, exclusive access with it, and what the panels show. Over the stand-in,
// which answers at once; nothing sounds.

public sealed class BitPerfectModeTests
{
    private sealed class Player
    {
        public readonly FakeBackend Core = new(FakeScene.Processing, new ManualTime());
        public readonly SlowCore Slow;
        public readonly UiSettings Settings;
        public readonly PlayerStore Store;
        public readonly EnhancersPanel Enhancers;
        public readonly OutputPanel Output;

        public Player(Action<JsonObject>? settings = null)
        {
            Slow = new SlowCore(Core);
            var values = Core.UiSettingsValues();
            settings?.Invoke(values);
            Settings = new UiSettings(values);
            Store = new PlayerStore(new PlayerApi(Slow), Settings, Texts.English, InlineDispatcher.Instance);
            Store.AdoptQueue(Core.SampleQueue, Core.StartIndex);
            Store.RememberDurations(Core.SampleDurations);
            Enhancers = new EnhancersPanel(Store, InlineDispatcher.Instance);
            Output = new OutputPanel(Store, InlineDispatcher.Instance);
        }

        public static async Task<Player> Loaded(Action<JsonObject>? settings = null)
        {
            var p = new Player(settings);
            await p.Store.LoadAsync();
            p.Core.Asked.Clear();
            return p;
        }

        public IEnumerable<string> Sent(string command) => Core.Asked.Where(a => a.Command == command).Select(a => a.Args);

        public IReadOnlyList<string> Saved => Settings.StringList("bitPerfectOutputs");
    }

    private static Device Output(string transport, bool network = false) =>
        new() { Uid = "x", Key = "x", Name = "X", Transport = transport, Network = network };

    [Fact]
    public void OfferedWhereTheSignalCanGoUntouched()
    {
        // This computer's outputs: through exclusive access (WASAPI), as the core can.
        foreach (string transport in new[] { "Usb", "BuiltIn", "Hdmi", "Other", "" })
        {
            Assert.Equal(BitPerfectOffer.Exclusive, BitPerfectMode.Offer(Output(transport)));
        }
        Assert.Equal(BitPerfectOffer.Network, BitPerfectMode.Offer(Output("Network", network: true)));
        Assert.Equal(BitPerfectOffer.Bluetooth, BitPerfectMode.Offer(Output("Bluetooth")));
        Assert.Equal(BitPerfectOffer.Virtual, BitPerfectMode.Offer(Output("Virtual")));
        Assert.Equal(BitPerfectOffer.Virtual, BitPerfectMode.Offer(Output("Aggregate")));
        Assert.Equal(BitPerfectOffer.None, BitPerfectMode.Offer(null));

        Assert.True(BitPerfectOffer.Exclusive.Possible());
        Assert.True(BitPerfectOffer.Network.Possible());
        Assert.False(BitPerfectOffer.Bluetooth.Possible());
        Assert.False(BitPerfectOffer.Virtual.Possible());
        Assert.False(BitPerfectOffer.None.Possible());

        Assert.Equal("bp.help.exclusive", BitPerfectOffer.Exclusive.TextKey());
        Assert.Equal("bp.help.network", BitPerfectOffer.Network.TextKey());
        Assert.Equal("bp.no.bluetooth", BitPerfectOffer.Bluetooth.TextKey());
        Assert.Equal("bp.no.virtual", BitPerfectOffer.Virtual.TextKey());
        Assert.Equal("bp.no.none", BitPerfectOffer.None.TextKey());
        // Every one worded.
        foreach (var offer in Enum.GetValues<BitPerfectOffer>())
        {
            Assert.NotEqual(offer.TextKey(), Texts.English.T(offer.TextKey()));
        }
    }

    [Fact]
    public void ThisComputersOutputsStayInTheModeOnlyWithExclusiveAccess()
    {
        static bool IsNetwork(string key) => key.StartsWith("upnp:", StringComparison.Ordinal);
        IReadOnlyList<string> saved = [FakeBackend.Q7, FakeBackend.LivingRoom];
        Assert.Equal(saved, BitPerfectMode.KeptWith(saved, exclusive: true, IsNetwork));
        Assert.Equal([FakeBackend.LivingRoom], BitPerfectMode.KeptWith(saved, exclusive: false, IsNetwork));
    }

    [Fact]
    public async Task TheStartSendsTheModeBeforeAnyTrackStarts()
    {
        var p = new Player(v => v["bitPerfectOutputs"] = new JsonArray(FakeBackend.Q7));
        p.Slow.Held.Add("set_bit_perfect_outputs");
        await p.Store.LoadAsync();
        Assert.Equal(1, p.Slow.Waiting);
        var play = p.Store.PlayIndexAsync(1);
        // The track waits for the core to have the mode.
        Assert.False(play.IsCompleted);
        Assert.Empty(p.Sent("play_file"));
        await p.Slow.ReleaseAsync();
        await play;
        var asked = p.Core.Asked.Select(a => a.Command).ToList();
        Assert.True(asked.IndexOf("set_bit_perfect_outputs") < asked.IndexOf("play_file"));
        Assert.Equal([FakeBackend.Q7], JsonNode.Parse(p.Sent("set_bit_perfect_outputs").Single())!["keys"]!.AsArray().Select(k => (string?)k));
        Assert.Equal([FakeBackend.Q7], p.Core.BitPerfectOutputs);
    }

    [Fact]
    public async Task OnItPassesTheProcessingByAndTurnsExclusiveAccessOn()
    {
        var p = await Player.Loaded(v => v["exclusive"] = false);
        Assert.False(p.Store.Exclusive);
        Assert.True(p.Output.BitPerfectShown);
        Assert.True(p.Output.BitPerfectPossible);
        Assert.False(p.Output.BitPerfect);
        Assert.Equal(Texts.English.T("bp.help.exclusive"), p.Output.BitPerfectHelp);
        Assert.False(p.Enhancers.Bypassed);

        p.Output.SetBitPerfect(true);
        Assert.Equal([FakeBackend.Q7], p.Saved);
        Assert.Equal([FakeBackend.Q7], p.Core.BitPerfectOutputs);
        Assert.True(p.Store.Exclusive);
        Assert.True(p.Store.BitPerfectModeOn);
        Assert.True(p.Output.BitPerfect);
        Assert.False(p.Store.OffersBitPerfectMode);

        // The Enhancers: only that it is on, and what comes back when it is off.
        Assert.True(p.Enhancers.Bypassed);
        Assert.False(p.Enhancers.HasOthers);
        Assert.StartsWith(Texts.English.T("bp.bypassedNothing"), p.Enhancers.BypassedHelp);
        Assert.Equal("off", p.Store.EnhancersSummary.ToLowerInvariant());

        p.Enhancers.TurnBitPerfectOff();
        Assert.Empty(p.Saved);
        Assert.Empty(p.Core.BitPerfectOutputs);
        Assert.False(p.Enhancers.Bypassed);
        // (Exclusive access stays as it was turned on.)
        Assert.True(p.Store.Exclusive);
    }

    [Fact]
    public async Task TheSignalIsTheCoresAfterTheRestart()
    {
        var p = await Player.Loaded();
        await p.Store.PlayIndexAsync(1);
        Assert.NotEqual(SignalState.BitPerfect, p.Store.SignalState);
        Assert.True(p.Store.OffersBitPerfectMode);

        p.Store.SetBitPerfectMode(true);
        Assert.Contains(p.Sent("set_bit_perfect_outputs"), a => JsonNode.Parse(a)!["restart"]?.GetValue<bool>() != false);
        Assert.Equal(SignalState.BitPerfect, p.Store.SignalState);
        Assert.False(p.Store.OffersBitPerfectMode);
    }

    [Fact]
    public async Task ExclusiveAccessOffTakesThisComputersOutputsOut()
    {
        var p = await Player.Loaded(v => v["bitPerfectOutputs"] = new JsonArray(FakeBackend.Q7, FakeBackend.LivingRoom));
        Assert.True(p.Store.BitPerfectModeOn);
        p.Store.PickExclusive(false);
        Assert.Equal([FakeBackend.LivingRoom], p.Saved);
        Assert.Equal([FakeBackend.LivingRoom], p.Core.BitPerfectOutputs);
        Assert.False(p.Store.BitPerfectModeOn);
    }

    [Fact]
    public async Task ExclusiveAccessOffWhilePlayingRestartsTheTrackOnce()
    {
        var p = await Player.Loaded(v => v["bitPerfectOutputs"] = new JsonArray(FakeBackend.Q7));
        await p.Store.PlayIndexAsync(1);
        Assert.Equal(SignalState.BitPerfect, p.Store.SignalState);
        p.Core.Asked.Clear();
        p.Slow.Held.Add("set_bit_perfect_outputs");
        p.Store.PickExclusive(false);
        // The setting is kept at once; the switch to shared access waits for the core to have the mode off.
        Assert.False(p.Settings.Bool("exclusive", true));
        Assert.Empty(p.Sent("play_file"));
        await p.Slow.ReleaseAsync();
        Assert.False(JsonNode.Parse(p.Sent("set_bit_perfect_outputs").Single())!["restart"]!.GetValue<bool>());
        Assert.Single(p.Sent("play_file"));
        Assert.Empty(p.Core.BitPerfectOutputs);
        Assert.False(p.Store.BitPerfectModeOn);
    }

    [Fact]
    public async Task WithoutExclusiveAccessAtTheStartOnlyNetworkPlayersAreKept()
    {
        var p = await Player.Loaded(v =>
        {
            v["exclusive"] = false;
            v["bitPerfectOutputs"] = new JsonArray(FakeBackend.Q7, FakeBackend.LivingRoom);
        });
        Assert.Equal([FakeBackend.LivingRoom], p.Store.BitPerfectOutputs);
        Assert.Equal([FakeBackend.LivingRoom], p.Saved);
        Assert.False(p.Store.BitPerfectModeOn);
    }

    [Fact]
    public async Task NotOverBluetooth()
    {
        var p = await Player.Loaded();
        p.Store.PickDevice(FakeBackend.Headphones);
        p.Core.Asked.Clear();
        Assert.True(p.Output.BitPerfectShown);
        Assert.False(p.Output.BitPerfectPossible);
        Assert.Equal(Texts.English.T("bp.no.bluetooth"), p.Output.BitPerfectHelp);
        Assert.False(p.Store.OffersBitPerfectMode);
        p.Store.SetBitPerfectMode(true);
        Assert.Empty(p.Sent("set_bit_perfect_outputs"));
        Assert.Empty(p.Saved);
    }

    [Fact]
    public void WhatTheBannerSaysIsKept()
    {
        var s = Texts.English;
        Assert.Equal(s.T("bp.bypassedNothing"), BitPerfectMode.BypassedHelp(s, DspSettings.Defaults with { Headroom = false }, null));
        string kept = BitPerfectMode.BypassedHelp(s, DspSettings.Defaults with { Headroom = false }, "HD 600");
        Assert.StartsWith("Nothing is processed here while it is on. Kept for when it is off: ", kept);
    }
}
