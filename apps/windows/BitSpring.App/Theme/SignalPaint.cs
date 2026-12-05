using System.Numerics;
using BitSpring.Model;
using Microsoft.UI;
using Microsoft.UI.Composition;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Hosting;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Animation;
using Microsoft.UI.Xaml.Shapes;
using Windows.UI;

namespace BitSpring.App.Theme;

/// <summary>The brand's colours, for code (Brand.xaml has them for the XAML).</summary>
public static class Palette
{
    public static readonly Color Porcelain = Rgb(0xE8EDEA);
    public static readonly Color Mist = Rgb(0xB2BFC3);
    public static readonly Color MistDim = Rgb(0x7F9197);
    public static readonly Color Brass = Rgb(0xC9A45C);
    public static readonly Color Violet = Rgb(0x8C7AE6);
    public static readonly Color Alarm = Rgb(0xE5625E);
    public static readonly Color Ground = Rgb(0x0B1217);
    public static readonly Color Ink = Rgb(0x17130B);

    /// <summary>The colour of what plays: brass bit-perfect, violet processed, porcelain with nothing playing.</summary>
    public static Color Live(SignalState state) => state switch
    {
        SignalState.BitPerfect => Brass,
        SignalState.Processed => Violet,
        _ => Porcelain,
    };

    /// <summary>The lamp's colour (Display.svelte's <c>.lamp.*</c>): the alarm for an error or clipping, mist with no signal.</summary>
    public static Color Of(Tone tone) => tone switch
    {
        Tone.Ok => Brass,
        Tone.Dsp => Violet,
        Tone.Alarm => Alarm,
        _ => MistDim,
    };

    /// <summary>The top of the play key's face: the state's colour lifted a little (the mock's gradient).</summary>
    public static Color FaceTop(SignalState state) => state switch
    {
        SignalState.BitPerfect => Rgb(0xD6B26B),
        SignalState.Processed => Rgb(0x9B8BEC),
        _ => Rgb(0xF4F7F5),
    };

    /// <summary>The play key's sign: dark on brass and porcelain, white on violet.</summary>
    public static Color Glyph(SignalState state) => state == SignalState.Processed ? Colors.White : Ink;

    public static Color Rgb(uint rgb) => Color.FromArgb(0xFF, (byte)(rgb >> 16), (byte)(rgb >> 8), (byte)rgb);
}

/// <summary>
/// Recolours the app's shared signal brushes (Brand.xaml's <c>LiveBrush</c>, <c>ToneBrush</c>,
/// the play key's face and sign) when the signal changes, in one short cross-fade, so everything
/// painted with them (the seek bar, the current row, the selector's pill, the chain) turns
/// together. The Composition glows listening to <see cref="LiveChanged"/> follow in the same time.
/// </summary>
public sealed class SignalPaint
{
    /// <summary>How long the colours take to turn: the time of the system's control transitions, a touch longer for a change of meaning.</summary>
    public static readonly TimeSpan Turn = TimeSpan.FromMilliseconds(250);

    private readonly SolidColorBrush live;
    private readonly SolidColorBrush tone;
    private readonly SolidColorBrush glyph;
    private readonly GradientStop faceTop;
    private readonly GradientStop faceBottom;
    private Storyboard? running;
    private SignalState? shownState;
    private Tone? shownTone;

    public SignalPaint(ResourceDictionary resources)
    {
        live = (SolidColorBrush)resources["LiveBrush"];
        tone = (SolidColorBrush)resources["ToneBrush"];
        glyph = (SolidColorBrush)resources["PlayGlyphBrush"];
        var face = (LinearGradientBrush)resources["PlayFaceBrush"];
        faceTop = face.GradientStops[0];
        faceBottom = face.GradientStops[1];
    }

    /// <summary>The live colour changed (and whether to animate): for the glows drawn by Composition.</summary>
    public event Action<Color, bool>? LiveChanged;

    public Color LiveColor => live.Color;

    /// <summary>Shows <paramref name="state"/> and <paramref name="lamp"/>: at once the first time, then in a cross-fade.</summary>
    public void Show(SignalState state, Tone lamp)
    {
        if (state == shownState && lamp == shownTone)
        {
            return;
        }
        bool animate = shownState is not null;
        shownState = state;
        shownTone = lamp;
        running?.Stop();
        running = null;
        var targets = new (DependencyObject Target, string Property, Color To)[]
        {
            (live, "Color", Palette.Live(state)),
            (tone, "Color", Palette.Of(lamp)),
            (glyph, "Color", Palette.Glyph(state)),
            (faceTop, "Color", Palette.FaceTop(state)),
            (faceBottom, "Color", Palette.Live(state)),
        };
        if (!animate || !Motion.Enabled)
        {
            live.Color = Palette.Live(state);
            tone.Color = Palette.Of(lamp);
            glyph.Color = Palette.Glyph(state);
            faceTop.Color = Palette.FaceTop(state);
            faceBottom.Color = Palette.Live(state);
            LiveChanged?.Invoke(live.Color, false);
            return;
        }
        var board = new Storyboard();
        foreach (var (target, property, to) in targets)
        {
            var turn = new ColorAnimation
            {
                To = to,
                Duration = Turn,
                EasingFunction = new CubicEase { EasingMode = EasingMode.EaseInOut },
                // (Brushes are not composited properties: the change runs on the UI thread, which is what a colour is.)
                EnableDependentAnimation = true,
            };
            Storyboard.SetTarget(turn, target);
            Storyboard.SetTargetProperty(turn, property);
            board.Children.Add(turn);
        }
        running = board;
        board.Begin();
        LiveChanged?.Invoke(Palette.Live(state), true);
    }
}

/// <summary>Whether to animate: the system's "Animation effects" setting.</summary>
public static class Motion
{
    private static readonly Windows.UI.ViewManagement.UISettings System = new();

    public static bool Enabled => System.AnimationsEnabled;
}

/// <summary>
/// A soft coloured shadow under a shape (the play key's glow, the cover's depth): a Composition
/// <see cref="DropShadow"/> masked by the shape, drawn in a host element behind the content it
/// lights. The system's own shadow, so it costs nothing per frame.
/// </summary>
public sealed class Glow
{
    private readonly DropShadow shadow;
    private readonly Compositor compositor;

    private Glow(FrameworkElement host, Shape mask, Color color, float opacity, float blur, Vector2 offset)
    {
        var hostVisual = ElementCompositionPreview.GetElementVisual(host);
        compositor = hostVisual.Compositor;
        shadow = compositor.CreateDropShadow();
        shadow.BlurRadius = blur;
        shadow.Offset = new Vector3(offset, 0);
        shadow.Color = color;
        shadow.Opacity = opacity;
        shadow.Mask = mask.GetAlphaMask();
        var sprite = compositor.CreateSpriteVisual();
        sprite.Shadow = shadow;
        sprite.Size = new Vector2((float)host.ActualWidth, (float)host.ActualHeight);
        host.SizeChanged += (_, e) => sprite.Size = e.NewSize.ToVector2();
        ElementCompositionPreview.SetElementChildVisual(host, sprite);
    }

    /// <summary>
    /// A glow in <paramref name="host"/>, shaped by <paramref name="mask"/> (a shape filling the
    /// host, drawn under the content that sits over it): <paramref name="blur"/> wide,
    /// <paramref name="offset"/> down and across.
    /// </summary>
    public static Glow Under(FrameworkElement host, Shape mask, Color color, float opacity, float blur, Vector2 offset) =>
        new(host, mask, color, opacity, blur, offset);

    /// <summary>Turns the glow to <paramref name="color"/>, in <see cref="SignalPaint.Turn"/> when <paramref name="animate"/>.</summary>
    public void Recolor(Color color, bool animate)
    {
        if (!animate || !Motion.Enabled)
        {
            shadow.Color = color;
            return;
        }
        var turn = compositor.CreateColorKeyFrameAnimation();
        // (Straight across in RGB, as the brushes turn: through HSL, brass would pass by green.)
        turn.InterpolationColorSpace = CompositionColorSpace.Rgb;
        turn.InsertKeyFrame(1, color);
        turn.Duration = SignalPaint.Turn;
        shadow.StartAnimation("Color", turn);
    }
}
