using System.ComponentModel;
using BitSpring.Model;
using CommunityToolkit.WinUI.Controls;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;

namespace BitSpring.App.Controls;

/// <summary>
/// The Enhancers panel over its model (<see cref="EnhancersPanel"/>). The rows of choices and the
/// radio buttons are kept in step with the model here: their items when the words change, their
/// choice when the settings do; a choice the listener makes goes to the model, which sends it.
/// </summary>
public sealed partial class EnhancersView : UserControl
{
    private readonly Session session = Session.Current;
    private readonly List<ChoiceRow> rows;
    private readonly List<RadioButton> filters = [];
    private readonly List<RadioButton> modulators = [];
    /// <summary>The controls are being set from the model: what they report is not the listener's.</summary>
    private bool syncing;

    public EnhancersView()
    {
        InitializeComponent();
        rows =
        [
            new(UpsampleRow, () => Panel.UpsampleChoices, () => Panel.UpsampleIndex, i => Panel.PickUpsample(i), () => Panel.UpsampleShortChoices),
            new(LengthRow, () => Panel.Lengths, () => Panel.LengthIndex, i => Panel.PickLength(i)),
            new(DsdRow, () => Panel.DsdChoices, () => Panel.DsdIndex, i => Panel.PickDsd(i)),
            new(CrossfeedRow, () => Panel.CrossfeedChoices, () => Panel.CrossfeedIndex, i => Panel.PickCrossfeed(i)),
            new(LevelRow, () => Panel.LevelChoices, () => Panel.LevelIndex, i => Panel.PickLevel(i)),
        ];
        foreach (var row in rows)
        {
            row.Resync = Sync;
            row.Control.SelectionChanged += (_, _) => OnRowPicked(row);
            // (The toolkit's control takes its first choice when its template comes: set ours after.)
            row.Control.Loaded += (_, _) => Sync();
        }
        Loaded += (_, _) =>
        {
            Panel.PropertyChanged += OnPanelChanged;
            Store.PropertyChanged += OnStoreChanged;
            Sync();
        };
        Unloaded += (_, _) =>
        {
            Panel.PropertyChanged -= OnPanelChanged;
            Store.PropertyChanged -= OnStoreChanged;
        };
    }

    public PlayerStore Store => session.Store;

    public EnhancersPanel Panel => session.Enhancers;

    /// <summary>"Open the equalizer": the window goes to the Equalizer section.</summary>
    public event Action? OpenEqualizer;

    /// <summary>The most the panel may take, so it fits in the window (it scrolls inside beyond it).</summary>
    public void FitHeight(double height) => Scroller.MaxHeight = Math.Max(200, height);

    /// <summary>For a look at the panel's foot (<c>--scroll=end</c>).</summary>
    public void ScrollToEnd()
    {
        Scroller.UpdateLayout();
        Scroller.ChangeView(null, Scroller.ScrollableHeight, null, disableAnimation: true);
    }

    public void ScrollToStart() => Scroller.ChangeView(null, 0, null, disableAnimation: true);

    private void OnPanelChanged(object? sender, PropertyChangedEventArgs e) => Sync();

    private void OnStoreChanged(object? sender, PropertyChangedEventArgs e)
    {
        if (e.PropertyName is nameof(PlayerStore.Shown) or nameof(PlayerStore.Dsp) or nameof(PlayerStore.EqName))
        {
            SyncTests();
        }
    }

    /// <summary>The blind tests on offer: the long filter's (it plays this track) and the processing's (some is on).</summary>
    private void SyncTests()
    {
        var shown = Store.Shown;
        FilterTestRow.Visibility = Ui.Shown(Abx.CanTestFilter(shown?.Path, shown?.Signal));
        ProcessingTestRow.Visibility = Ui.Shown(Abx.CanTestProcessing(shown?.Path, Store.EqName, Store.Dsp));
    }

    private void OnFilterTest(object sender, RoutedEventArgs e) => AskTest(AbxKind.Filters);

    private void OnProcessingTest(object sender, RoutedEventArgs e) => AskTest(AbxKind.Processing);

    /// <summary>The test of <paramref name="kind"/> on the track on show (the window closes the panel for it).</summary>
    private void AskTest(AbxKind kind)
    {
        if (Store.Shown is { } shown && Abx.IsFile(shown.Path))
        {
            session.AskAbx(new AbxRequest(kind, shown.Path, shown.Title));
        }
    }

    private void Sync()
    {
        syncing = true;
        try
        {
            foreach (var row in rows)
            {
                row.Sync();
            }
            SyncRadios(FilterRadios, filters, Panel.Filters, Panel.FilterIndex, "enh-filter", i => Panel.PickFilter(i));
            SyncRadios(ModulatorRadios, modulators, Panel.Modulators, Panel.ModulatorIndex, "enh-modulator", i => Panel.PickModulator(i));
            SyncTests();
        }
        finally
        {
            syncing = false;
        }
    }

    private void OnRowPicked(ChoiceRow row)
    {
        int index = row.Control.SelectedIndex;
        if (syncing || !row.Control.IsLoaded || index < 0 || index == row.Index())
        {
            return;
        }
        _ = row.Pick(index);
    }

    /// <summary>
    /// The radio buttons of <paramref name="choices"/> in <paramref name="host"/>, each its name with
    /// its line of help under it, the one at <paramref name="chosen"/> checked. Made again only when
    /// the words change.
    /// </summary>
    private void SyncRadios(StackPanel host, List<RadioButton> buttons, IReadOnlyList<Choice> choices, int chosen, string group, Func<int, Task> pick)
    {
        bool same = buttons.Count == choices.Count && buttons.Select(b => (Choice)b.Tag).SequenceEqual(choices);
        if (!same)
        {
            host.Children.Clear();
            buttons.Clear();
            for (int i = 0; i < choices.Count; i++)
            {
                int at = i;
                var button = new RadioButton
                {
                    GroupName = group,
                    Tag = choices[i],
                    Style = (Style)Resources["HelpRadioButton"],
                    Content = RadioContent(choices[i]),
                };
                Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(button, choices[i].Label);
                Microsoft.UI.Xaml.Automation.AutomationProperties.SetHelpText(button, choices[i].Help ?? "");
                button.Checked += (_, _) =>
                {
                    if (!syncing && at != ChosenOf(group))
                    {
                        _ = pick(at);
                    }
                };
                buttons.Add(button);
                host.Children.Add(button);
            }
        }
        for (int i = 0; i < buttons.Count; i++)
        {
            bool on = i == chosen;
            if (buttons[i].IsChecked != on)
            {
                buttons[i].IsChecked = on;
            }
        }
    }

    private int ChosenOf(string group) => group == "enh-filter" ? Panel.FilterIndex : Panel.ModulatorIndex;

    private UIElement RadioContent(Choice choice)
    {
        var panel = new StackPanel { Spacing = 1, Padding = new Thickness(0, 5, 0, 5) };
        panel.Children.Add(new TextBlock
        {
            Text = choice.Label,
            Style = (Style)Resources["RowLabelText"],
        });
        if (choice.Help is { } help)
        {
            panel.Children.Add(new TextBlock { Text = help, Style = (Style)Resources["HelpText"] });
        }
        return panel;
    }

    private void OnCopyMenuOpening(object sender, object e)
    {
        CopyMenu.Items.Clear();
        foreach (var other in Panel.Others)
        {
            var item = new MenuFlyoutItem { Text = other.Name };
            string key = other.Key;
            item.Click += (_, _) => _ = Panel.CopyFrom(key);
            CopyMenu.Items.Add(item);
        }
    }

    private void OnEqualizerClick(object sender, RoutedEventArgs e) => OpenEqualizer?.Invoke();

    private void OnLevellingClick(object sender, RoutedEventArgs e)
    {
        if (sender is FrameworkElement { Tag: LevellingLine line })
        {
            _ = Panel.Act(line.Action);
        }
    }

    private void OnWriteTagsClick(object sender, RoutedEventArgs e) => _ = Panel.ConfirmTags();

    private void OnCancelTagsClick(object sender, RoutedEventArgs e) => Panel.CancelTags();

    private void OnPeakToggled(object sender, RoutedEventArgs e)
    {
        if (PeakSwitch.IsOn != Panel.PeakHeadroom)
        {
            _ = Panel.SetPeakHeadroom(PeakSwitch.IsOn);
        }
    }

    /// <summary>Bit-perfect mode off for this output: its processing comes back.</summary>
    private void OnBitPerfectOff(object sender, RoutedEventArgs e) => Panel.TurnBitPerfectOff();

    private void OnHeadroomToggled(object sender, RoutedEventArgs e)
    {
        if (HeadroomSwitch.IsOn != Panel.Headroom)
        {
            _ = Panel.SetHeadroom(HeadroomSwitch.IsOn);
        }
    }

    private void OnRestoreToggled(object sender, RoutedEventArgs e)
    {
        if (RestoreSwitch.IsOn != Panel.RestoreHighs)
        {
            _ = Panel.SetRestoreHighs(RestoreSwitch.IsOn);
        }
    }
}

/// <summary>
/// A row of choices (the toolkit's Segmented) kept in step with the model: its words, its choice,
/// and what a pick does. A row with a short form of its words takes it when the long ones don't
/// fit side by side (in some languages "to 192 kHz" is long).
/// </summary>
internal sealed class ChoiceRow(Segmented control, Func<IReadOnlyList<string>> items, Func<int> index, Func<int, Task> pick, Func<IReadOnlyList<string>>? @short = null)
{
    /// <summary>The long words, last set: the row tries them again when they change.</summary>
    private IReadOnlyList<string> tried = [];
    private bool useShort;

    public Segmented Control => control;

    public Func<int> Index => index;

    public Func<int, Task> Pick => pick;

    /// <summary>Syncs the whole panel, the listener's picks held off meanwhile (the view's own).</summary>
    public Action? Resync { get; set; }

    /// <summary>Sets the words when they changed and the choice, once the control is up (see <see cref="EnhancersView"/>).</summary>
    public void Sync()
    {
        if (!Control.IsLoaded)
        {
            return;
        }
        var full = items();
        if (!tried.SequenceEqual(full))
        {
            tried = full;
            useShort = false;
            if (@short is not null)
            {
                Control.LayoutUpdated += CheckFit;
            }
        }
        var words = useShort && @short is not null ? @short() : full;
        if (Control.ItemsSource is not IReadOnlyList<string> shown || !shown.SequenceEqual(words))
        {
            Control.ItemsSource = words.ToList();
        }
        int chosen = Index();
        if (Control.SelectedIndex != chosen)
        {
            Control.SelectedIndex = chosen;
        }
    }

    /// <summary>
    /// Once laid out: segments wider together than the room the row has (the toolkit's control
    /// makes each as wide as the widest, and runs past the edge) turn the row to the short words.
    /// </summary>
    private void CheckFit(object? sender, object e)
    {
        var segments = Enumerable.Range(0, Control.Items.Count)
            .Select(i => Control.ContainerFromIndex(i) as FrameworkElement)
            .ToList();
        if (segments.Count == 0 || segments.Any(s => s is null || s.ActualWidth <= 0) || Control.Parent is not FrameworkElement { ActualWidth: > 0 } host)
        {
            return;
        }
        Control.LayoutUpdated -= CheckFit;
        double room = host.ActualWidth - Control.Margin.Left - Control.Margin.Right;
        if (segments.Sum(s => s!.ActualWidth) > room + 0.5)
        {
            useShort = true;
            if (Resync is { } resync)
            {
                resync();
            }
            else
            {
                Sync();
            }
        }
    }
}
