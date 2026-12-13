using BitSpring.Model;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;

namespace BitSpring.App.Controls;

/// <summary>The output panel over the store and its model (<see cref="OutputPanel"/>).</summary>
public sealed partial class OutputView : UserControl
{
    private readonly Session session = Session.Current;

    public OutputView()
    {
        InitializeComponent();
    }

    public PlayerStore Store => session.Store;

    public OutputPanel Output => session.Output;

    /// <summary>An output was picked, or the channel check started: the panel closes (as the web page's does).</summary>
    public event Action? Done;

    /// <summary>The most the panel may take, so it fits in the window (it scrolls inside beyond it).</summary>
    public void FitHeight(double height) => Scroller.MaxHeight = Math.Max(200, height);

    private void OnOutputClick(object sender, ItemClickEventArgs e)
    {
        if (e.ClickedItem is OutputRow row)
        {
            Store.PickDevice(row.Uid);
            Done?.Invoke();
        }
    }

    private void OnExclusiveToggled(object sender, RoutedEventArgs e) => Store.PickExclusive(ExclusiveSwitch.IsOn);

    /// <summary>Bit-perfect mode on or off for the output played on (on, for one of this computer's: exclusive access too).</summary>
    private void OnBitPerfectToggled(object sender, RoutedEventArgs e)
    {
        if (BitPerfectSwitch.IsOn != Output.BitPerfect)
        {
            Output.SetBitPerfect(BitPerfectSwitch.IsOn);
        }
    }

    private void OnDopToggled(object sender, RoutedEventArgs e)
    {
        if (DopSwitch.IsOn != Output.Dop)
        {
            Output.SetDop(DopSwitch.IsOn);
        }
    }

    private void OnVolumeChanged(object sender, RangeBaseValueChangedEventArgs e) => Output.PickVolume((int)Math.Round(e.NewValue));

    /// <summary>The channel check sounds: it starts only on the listener's own press, and the panel closes for it.</summary>
    private void OnTestClick(object sender, RoutedEventArgs e)
    {
        Done?.Invoke();
        _ = Output.ChannelTestAsync();
    }
}
