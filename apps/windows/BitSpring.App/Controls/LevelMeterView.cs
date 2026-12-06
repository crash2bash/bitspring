using BitSpring.Model;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Documents;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Shapes;

namespace BitSpring.App.Controls;

/// <summary>
/// The L/R meters of the display (the mock's <c>.meters</c>): for each channel its letter, 30
/// segments 10 high and 2 apart, lit up to the level, the held peak in the state's colour (the
/// last segment in the alarm's when it clips), and the level in dB; the scale −60 … 0 under them.
/// Built once; <see cref="Draw"/> repaints only the segments and figures that changed, so the
/// page can call it on every display frame for nothing when the level holds still. Left to right
/// in every language, as a meter is read.
/// </summary>
public sealed partial class LevelMeterView : Grid
{
    private static readonly string[] Marks = ["−60", "−40", "−20", "−12", "−6", "0"];

    private readonly Rectangle[][] segments = [new Rectangle[MeterBallistics.Segments], new Rectangle[MeterBallistics.Segments]];
    private readonly TextBlock[] figures = new TextBlock[2];
    /// <summary>What each segment shows now: 0 off, 1 lit, 2 the held peak, 3 the alarm.</summary>
    private readonly byte[][] shown = [new byte[MeterBallistics.Segments], new byte[MeterBallistics.Segments]];
    private readonly Brush off;
    private readonly Brush on;
    private readonly Brush peak;
    private readonly Brush alarm;

    public LevelMeterView()
    {
        var resources = Application.Current.Resources;
        off = (Brush)resources["SegmentOffBrush"];
        on = (Brush)resources["SegmentOnBrush"];
        peak = (Brush)resources["LiveBrush"];
        alarm = (Brush)resources["AlarmBrush"];
        var mistDim = (Brush)resources["MistDimBrush"];
        var mist = (Brush)resources["MistBrush"];
        var font = (FontFamily)resources["BarlowRegular"];

        FlowDirection = FlowDirection.LeftToRight;
        ColumnSpacing = 9;
        RowSpacing = 7;
        ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(12) });
        ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(30) });
        for (int r = 0; r < 3; r++)
        {
            RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        }
        // (The meters say nothing a screen reader could use at 60 frames a second: the readout says what plays.)
        AutomationProperties.SetAccessibilityView(this, AccessibilityView.Raw);

        for (int c = 0; c < 2; c++)
        {
            var letter = new TextBlock
            {
                Text = c == 0 ? "L" : "R",
                FontFamily = font,
                FontSize = 12,
                Foreground = mistDim,
                VerticalAlignment = VerticalAlignment.Center,
            };
            SetRow(letter, c);
            Children.Add(letter);

            var bar = new Grid { Height = 10, ColumnSpacing = 2, VerticalAlignment = VerticalAlignment.Center };
            for (int i = 0; i < MeterBallistics.Segments; i++)
            {
                bar.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                var segment = new Rectangle { Fill = off, RadiusX = 1, RadiusY = 1 };
                SetColumn(segment, i);
                bar.Children.Add(segment);
                segments[c][i] = segment;
            }
            SetRow(bar, c);
            SetColumn(bar, 1);
            Children.Add(bar);

            var figure = new TextBlock
            {
                Text = "−∞",
                FontFamily = font,
                FontSize = 12,
                Foreground = mist,
                TextAlignment = TextAlignment.Right,
                HorizontalAlignment = HorizontalAlignment.Right,
                VerticalAlignment = VerticalAlignment.Center,
            };
            Typography.SetNumeralAlignment(figure, FontNumeralAlignment.Tabular);
            SetRow(figure, c);
            SetColumn(figure, 2);
            Children.Add(figure);
            figures[c] = figure;
        }

        // The scale: its figures spread from one end of the bars to the other.
        var scale = new Grid { Margin = new Thickness(0, -1, 0, 0) };
        for (int m = 0; m < Marks.Length; m++)
        {
            if (m > 0)
            {
                scale.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            }
            scale.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            var mark = new TextBlock { Text = Marks[m], FontFamily = font, FontSize = 10.5, Foreground = mistDim };
            Typography.SetNumeralAlignment(mark, FontNumeralAlignment.Tabular);
            SetColumn(mark, m * 2);
            scale.Children.Add(mark);
        }
        SetRow(scale, 2);
        SetColumn(scale, 1);
        Children.Add(scale);
    }

    /// <summary>Shows what <paramref name="ballistics"/> says now (the page calls it once per frame).</summary>
    public void Draw(MeterBallistics ballistics)
    {
        const int count = MeterBallistics.Segments;
        for (int c = 0; c < 2; c++)
        {
            double above = ballistics.Level[c] - MeterBallistics.Floor + 0.01;
            int lit = Math.Clamp((int)(above * count / -MeterBallistics.Floor), 0, count);
            int hold = ballistics.HoldSegment(c);
            bool clip = lit == count || hold == count - 1;
            for (int i = 0; i < count; i++)
            {
                byte state = clip && i == count - 1 ? (byte)3 : i == hold ? (byte)2 : i < lit ? (byte)1 : (byte)0;
                if (shown[c][i] != state)
                {
                    shown[c][i] = state;
                    segments[c][i].Fill = state switch
                    {
                        1 => on,
                        2 => peak,
                        3 => alarm,
                        _ => off,
                    };
                }
            }
            string figure = ballistics.Figure(c);
            if (figures[c].Text != figure)
            {
                figures[c].Text = figure;
            }
        }
    }
}
