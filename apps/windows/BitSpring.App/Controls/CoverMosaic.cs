using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;

namespace BitSpring.App.Controls;

/// <summary>
/// A playlist's picture (Playlists.svelte's cover): four of its albums' covers in a square when it
/// has four albums, else its first one; a smart playlist without covers shows the smart sign, an
/// empty one the list sign.
/// </summary>
public sealed partial class CoverMosaic : Grid
{
    public static readonly DependencyProperty CoversProperty =
        DependencyProperty.Register(nameof(Covers), typeof(IReadOnlyList<string>), typeof(CoverMosaic), new PropertyMetadata(null, (d, _) => ((CoverMosaic)d).Build()));

    public static readonly DependencyProperty SmartProperty =
        DependencyProperty.Register(nameof(Smart), typeof(bool), typeof(CoverMosaic), new PropertyMetadata(false, (d, _) => ((CoverMosaic)d).Build()));

    /// <summary>The smart sign (the mock's sparkle), in a 16 square.</summary>
    private const string Sparkle = "M8 1.5l1.2 3.6 3.6 1.2-3.6 1.2L8 11.1 6.8 7.5 3.2 6.3l3.6-1.2zM12.6 10.4l.5 1.4 1.4.5-1.4.5-.5 1.4-.5-1.4-1.4-.5 1.4-.5z";

    private IReadOnlyList<string> shown = [];
    private bool shownSmart;
    private bool built;

    public CoverMosaic()
    {
        CornerRadius = new CornerRadius(4);
        SizeChanged += (_, e) =>
        {
            // (The sign is drawn to the size the picture gets.)
            if (Children.Count > 0 && Children[0] is Viewbox sign && e.NewSize.Width > 60)
            {
                sign.Width = sign.Height = Math.Round(e.NewSize.Width * 0.36);
            }
        };
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetAccessibilityView(this, Microsoft.UI.Xaml.Automation.Peers.AccessibilityView.Raw);
        Build();
    }

    public IReadOnlyList<string>? Covers
    {
        get => (IReadOnlyList<string>?)GetValue(CoversProperty);
        set => SetValue(CoversProperty, value);
    }

    public bool Smart
    {
        get => (bool)GetValue(SmartProperty);
        set => SetValue(SmartProperty, value);
    }

    private void Build()
    {
        // (A smart playlist shows its sign, as the mock's list has it: its covers change with the library.)
        IReadOnlyList<string> covers = Smart ? [] : Covers ?? [];
        if (built && shownSmart == Smart && shown.SequenceEqual(covers))
        {
            return;
        }
        built = true;
        shown = covers.ToArray();
        shownSmart = Smart;
        Children.Clear();
        RowDefinitions.Clear();
        ColumnDefinitions.Clear();
        Background = (Brush)Application.Current.Resources["CardFillBrush"];
        if (covers.Count >= 4)
        {
            RowDefinitions.Add(new RowDefinition());
            RowDefinitions.Add(new RowDefinition());
            ColumnDefinitions.Add(new ColumnDefinition());
            ColumnDefinitions.Add(new ColumnDefinition());
            for (int i = 0; i < 4; i++)
            {
                var cover = new CoverView { AlbumId = covers[i] };
                SetRow(cover, i / 2);
                SetColumn(cover, i % 2);
                Children.Add(cover);
            }
        }
        else if (covers.Count > 0)
        {
            Children.Add(new CoverView { AlbumId = covers[0] });
        }
        else if (Smart)
        {
            double side = ActualWidth > 60 ? Math.Round(ActualWidth * 0.36) : 18;
            Children.Add(new Viewbox
            {
                Width = side,
                Height = side,
                HorizontalAlignment = HorizontalAlignment.Center,
                VerticalAlignment = VerticalAlignment.Center,
                Child = new PathIcon
                {
                    Width = 16,
                    Height = 16,
                    Foreground = (Brush)Application.Current.Resources["MistBrush"],
                    Data = (Geometry)Microsoft.UI.Xaml.Markup.XamlBindingHelper.ConvertValue(typeof(Geometry), Sparkle),
                },
            });
        }
        else
        {
            Children.Add(new FontIcon
            {
                Glyph = "",
                FontSize = 16,
                Foreground = (Brush)Application.Current.Resources["MistDimBrush"],
                Style = (Style)Application.Current.Resources["GlyphIcon"],
            });
        }
        Children.Add(new Border
        {
            BorderBrush = (Brush)Application.Current.Resources["CoverEdgeBrush"],
            BorderThickness = new Thickness(1),
            CornerRadius = CornerRadius,
            IsHitTestVisible = false,
        });
        if (Children[^1] is Border edge && RowDefinitions.Count > 0)
        {
            SetRowSpan(edge, 2);
            SetColumnSpan(edge, 2);
        }
    }
}
