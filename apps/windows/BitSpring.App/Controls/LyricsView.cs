using System.ComponentModel;
using BitSpring.App.Theme;
using BitSpring.Model;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;

namespace BitSpring.App.Controls;

/// <summary>
/// The lyrics in the cover's place (Lyrics.svelte; the mock's #lyrics): the lines, the one sung
/// bright and kept a third of the way down, those sung dimmer than those to come; a timed line
/// plays from where it is when clicked (or Enter on it). Under them where they came from. While
/// they are looked up, "Looking for lyrics…"; with none, why and (where LRCLIB may not be asked)
/// "Search online"; when LRCLIB couldn't be reached, Try again. After the listener scrolls, the
/// view leaves them be for a few seconds; with the system's animations off it jumps.
/// </summary>
public sealed partial class LyricsView : UserControl
{
    private readonly Session session = Session.Current;
    private readonly ScrollViewer scroller = new()
    {
        HorizontalScrollMode = ScrollMode.Disabled,
        HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled,
        VerticalScrollBarVisibility = ScrollBarVisibility.Hidden,
    };
    private readonly StackPanel lines = new() { Spacing = 2 };
    private readonly TextBlock source = new() { FontSize = 13, TextWrapping = TextWrapping.WrapWholeWords, Margin = new Thickness(0, 12, 0, 0) };
    private readonly StackPanel message = new() { Spacing = 10, VerticalAlignment = VerticalAlignment.Center, Visibility = Visibility.Collapsed };
    private readonly DispatcherTimer clock = new() { Interval = TimeSpan.FromMilliseconds(80) };
    private readonly List<(LyricLineItem Row, FrameworkElement View, TextBlock Words)> shown = [];
    private IReadOnlyList<LyricLineItem>? built;
    private DateTime handsOffUntil = DateTime.MinValue;

    public LyricsView()
    {
        var grid = new Grid();
        grid.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
        grid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        // (Room above and below, so the first and last lines can come to the resting place.)
        scroller.Content = lines;
        grid.Children.Add(scroller);
        grid.Children.Add(message);
        Grid.SetRow(source, 1);
        grid.Children.Add(source);
        Content = grid;
        source.Foreground = (Brush)Application.Current.Resources["MistDimBrush"];
        source.FontFamily = (FontFamily)Application.Current.Resources["BarlowRegular"];
        AutomationProperties.SetName(this, session.Store.Strings.T("lyrics.title"));

        // The listener's own scrolling: the view leaves the lines be for a moment.
        scroller.PointerWheelChanged += (_, _) => HandsOff();
        scroller.DirectManipulationStarted += (_, _) => HandsOff();
        scroller.SizeChanged += (_, e) =>
        {
            lines.Padding = new Thickness(0, e.NewSize.Height * LyricsTiming.Rest, 0, e.NewSize.Height * (1 - LyricsTiming.Rest));
            Follow(animate: false);
        };
        // (A new line sung comes as Active: OnLyricsChanged paints it and scrolls there.)
        clock.Tick += (_, _) => Lyrics.Tick();
        Loaded += (_, _) =>
        {
            Lyrics.PropertyChanged += OnLyricsChanged;
            session.Store.PropertyChanged += OnStoreChanged;
            Render();
        };
        Unloaded += (_, _) =>
        {
            Lyrics.PropertyChanged -= OnLyricsChanged;
            session.Store.PropertyChanged -= OnStoreChanged;
            clock.Stop();
        };
    }

    private LyricsStore Lyrics => session.Lyrics;

    private void HandsOff() => handsOffUntil = DateTime.UtcNow + LyricsTiming.HandsOff;

    private void OnLyricsChanged(object? sender, PropertyChangedEventArgs e)
    {
        if (e.PropertyName == nameof(LyricsStore.Active))
        {
            // The next line sung: the lines glide to it (unless the system's animations are off),
            // not the jump a whole new look takes.
            if (shown.Count > 0)
            {
                Paint();
                Follow(animate: true);
            }
            return;
        }
        Render();
    }

    private void OnStoreChanged(object? sender, PropertyChangedEventArgs e)
    {
        if (e.PropertyName == nameof(PlayerStore.Strings))
        {
            built = null;
            Render();
        }
    }

    /// <summary>What shows: the state's words, or the lines (made again only when they change).</summary>
    private void Render()
    {
        var s = session.Store.Strings;
        var lyrics = Lyrics;
        source.Text = lyrics.Phase == LyricsPhase.Done && lyrics.Rows.Count > 0 ? lyrics.SourceText : "";
        source.Visibility = Ui.ShownIf(source.Text);
        bool hasLines = lyrics.Phase == LyricsPhase.Done && lyrics.Rows.Count > 0;
        scroller.Visibility = Ui.Shown(hasLines);
        message.Visibility = Ui.Shown(!hasLines);
        if (!hasLines)
        {
            clock.Stop();
            Message(s, lyrics);
            return;
        }
        if (!ReferenceEquals(built, lyrics.Rows))
        {
            Build(s, lyrics);
        }
        Paint();
        if (lyrics.Synced && lyrics.Showing)
        {
            clock.Start();
        }
        else
        {
            clock.Stop();
        }
        Follow(animate: false);
    }

    private void Message(Strings s, LyricsStore lyrics)
    {
        message.Children.Clear();
        var porcelain = (Brush)Application.Current.Resources["PorcelainBrush"];
        var mist = (Brush)Application.Current.Resources["MistBrush"];
        TextBlock Line(string text, double size, Brush brush, string font = "BarlowRegular") => new()
        {
            Text = text,
            FontSize = size,
            Foreground = brush,
            FontFamily = (FontFamily)Application.Current.Resources[font],
            TextWrapping = TextWrapping.WrapWholeWords,
            HorizontalAlignment = HorizontalAlignment.Center,
            TextAlignment = TextAlignment.Center,
            MaxWidth = 360,
        };
        switch (lyrics.Phase)
        {
            case LyricsPhase.Loading:
                message.Children.Add(new ProgressRing { IsActive = true, Width = 28, Height = 28, Foreground = mist });
                message.Children.Add(Line(s.T("lyrics.loading"), 15, mist));
                break;
            case LyricsPhase.Failed:
                message.Children.Add(Line(s.T("lyrics.offline"), 19, porcelain, "CondensedSemiBold"));
                var retry = new Button { Content = s.T("lyrics.retry"), HorizontalAlignment = HorizontalAlignment.Center, FontFamily = (FontFamily)Application.Current.Resources["BarlowMedium"] };
                retry.Click += (_, _) => Lyrics.Retry();
                message.Children.Add(retry);
                break;
            default:
                message.Children.Add(Line(s.T("lyrics.none"), 19, porcelain, "CondensedSemiBold"));
                message.Children.Add(Line(lyrics.NoneHelp, 14, mist));
                if (lyrics.OffersOnline)
                {
                    var online = new Button { Content = s.T("lyrics.searchOnline"), HorizontalAlignment = HorizontalAlignment.Center, Margin = new Thickness(0, 4, 0, 0), FontFamily = (FontFamily)Application.Current.Resources["BarlowMedium"] };
                    AutomationProperties.SetHelpText(online, s.T("lyrics.onlineHelp"));
                    ToolTipService.SetToolTip(online, s.T("lyrics.onlineHelp"));
                    online.Click += (_, _) => Lyrics.SearchOnline();
                    message.Children.Add(online);
                    var help = Line(s.T("lyrics.onlineHelp"), 12.5, (Brush)Application.Current.Resources["MistDimBrush"]);
                    message.Children.Add(help);
                }
                break;
        }
    }

    private void Build(Strings s, LyricsStore lyrics)
    {
        built = lyrics.Rows;
        shown.Clear();
        lines.Children.Clear();
        bool synced = lyrics.Synced;
        foreach (var row in lyrics.Rows)
        {
            var words = new TextBlock
            {
                Text = row.IsBreak ? "• • •" : row.Text,
                FontSize = 20,
                LineHeight = 26,
                FontFamily = (FontFamily)Application.Current.Resources["CondensedSemiBold"],
                TextWrapping = TextWrapping.WrapWholeWords,
                FlowDirection = row.IsRightToLeft ? FlowDirection.RightToLeft : FlowDirection.LeftToRight,
                TextAlignment = TextAlignment.DetectFromContent,
            };
            FrameworkElement view;
            if (row.IsBreak)
            {
                // An instrumental break: three dots, lit while it lasts; nothing to say or to press.
                // (Read from the window's own side: on the right in Arabic.)
                words.ClearValue(FrameworkElement.FlowDirectionProperty);
                words.TextAlignment = TextAlignment.Start;
                words.FontSize = 14;
                words.Margin = new Thickness(2, 7, 8, 7);
                AutomationProperties.SetAccessibilityView(words, Microsoft.UI.Xaml.Automation.Peers.AccessibilityView.Raw);
                view = words;
            }
            else if (synced && row.Time is not null)
            {
                // A line to play from: a quiet key, its whole width, Enter or a click.
                var key = new Button
                {
                    Content = words,
                    Padding = new Thickness(0, 7, 8, 7),
                    HorizontalAlignment = HorizontalAlignment.Stretch,
                    HorizontalContentAlignment = HorizontalAlignment.Left,
                    Style = (Style)Application.Current.Resources["SubtleButtonStyle"],
                };
                AutomationProperties.SetName(key, row.Text);
                AutomationProperties.SetHelpText(key, s.T("lyrics.seek"));
                ToolTipService.SetToolTip(key, s.T("lyrics.seek"));
                var line = row;
                key.Click += (_, _) =>
                {
                    handsOffUntil = DateTime.MinValue;
                    _ = Lyrics.SeekToAsync(line);
                };
                view = key;
            }
            else
            {
                words.Margin = new Thickness(0, 7, 8, 7);
                view = words;
            }
            if (!row.IsBreak)
            {
                // Each line reads its own way, from its own side (the web UI's dir="auto"): English
                // lines from the left in an Arabic window, Arabic ones from the right in an English one.
                view.FlowDirection = row.IsRightToLeft ? FlowDirection.RightToLeft : FlowDirection.LeftToRight;
            }
            shown.Add((row, view, words));
            lines.Children.Add(view);
        }
    }

    /// <summary>The line sung bright, those sung dim, those to come between; untimed lyrics all alike.</summary>
    private void Paint()
    {
        bool synced = Lyrics.Synced;
        var porcelain = (Brush)Application.Current.Resources["PorcelainBrush"];
        foreach (var (row, view, words) in shown)
        {
            words.Foreground = porcelain;
            view.Opacity = !synced ? 0.86 : row.IsCurrent ? 1 : row.IsPast ? 0.3 : 0.5;
            if (!row.IsBreak)
            {
                words.FontSize = synced && row.IsCurrent ? 21 : 20;
            }
        }
    }

    /// <summary>The line sung to its resting place, unless the listener scrolled a moment ago.</summary>
    private void Follow(bool animate)
    {
        if (Lyrics.Active < 0 || Lyrics.Active >= shown.Count || DateTime.UtcNow < handsOffUntil || scroller.ViewportHeight <= 0)
        {
            if (Lyrics.Active < 0 && shown.Count > 0 && DateTime.UtcNow >= handsOffUntil)
            {
                scroller.ChangeView(null, 0, null, disableAnimation: true);
            }
            return;
        }
        var view = shown[Lyrics.Active].View;
        var at = view.TransformToVisual(lines).TransformPoint(new Windows.Foundation.Point(0, 0));
        double rest = scroller.ViewportHeight * LyricsTiming.Rest;
        double to = Math.Max(0, at.Y + view.ActualHeight / 2 - rest);
        scroller.ChangeView(null, to, null, disableAnimation: !animate || !Motion.Enabled);
    }
}

