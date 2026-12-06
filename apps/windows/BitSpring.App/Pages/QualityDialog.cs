using BitSpring.App.Controls;
using BitSpring.Model;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.Windows.Storage.Pickers;

namespace BitSpring.App.Pages;

/// <summary>
/// A track's quality report (QualityDialog.svelte; the mock's #quality): the verdict as an
/// InfoBar (a warning for a suspect file, success for a genuine one, information otherwise), the
/// average spectrum, the figures (range, bits in use, peak, clipping, and the dynamics measured
/// with it), the note, and "Blind test against another file".
/// </summary>
public sealed partial class QualityDialog : BrandDialog
{
    private readonly TrackItem track;

    public QualityDialog(Session session, TrackItem track, QualityReport report, Dynamics? dynamics)
        : base(session, session.Store.Strings.T("q.dialog"), 620)
    {
        this.track = track;
        var s = S;
        var body = new StackPanel { Spacing = 14 };
        Subtitle(s.List(track.Title, track.Format));

        var verdict = new InfoBar
        {
            IsOpen = true,
            IsClosable = false,
            Title = s.VerdictLabel(report.Verdict.Kind),
            Message = s.VerdictText(report),
            Severity = Quality.SeverityOf(report.Verdict.Kind) switch
            {
                VerdictSeverity.Success => InfoBarSeverity.Success,
                VerdictSeverity.Warning => InfoBarSeverity.Warning,
                _ => InfoBarSeverity.Informational,
            },
        };
        body.Children.Add(verdict);

        if (report.Spectrum.Count > 0)
        {
            var chart = new SpectrumView();
            chart.Show(report, s);
            body.Children.Add(chart);
        }

        var facts = new Grid { ColumnSpacing = 16, RowSpacing = 12 };
        for (int i = 0; i < 4; i++)
        {
            facts.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        }
        List<(string Label, string Value, bool Bad, string? Help)> figures = [];
        bool dsd = report.Verdict.Kind == "dsd";
        if (!dsd)
        {
            figures.Add((s.T("q.range"), report.CutoffHz is double hz ? s.T("q.upTo", ("khz", s.Num(hz / 1000, 1))) : s.T("q.full"), false, null));
        }
        if (report.EffectiveBits is int used && report.Bits is int bits)
        {
            figures.Add((s.T("q.bitsUsed"), s.T("q.bitsOf", ("n", s.Num(used)), ("of", s.Num(bits))), used < bits, null));
        }
        if (!dsd)
        {
            figures.Add((s.T("q.peak"), $"{Minus(s.Num(report.PeakDb, 1))} dBFS", false, null));
            figures.Add((s.T("q.clipping"), report.Clipped > 0 ? s.Num(report.Clipped) : s.T("q.none"), report.Clipped > 0, null));
        }
        if (dynamics?.Dr is double dr)
        {
            figures.Add((s.T("dyn.label"), s.T("dyn.dr", ("n", s.Num((int)Math.Round(dr)))), false, s.T("dyn.help")));
        }
        if (dynamics?.Lufs is double lufs)
        {
            figures.Add((s.T("dyn.loudness"), $"{Minus(s.Num(lufs, 1))} LUFS", false, null));
        }
        if (dynamics?.Lra is double lra)
        {
            figures.Add((s.T("dyn.range"), $"{s.Num(lra, 1)} LU", false, s.T("dyn.help")));
        }
        for (int i = 0; i < figures.Count; i++)
        {
            var (label, value, bad, help) = figures[i];
            if (i % 4 == 0)
            {
                facts.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            }
            var cell = new StackPanel { Spacing = 2 };
            cell.Children.Add(new TextBlock { Text = label, FontSize = 12.5, Style = StyleOf("MistText"), TextWrapping = TextWrapping.WrapWholeWords });
            cell.Children.Add(new TextBlock
            {
                Text = value,
                FontSize = 14.5,
                FontFamily = Font("BarlowSemiBold"),
                Foreground = bad ? new SolidColorBrush(Windows.UI.Color.FromArgb(0xFF, 0xFC, 0xE1, 0x00)) : (Brush)Application.Current.Resources["PorcelainBrush"],
            });
            if (help is not null)
            {
                ToolTipService.SetToolTip(cell, help);
            }
            Grid.SetRow(cell, i / 4);
            Grid.SetColumn(cell, i % 4);
            facts.Children.Add(cell);
        }
        body.Children.Add(facts);
        var note = Quiet(s.T("q.note"), 12.5);
        note.Foreground = (Brush)Application.Current.Resources["MistDimBrush"];
        body.Children.Add(note);

        // Another file of the same music (the CD edition of a hi-res album), compared blind.
        if (Abx.IsFile(track.Path))
        {
            var compare = new HyperlinkButton
            {
                Content = s.T("abx.compare"),
                Padding = new Thickness(0, 2, 0, 2),
                Foreground = (Brush)Application.Current.Resources["PorcelainBrush"],
            };
            ToolTipService.SetToolTip(compare, s.T("abx.compareHelp"));
            compare.Click += OnCompare;
            body.Children.Add(compare);
        }

        Content = new ScrollViewer { Content = body, Padding = new Thickness(0, 0, 4, 0) };
        CloseButtonText = s.T("q.close");
    }

    /// <summary>A typographic minus: "−10.9", as the design has it.</summary>
    private static string Minus(string figure) => figure.Replace('-', '−');

    private async void OnCompare(object sender, RoutedEventArgs e)
    {
        var picker = new FileOpenPicker(Session.Window) { ViewMode = PickerViewMode.List, SuggestedStartLocation = PickerLocationId.MusicLibrary, CommitButtonText = S.T("abx.pick") };
        foreach (string ext in Format.AudioExtensions)
        {
            picker.FileTypeFilter.Add("." + ext);
        }
        var picked = await picker.PickSingleFileAsync();
        if (picked is null)
        {
            return;
        }
        string Name(string p) => System.IO.Path.GetFileName(p.Split("#cue:")[0]);
        var request = new AbxRequest(AbxKind.Files, track.Path, track.Title, picked.Path, $"{Name(track.Path)} ({track.Format})", Name(picked.Path));
        Hide();
        Session.AskAbx(request);
    }
}
