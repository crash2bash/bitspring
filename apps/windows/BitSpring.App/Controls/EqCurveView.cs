using BitSpring.Model;
using Microsoft.UI.Input;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Documents;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Shapes;
using Windows.Foundation;
using Windows.System;
using Windows.UI;
using Windows.UI.Core;
using Path = Microsoft.UI.Xaml.Shapes.Path;

namespace BitSpring.App.Controls;

/// <summary>
/// The equalizer's curve (EqCurve.svelte, drawn as design/mock/win-eq.html's <c>#plot</c>): a
/// log axis from 20 Hz to 20 kHz under it and the dB scale (± <see cref="EqStore.Range"/>) at
/// its side, the response in violet with its fill (the right channel dashed when the two
/// differ), the chosen band's own shape, the preamp's dashed line and label, a hatch where the
/// preamp lets it pass full scale, and the bands as numbered points. A point is dragged for its
/// frequency and gain, the wheel over it changes its Q, a double click on the ground adds a band
/// there; with a point focused the arrows move it, Page Up/Down and [ ] change Q, Delete
/// removes it. The pointer's readout follows it over the ground.
/// <para>
/// Left to right in every language: a frequency axis is read so. Built once; <see cref="Draw"/>
/// sets the shapes again (every frame of a drag), and the grid is laid out again only when the
/// size, the scale or the language changed.
/// </para>
/// </summary>
public sealed partial class EqCurveView : Grid
{
    // The plot's margins inside the control: the dB labels on the left, the frequencies below.
    private const double PadL = 40;
    private const double PadR = 14;
    private const double PadT = 16;
    private const double PadB = 30;
    private const double DotR = 11;
    /// <summary>How near a point the pointer must be to take it (the web's 18 for its hit circle, less the gap).</summary>
    private const double Reach = 16;

    private static readonly Color Violet = Color.FromArgb(0xFF, 0x8C, 0x7A, 0xE6);
    private static readonly Color VioletEdge = Color.FromArgb(0xFF, 0xB9, 0xAD, 0xF2);
    private static readonly Color Porcelain = Color.FromArgb(0xFF, 0xE8, 0xED, 0xEA);
    private static readonly Color DotGround = Color.FromArgb(0xFF, 0x0B, 0x11, 0x16);

    private readonly Canvas grid = new();
    private readonly Canvas ink = new();
    private readonly Path over = new() { StrokeThickness = 1.5 };
    private readonly Path preampLine = new() { StrokeThickness = 1, StrokeDashArray = [3, 4] };
    private readonly TextBlock preampLabel = new();
    private readonly Path selArea = new() { StrokeThickness = 1 };
    private readonly Path area = new();
    private readonly Path lineR = new() { StrokeThickness = 1.75, StrokeDashArray = [3, 2.5], Opacity = 0.85, StrokeLineJoin = PenLineJoin.Round };
    private readonly Path lineL = new() { StrokeThickness = 2.2, StrokeLineJoin = PenLineJoin.Round };
    private readonly Line cross = new() { StrokeThickness = 1, StrokeDashArray = [1, 3] };
    private readonly Border readout = new() { CornerRadius = new CornerRadius(3), Padding = new Thickness(6, 2, 6, 3) };
    private readonly Run readHz = new();
    private readonly Run readDb = new();
    private readonly List<BandDot> dots = [];
    private readonly FontFamily font;
    private readonly FontFamily bold;
    private readonly Brush mist;
    private readonly Brush mistDim;

    private EqStore? store;
    private (double W, double H, int Range, string Lang) laidOut;
    private Point? hover;
    private Drag? drag;

    /// <summary>A point dragged: band <paramref name="Index"/> of preset <paramref name="Of"/>.</summary>
    private sealed record Drag(int Index, double Dx, double Dy, uint Pointer, string? Of)
    {
        public bool Moved { get; set; }
    }

    public EqCurveView()
    {
        var resources = Application.Current.Resources;
        font = (FontFamily)resources["BarlowRegular"];
        bold = (FontFamily)resources["BarlowSemiBold"];
        mist = (Brush)resources["MistBrush"];
        mistDim = (Brush)resources["MistDimBrush"];

        FlowDirection = FlowDirection.LeftToRight;
        // (A ground the pointer finds everywhere on the plot.)
        Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent);
        MinHeight = 200;

        over.Stroke = new SolidColorBrush(Color.FromArgb(0x2E, 0xE5, 0x62, 0x5E));
        preampLine.Stroke = new SolidColorBrush(Color.FromArgb(0x47, 0xFF, 0xFF, 0xFF));
        preampLabel.FontFamily = font;
        preampLabel.FontSize = 11;
        preampLabel.Foreground = mist;
        selArea.Fill = new SolidColorBrush(Color.FromArgb(0x12, 0xE8, 0xED, 0xEA));
        selArea.Stroke = new SolidColorBrush(Color.FromArgb(0x59, 0xE8, 0xED, 0xEA));
        lineR.Stroke = new SolidColorBrush(Violet);
        lineL.Stroke = new SolidColorBrush(Violet);
        cross.Stroke = new SolidColorBrush(Color.FromArgb(0x40, 0xFF, 0xFF, 0xFF));
        readout.Background = new SolidColorBrush(Color.FromArgb(0xD9, 0x0B, 0x11, 0x16));
        readDb.Foreground = new SolidColorBrush(VioletEdge);
        readout.Child = new TextBlock
        {
            FontFamily = font,
            FontSize = 12,
            Foreground = new SolidColorBrush(Porcelain),
            Inlines = { readHz, new Run { Text = "   " }, readDb },
        };

        foreach (var shape in new UIElement[] { over, preampLine, preampLabel, selArea, area, lineR, lineL, cross, readout })
        {
            shape.IsHitTestVisible = false;
            ink.Children.Add(shape);
        }
        grid.IsHitTestVisible = false;
        Children.Add(grid);
        Children.Add(ink);

        SizeChanged += (_, _) => Draw();
        PointerPressed += OnPressed;
        PointerMoved += OnMoved;
        PointerReleased += OnReleased;
        PointerCanceled += (_, _) => EndDrag();
        PointerCaptureLost += (_, _) => EndDrag();
        PointerExited += (_, _) =>
        {
            hover = null;
            DrawReadout();
        };
        PointerWheelChanged += OnWheel;
        DoubleTapped += OnDoubleTapped;
    }

    /// <summary>The editor it draws and edits.</summary>
    public EqStore? Store
    {
        get => store;
        set
        {
            store = value;
            Draw();
        }
    }

    /// <summary>The equalizer isn't heard (off for the output, or Compare): the curve is drawn faint.</summary>
    public bool Dim { get; set; }

    private double PlotW => Math.Max(10, ActualWidth - PadL - PadR);

    private CurveScale Axes => new(PlotW, ActualHeight, store?.Range ?? 12, PadT, PadB);

    private double X(double f) => PadL + Axes.X(f);

    /// <summary>Everything drawn again from the editor's draft.</summary>
    public void Draw()
    {
        if (store is null || ActualWidth <= 0 || ActualHeight <= 0)
        {
            return;
        }
        var s = store.Player.Strings;
        var scale = Axes;
        if (laidOut != (ActualWidth, ActualHeight, scale.Range, s.Locale.Code))
        {
            laidOut = (ActualWidth, ActualHeight, scale.Range, s.Locale.Code);
            DrawGrid(scale, s);
        }
        AutomationProperties.SetName(this, s.T("eq.editorLabel"));
        AutomationProperties.SetHelpText(this, s.T("eq.editorHelp"));

        if (store.Draft is not { } p)
        {
            foreach (var shape in new Path[] { over, preampLine, selArea, area, lineR, lineL })
            {
                shape.Data = null;
            }
            preampLabel.Visibility = Visibility.Collapsed;
            SetDots(null, s);
            return;
        }

        double w = PlotW;
        var freqs = EqMath.Logspace(EqMath.Lo, EqMath.Hi, EqMath.CurvePoints(w));
        var design = new EqDesign(p);
        double preamp = EqMath.EffectivePreamp(p);
        double[] gains = [EqMath.ChannelGainDb(p, 0, preamp), EqMath.ChannelGainDb(p, 1, preamp)];
        var shapeL = freqs.Select(f => design.Shape(f, 0)).ToArray();
        var shapeR = freqs.Select(f => design.Shape(f, 1)).ToArray();
        bool split = EqMath.IsSplit(p);
        double zero = scale.Y(0);

        lineL.Data = Polyline(freqs, shapeL, scale, null);
        lineR.Data = split ? Polyline(freqs, shapeR, scale, null) : null;
        area.Data = Polyline(freqs, shapeL, scale, zero);
        area.Fill = AreaFill(scale);

        // Where the curve and its preamp would pass full scale, in either channel: hatched.
        var hatch = new GeometryGroup();
        for (int i = 0; i < freqs.Length; i++)
        {
            if (shapeL[i] + gains[0] > 0.05 || shapeR[i] + gains[1] > 0.05)
            {
                double x = X(freqs[i]);
                hatch.Children.Add(new LineGeometry { StartPoint = new Point(x, PadT), EndPoint = new Point(x, ActualHeight - PadB) });
            }
        }
        over.Data = hatch.Children.Count > 0 ? hatch : null;

        if (Math.Abs(preamp) > 0.05)
        {
            double y = scale.Y(preamp);
            preampLine.Data = new LineGeometry { StartPoint = new Point(PadL, y), EndPoint = new Point(PadL + w, y) };
            preampLabel.Text = s.T("eq.preampTick", ("db", s.Signed(preamp)));
            preampLabel.Visibility = Visibility.Visible;
            preampLabel.Measure(new Size(double.PositiveInfinity, double.PositiveInfinity));
            Canvas.SetLeft(preampLabel, PadL + w - 6 - preampLabel.DesiredSize.Width);
            // (Above the line, as the mock has it; under it when the line is near the top.)
            Canvas.SetTop(preampLabel, y - 6 - preampLabel.DesiredSize.Height < PadT ? y + 3 : y - 4 - preampLabel.DesiredSize.Height);
        }
        else
        {
            preampLine.Data = null;
            preampLabel.Visibility = Visibility.Collapsed;
        }

        if (store.SelectedBand is int sel && sel < p.Bands.Count)
        {
            var band = p.Bands[sel];
            selArea.Data = Polyline(freqs, [.. freqs.Select(f => EqMath.BandDb(band, f, EqMath.DrawRate))], scale, zero);
        }
        else
        {
            selArea.Data = null;
        }

        double faint = Dim ? 0.35 : 1;
        lineL.Opacity = faint;
        lineR.Opacity = faint * 0.85;
        area.Opacity = faint;
        SetDots(p, s);
        DrawReadout();
    }

    private Brush AreaFill(CurveScale scale)
    {
        // The web's: strongest at the scale's ends, faint at 0 dB, over the plot's height.
        return new LinearGradientBrush
        {
            MappingMode = BrushMappingMode.Absolute,
            StartPoint = new Point(0, scale.Y(scale.Range)),
            EndPoint = new Point(0, scale.Y(-scale.Range)),
            GradientStops =
            {
                new GradientStop { Color = Color.FromArgb(0x52, 0x8C, 0x7A, 0xE6), Offset = 0 },
                new GradientStop { Color = Color.FromArgb(0x0A, 0x8C, 0x7A, 0xE6), Offset = 0.5 },
                new GradientStop { Color = Color.FromArgb(0x38, 0x8C, 0x7A, 0xE6), Offset = 1 },
            },
        };
    }

    /// <summary>The line through the points; closed down to <paramref name="closeAt"/> (the 0 dB line) for a fill.</summary>
    private PathGeometry Polyline(double[] freqs, double[] dbs, CurveScale scale, double? closeAt)
    {
        var segment = new PolyLineSegment();
        for (int i = 1; i < freqs.Length; i++)
        {
            segment.Points.Add(new Point(X(freqs[i]), scale.Y(dbs[i])));
        }
        if (closeAt is double z)
        {
            segment.Points.Add(new Point(X(freqs[^1]), z));
            segment.Points.Add(new Point(X(freqs[0]), z));
        }
        var figure = new PathFigure { StartPoint = new Point(X(freqs[0]), scale.Y(dbs[0])), IsClosed = closeAt is not null, IsFilled = closeAt is not null };
        figure.Segments.Add(segment);
        var geometry = new PathGeometry();
        geometry.Figures.Add(figure);
        return geometry;
    }

    /// <summary>The scale: a line every two steps of dB with its figure, a line at each labelled frequency with its figure under the plot.</summary>
    private void DrawGrid(CurveScale scale, Strings s)
    {
        grid.Children.Clear();
        var faint = new SolidColorBrush(Color.FromArgb(0x0F, 0xFF, 0xFF, 0xFF));
        var vertical = new SolidColorBrush(Color.FromArgb(0x0D, 0xFF, 0xFF, 0xFF));
        var zero = new SolidColorBrush(Color.FromArgb(0x24, 0xFF, 0xFF, 0xFF));
        double right = PadL + PlotW;
        int step = EqMath.DbStep(scale.Range) * 2;
        foreach (int db in EqMath.DbLines(scale.Range).Where(d => d % step == 0))
        {
            double y = Math.Round(scale.Y(db)) + 0.5;
            grid.Children.Add(new Line { X1 = PadL, X2 = right, Y1 = y, Y2 = y, Stroke = db == 0 ? zero : faint, StrokeThickness = 1 });
            var label = Tick(db > 0 ? $"+{db}" : db < 0 ? $"−{-db}" : "0");
            label.Measure(new Size(double.PositiveInfinity, double.PositiveInfinity));
            Canvas.SetLeft(label, PadL - 8 - label.DesiredSize.Width);
            Canvas.SetTop(label, y - label.DesiredSize.Height / 2 - 1);
            grid.Children.Add(label);
        }
        foreach (double f in EqMath.LabelHz)
        {
            double x = Math.Round(X(f)) + 0.5;
            grid.Children.Add(new Line { X1 = x, X2 = x, Y1 = PadT, Y2 = ActualHeight - PadB, Stroke = vertical, StrokeThickness = 1 });
            var label = Tick(s.HertzTick(f));
            label.Measure(new Size(double.PositiveInfinity, double.PositiveInfinity));
            Canvas.SetLeft(label, x - label.DesiredSize.Width / 2);
            Canvas.SetTop(label, ActualHeight - PadB + 7);
            grid.Children.Add(label);
        }
    }

    private TextBlock Tick(string text) => new() { Text = text, FontFamily = font, FontSize = 11, Foreground = mistDim };

    // MARK: The points

    /// <summary>A band's point: a ring with its number (L or R for a band on one channel), focusable, named for a screen reader.</summary>
    private sealed partial class BandDot : ContentControl
    {
        public readonly Ellipse Ring = new() { Width = DotR * 2, Height = DotR * 2, StrokeThickness = 1.6 };
        public readonly TextBlock Number = new() { FontSize = 11, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(0, 0, 0, 1) };

        public BandDot()
        {
            Width = DotR * 2;
            Height = DotR * 2;
            IsTabStop = true;
            UseSystemFocusVisuals = true;
            FocusVisualMargin = new Thickness(-3);
            CornerRadius = new CornerRadius(DotR + 3);
            IsHitTestVisible = false;
            HorizontalContentAlignment = HorizontalAlignment.Stretch;
            VerticalContentAlignment = VerticalAlignment.Stretch;
            Content = new Grid { Children = { Ring, Number } };
        }

        public int Index { get; set; }

        protected override AutomationPeer OnCreateAutomationPeer() => new DotPeer(this);
    }

    /// <summary>A point is a button to a screen reader (pressed while it is the chosen band).</summary>
    private sealed partial class DotPeer(BandDot owner) : FrameworkElementAutomationPeer(owner)
    {
        protected override AutomationControlType GetAutomationControlTypeCore() => AutomationControlType.Button;

        protected override string GetClassNameCore() => "EqBandPoint";

        protected override bool IsKeyboardFocusableCore() => true;
    }

    private void SetDots(EqPreset? p, Strings s)
    {
        int count = p?.Bands.Count ?? 0;
        while (dots.Count < count)
        {
            var dot = new BandDot();
            dot.Number.FontFamily = bold;
            dot.KeyDown += OnDotKey;
            dot.GotFocus += (sender, _) =>
            {
                if (store is not null && sender is BandDot d && store.SelectedBand != d.Index)
                {
                    store.SelectedBand = d.Index;
                }
            };
            dots.Add(dot);
            ink.Children.Add(dot);
        }
        for (int i = 0; i < dots.Count; i++)
        {
            var dot = dots[i];
            if (p is null || i >= count)
            {
                dot.Visibility = Visibility.Collapsed;
                continue;
            }
            var b = p.Bands[i];
            bool chosen = store?.SelectedBand == i;
            dot.Index = i;
            dot.Visibility = Visibility.Visible;
            var at = DotAt(b);
            Canvas.SetLeft(dot, at.X - DotR);
            Canvas.SetTop(dot, at.Y - DotR);
            dot.Ring.Fill = new SolidColorBrush(chosen ? Violet : DotGround);
            dot.Ring.Stroke = b.Enabled ? new SolidColorBrush(chosen ? VioletEdge : Porcelain) : mistDim;
            dot.Ring.StrokeDashArray = b.Enabled ? null : [2, 2];
            dot.Number.Text = b.Channels switch { BandChannels.Left => "L", BandChannels.Right => "R", _ => s.Num(i + 1) };
            dot.Number.Foreground = chosen ? new SolidColorBrush(Microsoft.UI.Colors.White) : b.Enabled ? new SolidColorBrush(Porcelain) : mistDim;
            dot.Opacity = Dim ? 0.35 : 1;
            AutomationProperties.SetName(dot, s.BandLabel(b, i));
            Canvas.SetZIndex(dot, chosen ? 2 : 1);
        }
    }

    private Point DotAt(EqBand b) =>
        new(X(Math.Clamp(b.Freq, EqMath.Lo, EqMath.Hi)), Axes.Y(EqMath.NodeDb(b)));

    /// <summary>The point under <paramref name="at"/>: the chosen one first, then the nearest within reach.</summary>
    private int? DotUnder(Point at)
    {
        if (store?.Draft is not { } p)
        {
            return null;
        }
        int? best = null;
        double bestD = Reach;
        for (int i = 0; i < p.Bands.Count; i++)
        {
            var c = DotAt(p.Bands[i]);
            double d = Math.Sqrt((c.X - at.X) * (c.X - at.X) + (c.Y - at.Y) * (c.Y - at.Y));
            if (d < bestD || (d <= Reach && i == store.SelectedBand))
            {
                best = i;
                bestD = d;
                if (i == store.SelectedBand)
                {
                    break;
                }
            }
        }
        return best;
    }

    /// <summary>Focuses the point of band <paramref name="i"/> (after a click on it, or a key that moved it).</summary>
    public void FocusDot(int i)
    {
        if (i >= 0 && i < dots.Count)
        {
            dots[i].Focus(FocusState.Programmatic);
        }
    }

    // MARK: The pointer

    private void OnPressed(object sender, PointerRoutedEventArgs e)
    {
        if (store?.Draft is not { } p)
        {
            return;
        }
        var at = e.GetCurrentPoint(this).Position;
        if (!e.GetCurrentPoint(this).Properties.IsLeftButtonPressed)
        {
            return;
        }
        if (DotUnder(at) is int i)
        {
            store.SelectedBand = i;
            FocusDot(i);
            var b = p.Bands[i];
            var c = DotAt(b);
            drag = new Drag(i, at.X - c.X, at.Y - c.Y, e.Pointer.PointerId, store.DraftOf);
            CapturePointer(e.Pointer);
            ProtectedCursor = InputSystemCursor.Create(InputSystemCursorShape.SizeAll);
        }
        else
        {
            store.SelectedBand = null;
        }
        e.Handled = true;
    }

    private void OnMoved(object sender, PointerRoutedEventArgs e)
    {
        var at = e.GetCurrentPoint(this).Position;
        if (drag is { } d && d.Of != store?.DraftOf)
        {
            // Another output's preset came up mid-drag (the one dragged was written as heard):
            // the drag is over, not carried to this one's band of the same number.
            drag = null;
            ReleasePointerCapture(e.Pointer);
        }
        if (drag is { } d2 && store?.Draft is { } p && d2.Index < p.Bands.Count && e.Pointer.PointerId == d2.Pointer)
        {
            var scale = Axes;
            var b = p.Bands[d2.Index];
            double freq = EqMath.RoundF(Math.Min(22000, Math.Max(10, scale.Fx(at.X - d2.Dx - PadL))));
            double? gain = b.Kind.HasGain() ? EqMath.RoundG(Math.Min(30, Math.Max(-30, scale.Dby(at.Y - d2.Dy)))) : null;
            d2.Moved = true;
            store.DragBand(d2.Index, freq, gain, final: false);
            e.Handled = true;
            return;
        }
        hover = at;
        ProtectedCursor = InputSystemCursor.Create(DotUnder(at) is not null ? InputSystemCursorShape.Hand : InputSystemCursorShape.Cross);
        DrawReadout();
    }

    private void OnReleased(object sender, PointerRoutedEventArgs e)
    {
        EndDrag();
        ReleasePointerCapture(e.Pointer);
    }

    private void EndDrag()
    {
        // (Commit writes only what the drag changed, and only on the preset it began on.)
        if (drag is { Moved: true } d && d.Of == store?.DraftOf)
        {
            store?.Commit();
        }
        drag = null;
    }

    private void OnWheel(object sender, PointerRoutedEventArgs e)
    {
        var point = e.GetCurrentPoint(this);
        if (store?.Draft is not { } p || DotUnder(point.Position) is not int i)
        {
            return;
        }
        int delta = point.Properties.MouseWheelDelta;
        if (delta == 0)
        {
            return;
        }
        // (The wheel away narrows the band, as the web's: Q up by 6 %.)
        double ratio = delta > 0 ? 1 / 1.06 : 1.06;
        store.SelectedBand = i;
        store.PatchBand(i, b => b with { Q = EqMath.PinchedQ(b.Q, ratio) });
        e.Handled = true;
    }

    private void OnDoubleTapped(object sender, DoubleTappedRoutedEventArgs e)
    {
        if (store?.Draft is null)
        {
            return;
        }
        var at = e.GetPosition(this);
        if (DotUnder(at) is not null)
        {
            return;
        }
        var scale = Axes;
        int range = scale.Range;
        store.AddBand(EqMath.RoundF(scale.Fx(at.X - PadL)), EqMath.RoundG(Math.Min(range, Math.Max(-range, scale.Dby(at.Y)))));
        if (store.SelectedBand is int i)
        {
            Draw();
            FocusDot(i);
        }
        e.Handled = true;
    }

    private void DrawReadout()
    {
        if (hover is not { } at || drag is not null || store?.Draft is not { } p || at.X < PadL || at.X > PadL + PlotW || at.Y < PadT || at.Y > ActualHeight - PadB)
        {
            cross.Visibility = Visibility.Collapsed;
            readout.Visibility = Visibility.Collapsed;
            return;
        }
        var s = store.Player.Strings;
        var scale = Axes;
        double f = scale.Fx(at.X - PadL);
        double db = EqMath.ResponseDb(p, f, 0);
        cross.X1 = cross.X2 = at.X;
        cross.Y1 = PadT;
        cross.Y2 = ActualHeight - PadB;
        cross.Visibility = Visibility.Visible;
        readHz.Text = s.Hertz(f);
        readDb.Text = $"{s.Signed(db)} {s.T("unit.db")}";
        readout.Visibility = Visibility.Visible;
        readout.Measure(new Size(double.PositiveInfinity, double.PositiveInfinity));
        bool flip = at.X > PadL + PlotW - 150;
        Canvas.SetLeft(readout, flip ? at.X - 8 - readout.DesiredSize.Width : at.X + 8);
        Canvas.SetTop(readout, PadT + 4);
    }

    // MARK: The keys

    private void OnDotKey(object sender, KeyRoutedEventArgs e)
    {
        if (sender is not BandDot dot || store?.Draft is not { } p || dot.Index >= p.Bands.Count)
        {
            return;
        }
        int i = dot.Index;
        var b = p.Bands[i];
        bool big = InputKeyboardSource.GetKeyStateForCurrentThread(VirtualKey.Shift).HasFlag(CoreVirtualKeyStates.Down);
        Func<EqBand, EqBand>? change = e.Key switch
        {
            VirtualKey.Right => x => x with { Freq = EqMath.SteppedF(x.Freq, true, big) },
            VirtualKey.Left => x => x with { Freq = EqMath.SteppedF(x.Freq, false, big) },
            VirtualKey.Up => b.Kind.HasGain() ? x => x with { Gain = EqMath.SteppedG(x.Gain, true, big) } : x => x with { Q = EqMath.SteppedQ(x.Q, true) },
            VirtualKey.Down => b.Kind.HasGain() ? x => x with { Gain = EqMath.SteppedG(x.Gain, false, big) } : x => x with { Q = EqMath.SteppedQ(x.Q, false) },
            VirtualKey.PageUp or (VirtualKey)221 => x => x with { Q = EqMath.SteppedQ(x.Q, true) },
            VirtualKey.PageDown or (VirtualKey)219 => x => x with { Q = EqMath.SteppedQ(x.Q, false) },
            _ => null,
        };
        if (change is not null)
        {
            store.PatchBand(i, change);
            e.Handled = true;
            return;
        }
        if (e.Key is VirtualKey.Delete or VirtualKey.Back)
        {
            store.RemoveBand(i);
            e.Handled = true;
        }
    }
}
