using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using StarShape = Microsoft.UI.Xaml.Shapes.Path;

namespace BitSpring.App.Controls;

/// <summary>
/// A track's rating (Stars.svelte): five stars; star N gives N, the star that is the rating
/// already takes the stars away. Shown where the ratings are on (the settings' switch): the rows
/// of the lists (small) and the Now Playing screen (large). Left to right in every language.
/// </summary>
public sealed partial class StarsView : StackPanel
{
    public static readonly DependencyProperty ValueProperty =
        DependencyProperty.Register(nameof(Value), typeof(int), typeof(StarsView), new PropertyMetadata(0, (d, _) => ((StarsView)d).Paint()));

    public static readonly DependencyProperty PathProperty =
        DependencyProperty.Register(nameof(Path), typeof(string), typeof(StarsView), new PropertyMetadata(null));

    public static readonly DependencyProperty TitleProperty =
        DependencyProperty.Register(nameof(Title), typeof(string), typeof(StarsView), new PropertyMetadata("", (d, _) => ((StarsView)d).Words()));

    private const string Star = "M7 1.3l1.7 3.6 3.9.5-2.9 2.7.8 3.9L7 10.1 3.5 12l.8-3.9L1.4 5.4l3.9-.5z";

    private readonly List<(Button Key, StarShape Shape)> stars = [];
    private int hover;
    private bool large;

    public StarsView()
    {
        Orientation = Orientation.Horizontal;
        FlowDirection = FlowDirection.LeftToRight;
        Build();
        PointerExited += (_, _) => Hover(0);
    }

    /// <summary>The stars given, 0 to 5.</summary>
    public int Value
    {
        get => (int)GetValue(ValueProperty);
        set => SetValue(ValueProperty, value);
    }

    /// <summary>The file they are on.</summary>
    public string? Path
    {
        get => (string?)GetValue(PathProperty);
        set => SetValue(PathProperty, value);
    }

    /// <summary>The track's title, for its name to a screen reader ("Rating of …").</summary>
    public string Title
    {
        get => (string)GetValue(TitleProperty);
        set => SetValue(TitleProperty, value);
    }

    /// <summary>Stars a finger can hit (the player); the small ones are for the rows of a list.</summary>
    public bool Large
    {
        get => large;
        set
        {
            large = value;
            Build();
        }
    }

    private void Build()
    {
        Children.Clear();
        stars.Clear();
        for (int n = 1; n <= 5; n++)
        {
            int at = n;
            var shape = new StarShape
            {
                Data = (Geometry)Microsoft.UI.Xaml.Markup.XamlBindingHelper.ConvertValue(typeof(Geometry), Star),
                Width = 14,
                Height = 14,
                StrokeThickness = 1,
                StrokeLineJoin = PenLineJoin.Round,
            };
            var key = new Button
            {
                Content = new Viewbox { Width = large ? 19 : 13, Height = large ? 19 : 13, Child = shape },
                Width = large ? 30 : 17,
                Height = large ? 32 : 22,
                Padding = new Thickness(0),
                MinWidth = 0,
                Style = (Style)Application.Current.Resources["SubtleButtonStyle"],
            };
            key.PointerEntered += (_, _) => Hover(at);
            key.Click += (_, _) => Give(at);
            key.DoubleTapped += (_, e) => e.Handled = true;
            stars.Add((key, shape));
            Children.Add(key);
        }
        Paint();
        Words();
    }

    private void Hover(int n)
    {
        hover = n;
        Paint();
    }

    private void Give(int n)
    {
        if (Path is not { } path || Session.Current is not { } session)
        {
            return;
        }
        hover = 0;
        _ = session.Store.Marks.SetRatingAsync(path, n == Value ? 0 : n);
    }

    private void Paint()
    {
        int lit = hover > 0 ? hover : Value;
        var on = (Brush)Application.Current.Resources["PorcelainBrush"];
        var off = new SolidColorBrush(large ? Windows.UI.Color.FromArgb(0x55, 0xFF, 0xFF, 0xFF) : Windows.UI.Color.FromArgb(0x30, 0xFF, 0xFF, 0xFF));
        for (int i = 0; i < stars.Count; i++)
        {
            var brush = i < lit ? on : off;
            stars[i].Shape.Fill = brush;
            stars[i].Shape.Stroke = brush;
        }
        Words();
    }

    private void Words()
    {
        if (Session.Current is not { } session)
        {
            return;
        }
        var s = session.Store.Strings;
        AutomationProperties.SetName(this, s.T("rate.of", ("title", Title)));
        for (int i = 0; i < stars.Count; i++)
        {
            int n = i + 1;
            string label = n == Value ? s.T("rate.clear") : s.T("rate.give", ("n", s.Num(n)));
            AutomationProperties.SetName(stars[i].Key, label);
            if (n == Value)
            {
                ToolTipService.SetToolTip(stars[i].Key, label);
            }
        }
    }
}
