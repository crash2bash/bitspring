using BitSpring.Model;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Windows.Foundation;

namespace BitSpring.App.Controls;

/// <summary>
/// The phone remote's code (<see cref="QrCode"/>, read from the core's picture of it), drawn by
/// XAML: its dark modules as one path on a light square, scaled to the control's size. Never
/// mirrored right to left (a mirrored code doesn't scan).
/// </summary>
public sealed partial class QrView : UserControl
{
    public static readonly DependencyProperty CodeProperty =
        DependencyProperty.Register(nameof(Code), typeof(QrCode), typeof(QrView), new PropertyMetadata(null, (d, _) => ((QrView)d).Draw()));

    private readonly Viewbox box = new() { Stretch = Stretch.Uniform };

    public QrView()
    {
        FlowDirection = FlowDirection.LeftToRight;
        Content = new Border
        {
            Background = new SolidColorBrush(Windows.UI.Color.FromArgb(0xFF, 0xE8, 0xED, 0xEA)),
            CornerRadius = new CornerRadius(6),
            Child = box,
        };
    }

    public QrCode? Code
    {
        get => (QrCode?)GetValue(CodeProperty);
        set => SetValue(CodeProperty, value);
    }

    private void Draw()
    {
        if (Code is not { } code)
        {
            box.Child = null;
            return;
        }
        var modules = new GeometryGroup { FillRule = FillRule.Nonzero };
        foreach (var m in code.Dark)
        {
            modules.Children.Add(new RectangleGeometry { Rect = new Rect(m.X, m.Y, m.Width, m.Height) });
        }
        var canvas = new Canvas { Width = code.Size, Height = code.Size };
        canvas.Children.Add(new Microsoft.UI.Xaml.Shapes.Path { Data = modules, Fill = new SolidColorBrush(Windows.UI.Color.FromArgb(0xFF, 0x11, 0x18, 0x1C)) });
        box.Child = canvas;
    }
}
