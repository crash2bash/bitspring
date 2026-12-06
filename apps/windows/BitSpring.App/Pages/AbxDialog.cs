using System.ComponentModel;
using BitSpring.Model;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Windows.System;

namespace BitSpring.App.Pages;

/// <summary>
/// The blind test (AbxDialog.svelte; the mock's #abx): what A and B are, then while the two are
/// prepared a wait, then the test: three keys to listen (A, B and the unknown X), "X is A" and
/// "X is B", the trial with dots that show how far it is and never whether an answer was right,
/// the trial count before the first answer, and the notes on what was done to make the two
/// comparable; with the last answer, the score, the chance of guessing as well, each trial's X
/// and "Test again". Keys as the web's: A, B, X listen, 1 and 2 answer, Space pauses, Escape
/// closes. The test itself is the <see cref="AbxStore"/>'s; closing the dialog ends it.
/// </summary>
public sealed partial class AbxDialog : BrandDialog
{
    private readonly AbxRequest request;
    private readonly AbxStore abx;
    private readonly TextBlock bSide = new() { FontSize = 13.5, TextWrapping = TextWrapping.WrapWholeWords, VerticalAlignment = VerticalAlignment.Center };
    private readonly TextBlock state = new() { FontSize = 13.5, TextWrapping = TextWrapping.WrapWholeWords };
    private readonly ProgressBar wait = new() { IsIndeterminate = true };
    private readonly StackPanel test = new() { Spacing = 12 };
    private readonly Grid listen = new() { ColumnSpacing = 10 };
    private readonly List<(AbxWhich Which, Button Key, TextBlock Small)> keys = [];
    private readonly Grid answers = new() { ColumnSpacing = 10 };
    private readonly Button isA = new();
    private readonly Button isB = new();
    private readonly TextBlock trial = new() { FontSize = 13, VerticalAlignment = VerticalAlignment.Center };
    private readonly StackPanel pips = new() { Orientation = Orientation.Horizontal, Spacing = 5, VerticalAlignment = VerticalAlignment.Center };
    private readonly StackPanel count = new() { Orientation = Orientation.Horizontal, Spacing = 4 };
    private readonly StackPanel countRow = new() { Orientation = Orientation.Horizontal, Spacing = 10 };
    private readonly TextBlock how = new() { FontSize = 13, TextWrapping = TextWrapping.WrapWholeWords, LineHeight = 19 };
    private readonly StackPanel result = new() { Spacing = 6 };
    private readonly StackPanel notes = new() { Spacing = 4 };
    private readonly Button pause = new() { Width = 32, Height = 32, Padding = new Thickness(0) };
    private readonly TextBlock at = new() { FontSize = 12.5, VerticalAlignment = VerticalAlignment.Center };
    private readonly TextBlock length = new() { FontSize = 12.5, VerticalAlignment = VerticalAlignment.Center };
    private readonly Slider seek = new() { Minimum = 0, StepFrequency = 0.1, VerticalAlignment = VerticalAlignment.Center };
    private readonly DispatcherTimer clock = new() { Interval = TimeSpan.FromMilliseconds(250) };
    private bool seeking;

    public AbxDialog(Session session, AbxRequest request)
        : base(session, session.Store.Strings.T("abx.title"), 600)
    {
        this.request = request;
        abx = session.Abx;
        var s = S;
        var body = new StackPanel { Spacing = 14 };
        Subtitle(request.Title);
        body.Children.Add(Sides(s));
        state.Style = StyleOf("MistText");
        body.Children.Add(state);
        body.Children.Add(wait);
        MakeTest(s);
        body.Children.Add(test);
        Content = new ScrollViewer { Content = body, Padding = new Thickness(0, 0, 4, 0) };
        CloseButtonText = s.T("q.close");
        DefaultButton = ContentDialogButton.None;
        PreviewKeyDown += OnKey;
        Opened += OnOpened;
        Closed += (_, _) => Forget();
        clock.Tick += (_, _) => ShowPosition();
        abx.PropertyChanged += OnAbxChanged;
        Show();
    }

    /// <summary>The dialog is done with (closed, or it never could show): it no longer follows the test.</summary>
    public void Forget()
    {
        clock.Stop();
        abx.PropertyChanged -= OnAbxChanged;
    }

    private async void OnOpened(ContentDialog sender, ContentDialogOpenedEventArgs args)
    {
        clock.Start();
        if (!abx.IsOpen)
        {
            await abx.StartAsync(request);
        }
        if (Session.Rust is null && Session.Options.OpenAbx)
        {
            await DesignStateAsync();
        }
    }

    /// <summary>The stand-in's test at the mock's moment (trial 5 of 16, X playing), or answered through (<c>--open=abx:result</c>). Never on the real core.</summary>
    private async Task DesignStateAsync()
    {
        if (Session.Rust is not null || Session.Backend is not FakeBackend fake)
        {
            return;
        }
        bool through = Session.Options.Open == "abx:result";
        int answers = through ? abx.View.Total : 4;
        var rng = new Random(7);
        for (int i = 0; i < answers && abx.View.Result is null; i++)
        {
            // (Mostly right: a listener who hears it, now and then not.)
            bool right = rng.NextDouble() < 0.8;
            await abx.AnswerAsync(fake.AbxXIsA is bool x && right ? x : !(fake.AbxXIsA ?? true));
        }
        await abx.ListenAsync(AbxWhich.X);
    }

    private void OnAbxChanged(object? sender, PropertyChangedEventArgs e)
    {
        if (e.PropertyName is nameof(AbxStore.View) or nameof(AbxStore.Duration) or nameof(AbxStore.Request))
        {
            Show();
        }
        else if (e.PropertyName == nameof(AbxStore.Position))
        {
            ShowPosition();
        }
    }

    // MARK: Made once

    /// <summary>A and B: what each is.</summary>
    private Grid Sides(Strings s)
    {
        var grid = new Grid { ColumnSpacing = 14, RowSpacing = 6 };
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(22) });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        grid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        grid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        string aText = request.Kind switch
        {
            AbxKind.Files => request.AName ?? "",
            AbxKind.Filters => s.T("abx.filter", ("filter", s.AbxFilterName(null))),
            _ => s.T("abx.asIs"),
        };
        Letter(grid, "A", 0);
        Letter(grid, "B", 1);
        var a = new TextBlock { Text = aText, FontSize = 13.5, Style = StyleOf("MistText"), TextWrapping = TextWrapping.WrapWholeWords, VerticalAlignment = VerticalAlignment.Center };
        Grid.SetColumn(a, 1);
        grid.Children.Add(a);
        var b = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        if (request.Kind == AbxKind.Processing)
        {
            // B is the processing: its colour's dot.
            b.Children.Add(new Microsoft.UI.Xaml.Shapes.Ellipse { Width = 7, Height = 7, Fill = (Brush)Application.Current.Resources["VioletBrush"], VerticalAlignment = VerticalAlignment.Center });
        }
        bSide.Style = StyleOf("MistText");
        b.Children.Add(bSide);
        Grid.SetColumn(b, 1);
        Grid.SetRow(b, 1);
        grid.Children.Add(b);
        return grid;

        void Letter(Grid g, string text, int row)
        {
            var letter = new TextBlock { Text = text, FontFamily = Font("CondensedSemiBold"), FontSize = 17, VerticalAlignment = VerticalAlignment.Center };
            AutomationProperties.SetAccessibilityView(letter, Microsoft.UI.Xaml.Automation.Peers.AccessibilityView.Raw);
            Grid.SetRow(letter, row);
            g.Children.Add(letter);
        }
    }

    private void MakeTest(Strings s)
    {
        // The three keys: A, B and the unknown X.
        AbxWhich[] order = [AbxWhich.A, AbxWhich.B, AbxWhich.X];
        AutomationProperties.SetName(listen, s.T("abx.listenTo"));
        for (int i = 0; i < order.Length; i++)
        {
            var which = order[i];
            listen.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            var small = new TextBlock { FontSize = 12.5, HorizontalAlignment = HorizontalAlignment.Center };
            var face = new StackPanel { Spacing = 4, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center };
            face.Children.Add(new TextBlock { Text = which.Letter(), FontFamily = Font("CondensedSemiBold"), FontSize = 32, HorizontalAlignment = HorizontalAlignment.Center, LineHeight = 34 });
            face.Children.Add(small);
            var key = new Button
            {
                Content = face,
                Height = 86,
                HorizontalAlignment = HorizontalAlignment.Stretch,
                CornerRadius = new CornerRadius(8),
            };
            AutomationProperties.SetName(key, s.T("abx.listen", ("which", which.Letter())));
            key.Click += (_, _) => _ = abx.ListenAsync(which);
            Grid.SetColumn(key, i);
            listen.Children.Add(key);
            keys.Add((which, key, small));
        }
        test.Children.Add(listen);

        answers.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        answers.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        foreach (var (key, word, a) in new[] { (isA, "abx.isA", true), (isB, "abx.isB", false) })
        {
            key.Content = s.T(word);
            key.Height = 40;
            key.FontSize = 14.5;
            key.HorizontalAlignment = HorizontalAlignment.Stretch;
            key.Click += (_, _) => _ = abx.AnswerAsync(a);
            ToolTipService.SetToolTip(key, Ui.WithKey(s.T(word), a ? "1" : "2"));
        }
        Grid.SetColumn(isB, 1);
        answers.Children.Add(isA);
        answers.Children.Add(isB);
        test.Children.Add(answers);

        var trialRow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 12, Margin = new Thickness(0, 6, 0, 0) };
        trial.Style = StyleOf("MistText");
        trialRow.Children.Add(trial);
        trialRow.Children.Add(pips);
        AutomationProperties.SetAccessibilityView(pips, Microsoft.UI.Xaml.Automation.Peers.AccessibilityView.Raw);
        test.Children.Add(trialRow);

        countRow.Children.Add(new TextBlock { Text = s.T("abx.trials"), FontSize = 13, Style = StyleOf("MistText"), VerticalAlignment = VerticalAlignment.Center });
        countRow.Children.Add(count);
        AutomationProperties.SetName(count, s.T("abx.trials"));
        foreach (int n in Abx.TrialCounts)
        {
            var choice = new RadioButton { Content = s.Num(n), GroupName = "abx-trials", MinWidth = 0, Tag = n, Margin = new Thickness(0, 0, 6, 0) };
            choice.Checked += (_, _) =>
            {
                if (abx.View.Total != n)
                {
                    _ = abx.SetTrialsAsync(n);
                }
            };
            count.Children.Add(choice);
        }
        test.Children.Add(countRow);

        how.Text = s.T("abx.how");
        how.Style = StyleOf("MistText");
        test.Children.Add(how);
        test.Children.Add(result);

        // The music's place: pause, where it is, a bar to move in it.
        var transport = new Grid { ColumnSpacing = 10 };
        transport.FlowDirection = FlowDirection.LeftToRight;
        transport.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        transport.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        transport.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        transport.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        pause.Style = StyleOf("SubtleButtonStyle");
        pause.Click += (_, _) => _ = abx.TogglePauseAsync();
        at.Style = StyleOf("FigureText");
        length.Style = StyleOf("FigureText");
        AutomationProperties.SetName(seek, s.T("remote.position"));
        seek.ValueChanged += (_, e) =>
        {
            if (!seeking && Math.Abs(e.NewValue - abx.PositionNow()) > 1)
            {
                _ = abx.SeekAsync(e.NewValue);
            }
        };
        Grid.SetColumn(at, 1);
        Grid.SetColumn(seek, 2);
        Grid.SetColumn(length, 3);
        transport.Children.Add(pause);
        transport.Children.Add(at);
        transport.Children.Add(seek);
        transport.Children.Add(length);
        test.Children.Add(transport);

        test.Children.Add(notes);
    }

    // MARK: As the test goes

    private void Show()
    {
        var s = S;
        var v = abx.View;
        bSide.Text = request.Kind switch
        {
            AbxKind.Files => request.BName ?? "",
            AbxKind.Filters => v.Prepared is { } p ? s.T("abx.filter", ("filter", s.AbxFilterName(p.B.Filter))) : s.T("abx.longFilter"),
            _ => s.T("abx.processed"),
        };
        string? words = v.Error is { } error ? s.T("abx.failed", ("error", s.ErrorText(error)))
            : v.Prepared is null ? s.T(request.Kind == AbxKind.Filters ? "abx.preparingFilters" : "abx.preparing")
            : v.Prepared.Identical ? s.T("abx.identical")
            : v.Prepared.Likeness < 0.3 ? s.T("abx.unlike")
            : null;
        state.Text = words ?? "";
        state.Visibility = Ui.ShownIf(words);
        state.Foreground = v.Error is not null || v.Prepared is { Likeness: < 0.3, Identical: false }
            ? (Brush)Application.Current.Resources["AlarmBrush"]
            : (Brush)Application.Current.Resources["MistBrush"];
        AutomationProperties.SetLiveSetting(state, Microsoft.UI.Xaml.Automation.Peers.AutomationLiveSetting.Polite);
        wait.Visibility = Ui.Shown(v.Prepared is null && v.Error is null);
        test.Visibility = Ui.Shown(v.Ready);
        if (!v.Ready)
        {
            return;
        }

        foreach (var (which, key, small) in keys)
        {
            bool on = v.Listening == which;
            small.Text = on && !v.Paused ? s.T("common.playing") : s.T("abx.listen", ("which", which.Letter()));
            key.Background = on ? new SolidColorBrush(Windows.UI.Color.FromArgb(0xEB, 0xE8, 0xED, 0xEA)) : (Brush)Application.Current.Resources["ButtonBackground"];
            key.Foreground = on ? new SolidColorBrush(Windows.UI.Color.FromArgb(0xFF, 0x11, 0x18, 0x1C)) : (Brush)Application.Current.Resources["PorcelainBrush"];
            small.Foreground = on ? new SolidColorBrush(Windows.UI.Color.FromArgb(0xFF, 0x3A, 0x46, 0x4B)) : (Brush)Application.Current.Resources["MistBrush"];
            key.IsEnabled = !v.Busy || on;
            AutomationProperties.SetItemStatus(key, on ? s.T("common.playing") : "");
        }

        bool over = v.Result is not null;
        answers.Visibility = Ui.Shown(!over);
        isA.IsEnabled = isB.IsEnabled = !v.Busy;
        trial.Text = s.T("abx.trial", ("n", s.Num(Math.Min(v.Done + 1, v.Total))), ("total", s.Num(v.Total)));
        trial.Visibility = pips.Visibility = Ui.Shown(!over);
        pips.Children.Clear();
        for (int i = 0; i < v.Total; i++)
        {
            pips.Children.Add(new Microsoft.UI.Xaml.Shapes.Ellipse
            {
                Width = 10,
                Height = 10,
                Fill = i < v.Done ? (Brush)Application.Current.Resources["MistBrush"]
                    : i == v.Done ? new SolidColorBrush(Microsoft.UI.Colors.Transparent)
                    : new SolidColorBrush(Windows.UI.Color.FromArgb(0x1F, 0xFF, 0xFF, 0xFF)),
                Stroke = i == v.Done ? (Brush)Application.Current.Resources["PorcelainBrush"] : null,
                StrokeThickness = i == v.Done ? 2 : 0,
            });
        }
        countRow.Visibility = Ui.Shown(v.ChoosesTrials);
        foreach (var choice in count.Children.OfType<RadioButton>())
        {
            choice.IsChecked = (int)choice.Tag == v.Total;
        }
        how.Visibility = Ui.Shown(!over);
        ShowResult(s, v.Result);
        ShowPosition();
        pause.Content = new FontIcon { Glyph = v.Paused ? Ui.PlayGlyph : Ui.PauseGlyph, FontSize = 13, Style = StyleOf("GlyphIcon") };
        AutomationProperties.SetName(pause, s.T(v.Paused ? "common.play" : "common.pause"));
        length.Text = Format.Clock(abx.Duration);
        seek.Maximum = Math.Max(abx.Duration, 0.1);

        notes.Children.Clear();
        foreach (var note in abx.Notes)
        {
            var line = new Grid { ColumnSpacing = 8 };
            line.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            line.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            line.Children.Add(new TextBlock { Text = "•", FontSize = 12.5, Foreground = (Brush)Application.Current.Resources["MistDimBrush"] });
            var text = new TextBlock { Text = s.AbxNoteText(note), FontSize = 12.5, TextWrapping = TextWrapping.WrapWholeWords, Foreground = (Brush)Application.Current.Resources["MistDimBrush"] };
            Grid.SetColumn(text, 1);
            line.Children.Add(text);
            notes.Children.Add(line);
        }
    }

    /// <summary>The score, the verdict, the chance, each trial's X with a tick or a cross, and "Test again".</summary>
    private void ShowResult(Strings s, AbxResult? r)
    {
        result.Children.Clear();
        result.Visibility = Ui.Shown(r is not null);
        if (r is null)
        {
            return;
        }
        AutomationProperties.SetLiveSetting(result, Microsoft.UI.Xaml.Automation.Peers.AutomationLiveSetting.Polite);
        result.Children.Add(new TextBlock { Text = s.T("abx.result", ("correct", s.Num(r.Correct)), ("total", s.Num(r.Total))), FontFamily = Font("CondensedSemiBold"), FontSize = 24 });
        result.Children.Add(new TextBlock { Text = s.T(r.Heard ? "abx.heard" : "abx.notHeard"), FontSize = 14, TextWrapping = TextWrapping.WrapWholeWords });
        result.Children.Add(Quiet(s.AbxChance(r.P), 13));
        var marks = new Controls.FlowPanel { Spacing = 6, LineSpacing = 6, Margin = new Thickness(0, 4, 0, 4) };
        AutomationProperties.SetName(marks, s.T("abx.answers"));
        for (int i = 0; i < r.Trials.Count; i++)
        {
            var t = r.Trials[i];
            string x = t.XIsA ? "A" : "B";
            var mark = new Border
            {
                Padding = new Thickness(6, 2, 6, 3),
                CornerRadius = new CornerRadius(4),
                Background = new SolidColorBrush(t.Right ? Windows.UI.Color.FromArgb(0x14, 0xFF, 0xFF, 0xFF) : Windows.UI.Color.FromArgb(0x26, 0xE5, 0x62, 0x5E)),
                Child = new StackPanel
                {
                    Orientation = Orientation.Horizontal,
                    Spacing = 4,
                    Children =
                    {
                        new TextBlock { Text = x, FontSize = 12.5 },
                        new FontIcon { Glyph = t.Right ? "" : "", FontSize = 9, Style = StyleOf("GlyphIcon") },
                    },
                },
            };
            string said = t.SaidA ? "A" : "B";
            string label = s.T("abx.mark", ("n", s.Num(i + 1)), ("x", x), ("said", said));
            AutomationProperties.SetName(mark, label);
            ToolTipService.SetToolTip(mark, label);
            marks.Children.Add(mark);
        }
        result.Children.Add(marks);
        var again = new Button { Content = s.T("abx.again") };
        again.Click += (_, _) => _ = abx.AgainAsync();
        result.Children.Add(again);
    }

    private void ShowPosition()
    {
        double now = abx.PositionNow();
        at.Text = Format.Clock(now);
        seeking = true;
        seek.Value = Math.Min(now, seek.Maximum);
        seeking = false;
    }

    /// <summary>A, B, X listen; 1 and 2 answer; Space pauses (Escape is the dialog's own: it closes).</summary>
    private void OnKey(object sender, KeyRoutedEventArgs e)
    {
        if (!abx.View.Ready || e.OriginalSource is TextBox)
        {
            return;
        }
        var ctrl = Microsoft.UI.Input.InputKeyboardSource.GetKeyStateForCurrentThread(VirtualKey.Control).HasFlag(Windows.UI.Core.CoreVirtualKeyStates.Down);
        var alt = Microsoft.UI.Input.InputKeyboardSource.GetKeyStateForCurrentThread(VirtualKey.Menu).HasFlag(Windows.UI.Core.CoreVirtualKeyStates.Down);
        if (ctrl || alt)
        {
            return;
        }
        switch (e.Key)
        {
            case VirtualKey.A:
                _ = abx.ListenAsync(AbxWhich.A);
                break;
            case VirtualKey.B:
                _ = abx.ListenAsync(AbxWhich.B);
                break;
            case VirtualKey.X:
                _ = abx.ListenAsync(AbxWhich.X);
                break;
            case VirtualKey.Number1 or VirtualKey.NumberPad1:
                _ = abx.AnswerAsync(true);
                break;
            case VirtualKey.Number2 or VirtualKey.NumberPad2:
                _ = abx.AnswerAsync(false);
                break;
            case VirtualKey.Space:
                if (!e.KeyStatus.WasKeyDown)
                {
                    _ = abx.TogglePauseAsync();
                }
                break;
            default:
                return;
        }
        e.Handled = true;
    }
}
