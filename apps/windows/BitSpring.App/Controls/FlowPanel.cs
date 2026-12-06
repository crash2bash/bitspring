using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Windows.Foundation;

namespace BitSpring.App.Controls;

/// <summary>
/// Its children side by side, each on its own width, going on to a new line where the room ends
/// (the web's <c>flex-wrap</c>): the equalizer's band fields, which run past a narrow window or
/// a long language's words. Every line's items are centred on the line's height. Right to left,
/// the framework mirrors it as it does any panel.
/// </summary>
public sealed partial class FlowPanel : Panel
{
    public static readonly DependencyProperty SpacingProperty =
        DependencyProperty.Register(nameof(Spacing), typeof(double), typeof(FlowPanel), new PropertyMetadata(8.0, (d, _) => ((FlowPanel)d).InvalidateMeasure()));

    public static readonly DependencyProperty LineSpacingProperty =
        DependencyProperty.Register(nameof(LineSpacing), typeof(double), typeof(FlowPanel), new PropertyMetadata(8.0, (d, _) => ((FlowPanel)d).InvalidateMeasure()));

    /// <summary>Between two items on a line.</summary>
    public double Spacing
    {
        get => (double)GetValue(SpacingProperty);
        set => SetValue(SpacingProperty, value);
    }

    /// <summary>Between two lines.</summary>
    public double LineSpacing
    {
        get => (double)GetValue(LineSpacingProperty);
        set => SetValue(LineSpacingProperty, value);
    }

    protected override Size MeasureOverride(Size availableSize)
    {
        var free = new Size(availableSize.Width, double.PositiveInfinity);
        foreach (var child in Children)
        {
            child.Measure(free);
        }
        var lines = Lines(availableSize.Width);
        double width = lines.Count == 0 ? 0 : lines.Max(l => l.Width);
        double height = lines.Sum(l => l.Height) + Math.Max(0, lines.Count - 1) * LineSpacing;
        return new Size(width, height);
    }

    protected override Size ArrangeOverride(Size finalSize)
    {
        double y = 0;
        foreach (var line in Lines(finalSize.Width))
        {
            double x = 0;
            foreach (var child in line.Items)
            {
                var size = child.DesiredSize;
                child.Arrange(new Rect(x, y + (line.Height - size.Height) / 2, size.Width, size.Height));
                x += size.Width + Spacing;
            }
            y += line.Height + LineSpacing;
        }
        return finalSize;
    }

    private sealed record Line(List<UIElement> Items, double Width, double Height);

    /// <summary>The children cut into lines no wider than <paramref name="room"/> (an item wider than it gets a line of its own).</summary>
    private List<Line> Lines(double room)
    {
        List<Line> lines = [];
        List<UIElement> items = [];
        double width = 0, height = 0;
        foreach (var child in Children)
        {
            if (child.Visibility == Visibility.Collapsed)
            {
                continue;
            }
            var size = child.DesiredSize;
            double next = items.Count == 0 ? size.Width : width + Spacing + size.Width;
            if (items.Count > 0 && next > room + 0.5)
            {
                lines.Add(new Line(items, width, height));
                items = [];
                next = size.Width;
                height = 0;
            }
            items.Add(child);
            width = next;
            height = Math.Max(height, size.Height);
        }
        if (items.Count > 0)
        {
            lines.Add(new Line(items, width, height));
        }
        return lines;
    }
}
