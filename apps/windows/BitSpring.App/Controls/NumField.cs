using Microsoft.UI.Input;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Windows.System;
using Windows.UI.Core;

namespace BitSpring.App.Controls;

/// <summary>
/// A number typed over, with its unit inside the field after it (the mock's <c>.field</c>: "500
/// Hz", "−1.8 dB"): the equalizer's frequency, gain, Q and preamp. A TextBox and not a
/// NumberBox, because what may be typed is the web editor's: "2k" for 2000 Hz, a comma or a point
/// for the decimals, a minus sign or a hyphen. What was typed goes to <see cref="Committed"/> on
/// Enter or when the field is left (the page reads it, and an unreadable one puts the value
/// back); Escape puts the value back; ↑ and ↓ step it (with Shift, further). The value shown
/// follows the model's (<see cref="Show"/>) except while it is being typed in. What the field
/// stands for (a band of a preset) is taken when it gets the focus (<see cref="Capture"/>, read
/// back as <see cref="Held"/>): what was typed goes there, even when another band was chosen by
/// the click that left the field.
/// </summary>
public sealed partial class NumField : Grid
{
    private readonly TextBox box;
    private readonly TextBlock unit;
    private string shown = "";
    /// <summary>The value the field showed when it took the focus (or last committed): what was typed is new if it differs.</summary>
    private string before = "";

    public NumField()
    {
        var resources = Application.Current.Resources;
        box = new TextBox
        {
            MinWidth = 0,
            Height = 32,
            MinHeight = 32,
            FontFamily = (FontFamily)resources["BarlowRegular"],
            FontSize = 14,
            IsSpellCheckEnabled = false,
            IsTextPredictionEnabled = false,
            VerticalContentAlignment = VerticalAlignment.Center,
            SelectionHighlightColor = new SolidColorBrush(Windows.UI.Color.FromArgb(0x66, 0xE8, 0xED, 0xEA)),
        };
        unit = new TextBlock
        {
            FontFamily = (FontFamily)resources["BarlowRegular"],
            FontSize = 12.5,
            Foreground = (Brush)resources["MistDimBrush"],
            HorizontalAlignment = HorizontalAlignment.Right,
            VerticalAlignment = VerticalAlignment.Center,
            Margin = new Thickness(0, 0, 10, 1),
            IsHitTestVisible = false,
        };
        Children.Add(box);
        Children.Add(unit);
        SetPadding();

        box.KeyDown += OnKeyDown;
        box.LostFocus += (_, _) => Commit();
        box.GotFocus += (_, _) =>
        {
            Held = Capture?.Invoke();
            before = shown;
            box.SelectAll();
        };
    }

    /// <summary>What was typed, on Enter or when the field is left, if it differs from what is shown.</summary>
    public event Action<string>? Committed;

    /// <summary>↑ (true) or ↓, with Shift (the second) for a bigger step.</summary>
    public event Action<bool, bool>? Stepped;

    /// <summary>Asked when the field takes the focus: what it stands for now (the page's band and preset).</summary>
    public Func<object?>? Capture { get; set; }

    /// <summary>What <see cref="Capture"/> answered when the field last took the focus: whom <see cref="Committed"/> and <see cref="Stepped"/> are for.</summary>
    public object? Held { get; private set; }

    /// <summary>The unit after the number ("Hz", "dB"); empty for none (Q).</summary>
    public string Unit
    {
        get => unit.Text;
        set
        {
            if (unit.Text != value)
            {
                unit.Text = value;
                SetPadding();
            }
        }
    }

    /// <summary>The room the number has (the field is that, its unit and their margins wide).</summary>
    public double TextRoom
    {
        get => textRoom;
        set
        {
            textRoom = value;
            SetPadding();
        }
    }

    private double textRoom = 44;

    /// <summary>How wide a field is with <paramref name="room"/> for its number and <paramref name="unit"/> after it.</summary>
    public static double WidthFor(double room, string unit) => 10 + room + UnitRoom(unit);

    /// <summary>The unit's width and its margins (none without one): measured, as units differ by language ("Hz", "هرتز").</summary>
    private static double UnitRoom(string unit)
    {
        if (unit.Length == 0)
        {
            return 8;
        }
        if (UnitRooms.TryGetValue(unit, out double known))
        {
            return known;
        }
        var probe = new TextBlock { Text = unit, FontSize = 12.5, FontFamily = (FontFamily)Application.Current.Resources["BarlowRegular"] };
        probe.Measure(new Windows.Foundation.Size(double.PositiveInfinity, double.PositiveInfinity));
        return UnitRooms[unit] = Math.Ceiling(probe.DesiredSize.Width) + 18;
    }

    private static readonly Dictionary<string, double> UnitRooms = [];

    /// <summary>The field's name, as a screen reader says it.</summary>
    public string Label
    {
        get => AutomationProperties.GetName(box);
        set => AutomationProperties.SetName(box, value);
    }

    /// <summary>Whether it can be typed in (the preamp while Auto sets it: no).</summary>
    public bool CanType
    {
        get => box.IsEnabled;
        set
        {
            box.IsEnabled = value;
            unit.Opacity = value ? 1 : 0.5;
        }
    }

    /// <summary>Being typed in: what the model says waits until it is left.</summary>
    public bool Editing => box.FocusState != FocusState.Unfocused;

    /// <summary>The value as the model has it now.</summary>
    public void Show(string text)
    {
        shown = text;
        if (!Editing && box.Text != text)
        {
            box.Text = text;
        }
    }

    private void SetPadding()
    {
        double room = UnitRoom(unit.Text);
        box.Padding = new Thickness(10, 5, room, 6);
        Width = 10 + textRoom + room;
    }

    private void Commit()
    {
        string typed = box.Text.Trim();
        if (typed != before)
        {
            Committed?.Invoke(typed);
        }
        // (A value the model took comes back through Show; one it didn't, the old one, is put back.)
        box.Text = shown;
        before = shown;
    }

    private void OnKeyDown(object sender, KeyRoutedEventArgs e)
    {
        switch (e.Key)
        {
            case VirtualKey.Enter:
                Commit();
                box.SelectAll();
                break;
            case VirtualKey.Escape:
                box.Text = before = shown;
                box.SelectAll();
                break;
            case VirtualKey.Up or VirtualKey.Down:
                if (box.Text.Trim() != before)
                {
                    Committed?.Invoke(box.Text.Trim());
                }
                bool shift = InputKeyboardSource.GetKeyStateForCurrentThread(VirtualKey.Shift).HasFlag(CoreVirtualKeyStates.Down);
                Stepped?.Invoke(e.Key == VirtualKey.Up, shift);
                box.Text = before = shown;
                box.SelectAll();
                break;
            default:
                return;
        }
        e.Handled = true;
    }
}
