using System.ComponentModel;
using CommunityToolkit.Mvvm.ComponentModel;

namespace BitSpring.Model;

/// <summary>
/// The lower half of the output panel (DevicePicker.svelte): Bit-perfect mode for the picked
/// output (or why it can't be had there), its volume where the core has one to show, DSD over
/// DoP for a DAC that can take it, and the channel check. The
/// volume is read every second while the panel is open (a network player's once: it answers
/// slowly), and a move of the slider goes out once it rests for a moment.
/// </summary>
public sealed partial class OutputPanel : ObservableObject
{
    /// <summary>How often the open panel reads the volume again (the DAC's own buttons may move it).</summary>
    public static readonly TimeSpan VolumeEvery = TimeSpan.FromSeconds(1);

    /// <summary>A slider dragged sends its level once it rests this long.</summary>
    public static readonly TimeSpan VolumeSettle = TimeSpan.FromMilliseconds(120);

    private readonly PlayerStore player;
    private readonly IUiDispatcher ui;
    private CancellationTokenSource? reading;
    private CancellationTokenSource? sending;
    /// <summary>A level picked and not sent yet: a read meanwhile doesn't move the slider back.</summary>
    private int? pending;
    /// <summary>The output that level was picked for: it goes there, even if another is picked before it is sent.</summary>
    private string pendingUid = "";

    public OutputPanel(PlayerStore player, IUiDispatcher ui)
    {
        this.player = player;
        this.ui = ui;
        player.PropertyChanged += OnPlayerChanged;
        Refresh();
    }

    /// <summary>The volume as the core has it; null: none to show (the slider stays out).</summary>
    [ObservableProperty]
    public partial OutputVolume? Volume { get; private set; }

    [ObservableProperty]
    public partial bool VolumeShown { get; private set; }

    [ObservableProperty]
    public partial int VolumeLevel { get; private set; }

    /// <summary>A fixed level (DSD as DoP) can't be moved.</summary>
    [ObservableProperty]
    public partial bool VolumeEnabled { get; private set; }

    /// <summary>Whose volume it is and what it does to the samples; null for a device's own.</summary>
    [ObservableProperty]
    public partial string? VolumeHelp { get; private set; }

    /// <summary>The DoP switch: for a computer's output that can carry DSD as DoP.</summary>
    [ObservableProperty]
    public partial bool DopShown { get; private set; }

    [ObservableProperty]
    public partial bool Dop { get; private set; }

    [ObservableProperty]
    public partial string DopHelp { get; private set; } = "";

    /// <summary>Bit-perfect mode's block: for the output picked, while it is listed (or for none at all, to say why).</summary>
    [ObservableProperty]
    public partial bool BitPerfectShown { get; private set; }

    /// <summary>The mode can be had on the picked output: the switch, else only why not.</summary>
    [ObservableProperty]
    public partial bool BitPerfectPossible { get; private set; }

    /// <summary>The picked output is in the mode.</summary>
    [ObservableProperty]
    public partial bool BitPerfect { get; private set; }

    /// <summary>What the switch does there, or why there is none (<see cref="BitPerfectMode.TextKey"/>).</summary>
    [ObservableProperty]
    public partial string BitPerfectHelp { get; private set; } = "";

    /// <summary>The channel check needs an output.</summary>
    [ObservableProperty]
    public partial bool CanTest { get; private set; }

    private void OnPlayerChanged(object? sender, PropertyChangedEventArgs e)
    {
        if (e.PropertyName is nameof(PlayerStore.Strings) or nameof(PlayerStore.Device) or nameof(PlayerStore.Selected)
            or nameof(PlayerStore.Devices) or nameof(PlayerStore.Dop) or nameof(PlayerStore.Now) or nameof(PlayerStore.BitPerfectModeOn))
        {
            Refresh();
        }
        if (e.PropertyName == nameof(PlayerStore.Selected) && pending is not null)
        {
            // A level still to go out is the last output's: sent to it now, and the slider is
            // the new output's from here on.
            sending?.Cancel();
            sending = null;
            _ = SendVolumeNowAsync();
        }
        if (e.PropertyName == nameof(PlayerStore.Selected) && reading is not null)
        {
            // Another output: its own volume, if it has one.
            Volume = null;
            Refresh();
            StartReading();
        }
    }

    private void Refresh()
    {
        var s = player.Strings;
        var device = player.Device;
        VolumeShown = Volume is not null && device is not null;
        VolumeLevel = pending ?? Volume?.Level ?? 0;
        VolumeEnabled = Volume?.Kind != "fixed";
        VolumeHelp = Volume?.Kind switch
        {
            "software" => s.T("dev.volumeSoftware"),
            // The listener's choice: DSD as it is at full level, or PCM with the volume.
            "fixed" => player.Now?.Signal.DsdOut is not null
                ? s.T("dev.volumeFixedEncoded", ("option", s.T("enh.dsd")), ("panel", s.T("enh.button")))
                : s.T("dev.volumeFixed", ("option", s.T("dev.dop"))),
            _ => null,
        };
        DopShown = device is { Network: false, MaxDop: not null };
        Dop = player.Dop;
        DopHelp = device is { MaxDop: int max } ? s.T("dev.dopHelp", ("device", s.DeviceLabel(device.Name)), ("max", max.ToString(System.Globalization.CultureInfo.InvariantCulture))) : "";
        CanTest = player.Selected.Length > 0;
        // (A network player not found yet has no block: the switch would act on another output.)
        var picked = player.Picked;
        var offer = BitPerfectMode.Offer(picked);
        BitPerfectShown = picked is not null || player.Devices.Count == 0;
        BitPerfectPossible = offer.Possible();
        BitPerfect = player.BitPerfectModeOn;
        BitPerfectHelp = s.T(offer.TextKey());
    }

    /// <summary>The panel opened (the volume is read now and then) or closed.</summary>
    public void SetOpen(bool on)
    {
        reading?.Cancel();
        reading = null;
        if (on)
        {
            StartReading();
        }
    }

    private void StartReading()
    {
        reading?.Cancel();
        reading = new CancellationTokenSource();
        _ = ReadAsync(reading.Token);
    }

    private async Task ReadAsync(CancellationToken token)
    {
        while (!token.IsCancellationRequested)
        {
            await ReadVolumeAsync();
            // A network player is asked once: it answers slowly.
            if (player.Device?.Network != false)
            {
                return;
            }
            try
            {
                await Task.Delay(VolumeEvery, token).ConfigureAwait(false);
            }
            catch (OperationCanceledException)
            {
                return;
            }
            await ui.Resume();
        }
    }

    /// <summary>Reads the picked output's volume now.</summary>
    public async Task ReadVolumeAsync()
    {
        var volume = await player.OutputVolumeAsync();
        if (volume != Volume)
        {
            Volume = volume;
            Refresh();
        }
    }

    /// <summary>The slider moved: the level goes out once it rests.</summary>
    public void PickVolume(int level)
    {
        level = Math.Clamp(level, 0, 100);
        if (level == VolumeLevel && pending is null)
        {
            return;
        }
        pending = level;
        pendingUid = player.Selected;
        VolumeLevel = level;
        sending?.Cancel();
        sending = new CancellationTokenSource();
        _ = SendLaterAsync(sending.Token);
    }

    private async Task SendLaterAsync(CancellationToken token)
    {
        try
        {
            await Task.Delay(VolumeSettle, token).ConfigureAwait(false);
        }
        catch (OperationCanceledException)
        {
            return;
        }
        await ui.Resume();
        if (!token.IsCancellationRequested)
        {
            await SendVolumeNowAsync();
        }
    }

    /// <summary>The level picked goes out now (what the slider does once it rests).</summary>
    public async Task SendVolumeNowAsync()
    {
        if (pending is not int level)
        {
            return;
        }
        pending = null;
        string uid = pendingUid;
        await player.SetOutputVolumeAsync(uid, level);
        // (The volume shown is another output's once another is picked.)
        if (Volume is { } v && uid == player.Selected)
        {
            Volume = v with { Level = level };
        }
        Refresh();
    }

    public void SetDop(bool on) => player.SetDop(on);

    /// <summary>Bit-perfect mode on or off for the picked output (on turns exclusive access on too, on this computer's outputs).</summary>
    public void SetBitPerfect(bool on) => player.SetBitPerfectMode(on);

    /// <summary>Plays the channel check on the picked output.</summary>
    public Task ChannelTestAsync() => player.ChannelTestAsync();
}
