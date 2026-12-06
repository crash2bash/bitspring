using BitSpring.Model;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Shapes;
using Windows.Foundation;

namespace BitSpring.App.Controls;

/// <summary>
/// The quality report's average spectrum (QualityDialog.svelte's chart; the mock's #spectrum):
/// 120 dB under the loudest point on 30 dB lines, the frequencies in kHz, the music as a line over
/// a soft fill, the CD's limit where the file claims to go beyond it, and the cutoff where the
/// music stops at a wall (in the caution colour when the verdict is suspect). Drawn at the width
/// it gets (<see cref="SpectrumChart"/> says where everything goes); frequencies run left to right
/// in every language.
/// </summary>
public sealed partial class SpectrumView : Grid
{
    private static readonly Windows.UI.Color Caution = Windows.UI.Color.FromArgb(0xFF, 0xFC, 0xE1, 0x00);

    private readonly Canvas canvas = new();
    private QualityReport? report;
    private Strings? strings;
    private double drawn = -1;

    public SpectrumView()
    {
        FlowDirection = FlowDirection.LeftToRight;
        CornerRadius = new CornerRadius(6);
        Background = new SolidColorBrush(Windows.UI.Color.FromArgb(0x52, 0, 0, 0));
        BorderBrush = new SolidColorBrush(Windows.UI.Color.FromArgb(0x0D, 0xFF, 0xFF, 0xFF));
        BorderThickness = new Thickness(1);
        Children.Add(canvas);
        SizeChanged += (_, e) => Draw(e.NewSize.Width);
    }

    /// <summary>Shows <paramref name="r"/>, its words in <paramref name="s"/>.</summary>
    public void Show(QualityReport r, Strings s)
    {
        report = r;
        strings = s;
        AutomationProperties.SetName(this, s.T("q.chart"));
        drawn = -1;
        Draw(ActualWidth > 0 ? ActualWidth : 572);
    }

    private void Draw(double width)
    {
        if (report is not { } r || strings is not { } s || width < 1 || Math.Abs(width - drawn) < 0.5)
        {
            return;
        }
        drawn = width;
        var chart = new SpectrumChart(Math.Max(280, width), r);
        Height = chart.Height;
        canvas.Children.Clear();
        var mistDim = (Brush)Application.Current.Resources["MistDimBrush"];
        var grid = new SolidColorBrush(Windows.UI.Color.FromArgb(0x0F, 0xFF, 0xFF, 0xFF));
        double plotBottom = SpectrumChart.PadT + chart.PlotHeight;

        foreach (double d in chart.YTicks)
        {
            canvas.Children.Add(new Line { X1 = SpectrumChart.PadL, X2 = chart.Width - SpectrumChart.PadR, Y1 = chart.Y(d), Y2 = chart.Y(d), Stroke = grid, StrokeThickness = 1 });
            Label(s.Num(d, 0).Replace('-', '−'), SpectrumChart.PadL - 6, chart.Y(d), mistDim, Anchor.End);
        }
        foreach (double hz in chart.XTicks)
        {
            Label(s.Num(hz / 1000, 0), chart.X(hz), chart.Height - 12, mistDim, hz == 0 ? Anchor.Start : Anchor.Middle);
        }
        Label(s.T("unit.khz"), chart.Width - SpectrumChart.PadR, chart.Height - 12, mistDim, Anchor.End);

        var points = chart.Points;
        if (points.Count > 1)
        {
            var area = new PathFigure { StartPoint = new Point(chart.X(0), chart.Y(chart.Bottom)), IsClosed = true };
            var line = new PathFigure { StartPoint = new Point(points[0].X, points[0].Y) };
            foreach (var (x, y) in points)
            {
                area.Segments.Add(new LineSegment { Point = new Point(x, y) });
                line.Segments.Add(new LineSegment { Point = new Point(x, y) });
            }
            area.Segments.Add(new LineSegment { Point = new Point(chart.X(chart.Nyquist), chart.Y(chart.Bottom)) });
            var fill = new LinearGradientBrush { StartPoint = new Point(0.5, 0), EndPoint = new Point(0.5, 1) };
            fill.GradientStops.Add(new GradientStop { Offset = 0, Color = Windows.UI.Color.FromArgb(0x55, 0xE8, 0xED, 0xEA) });
            fill.GradientStops.Add(new GradientStop { Offset = 1, Color = Windows.UI.Color.FromArgb(0x06, 0xE8, 0xED, 0xEA) });
            canvas.Children.Add(new Microsoft.UI.Xaml.Shapes.Path { Data = new PathGeometry { Figures = { area } }, Fill = fill });
            canvas.Children.Add(new Microsoft.UI.Xaml.Shapes.Path
            {
                Data = new PathGeometry { Figures = { line } },
                Stroke = (Brush)Application.Current.Resources["PorcelainBrush"],
                StrokeThickness = 1.6,
                StrokeLineJoin = PenLineJoin.Round,
            });
        }

        if (chart.ShowsCd)
        {
            double x = chart.X(Quality.CdHz);
            canvas.Children.Add(new Line { X1 = x, X2 = x, Y1 = SpectrumChart.PadT, Y2 = plotBottom, Stroke = new SolidColorBrush(Windows.UI.Color.FromArgb(0x59, 0xFF, 0xFF, 0xFF)), StrokeThickness = 1 });
            Label(s.T("q.cd"), x + 6, SpectrumChart.PadT + 6, (Brush)Application.Current.Resources["MistBrush"], Anchor.Start);
        }
        if (chart.Cutoff is double cut)
        {
            double x = chart.X(cut);
            var brush = chart.IsSuspect ? new SolidColorBrush(Caution) : (Brush)Application.Current.Resources["MistBrush"];
            canvas.Children.Add(new Line { X1 = x, X2 = x, Y1 = SpectrumChart.PadT, Y2 = plotBottom, Stroke = brush, StrokeThickness = 1, StrokeDashArray = [3, 3] });
            Label($"{s.Num(cut / 1000, 1)} {s.T("unit.khz")}", x + 8, plotBottom - 18 - chart.PlotHeight * 0.25, brush, Anchor.Start);
        }
    }

    private enum Anchor
    {
        Start,
        Middle,
        End,
    }

    /// <summary>A label of 11 px whose middle line is at <paramref name="y"/>, anchored at <paramref name="x"/>.</summary>
    private void Label(string text, double x, double y, Brush brush, Anchor anchor)
    {
        var label = new TextBlock { Text = text, FontSize = 11, Foreground = brush, FontFamily = (FontFamily)Application.Current.Resources["BarlowRegular"] };
        label.Measure(new Size(double.PositiveInfinity, double.PositiveInfinity));
        double w = label.DesiredSize.Width;
        Canvas.SetLeft(label, anchor switch { Anchor.Middle => x - w / 2, Anchor.End => x - w, _ => x });
        Canvas.SetTop(label, y - label.DesiredSize.Height / 2);
        canvas.Children.Add(label);
    }
}
