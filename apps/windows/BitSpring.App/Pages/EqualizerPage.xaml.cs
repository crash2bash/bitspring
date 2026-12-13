using System.ComponentModel;
using BitSpring.App.Controls;
using BitSpring.Model;
using CommunityToolkit.WinUI.Controls;
using Microsoft.UI.Input;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Shapes;
using Microsoft.Windows.Storage.Pickers;
using Windows.ApplicationModel.DataTransfer;
using Windows.System;
using Windows.UI.Core;

namespace BitSpring.App.Pages;

/// <summary>
/// The equalizer page over its model (<see cref="EqStore"/>, the player's EQ state under it).
/// What changes with the model is set here, in <see cref="Render"/>, each time the model says
/// something changed: the preset's bar and fields, the curve, the band table and the preset
/// list (the rows kept and only set again, so a drag redraws them sixty times a second for
/// little). The keys: Ctrl+Z and Ctrl+Y (or Ctrl+Shift+Z) undo and redo, and with a band chosen
/// the arrows move it and Delete removes it, wherever the focus is but in a field.
/// </summary>
public sealed partial class EqualizerPage : Page
{
    /// <summary>Narrower than this, the presets go under the editor.</summary>
    private const double NarrowAt = 960;

    private static readonly string[] PresetTypes = [".txt", ".cfg", ".json", ".csv", ".tsv", ".feq"];
    private static readonly string[] IrTypes = [".wav", ".flac", ".aif", ".aiff", ".caf"];

    private readonly Session session = Session.Current;
    private readonly List<TableRow> rows = [];
    private bool syncing;
    private bool balanceDragging;
    /// <summary>The preset the balance's drag began on.</summary>
    private string? balanceOf;
    private string menusIn = "";
    private string listShown = "";
    private bool dialogUp;

    public EqualizerPage()
    {
        InitializeComponent();
        Curve.Store = Eq;

        // A band's field is for the band chosen when it took the focus: the click that leaves it
        // may choose another (or none) first.
        foreach (var field in new[] { FreqField, GainField, QField })
        {
            field.Capture = () => new FieldOf(Eq.DraftOf, Chosen);
        }
        PreampField.Capture = () => new FieldOf(Eq.DraftOf, -1);
        FreqField.Committed += raw => Typed(raw, k: true, 10, 40000, v => PatchHeld(FreqField, b => b with { Freq = v }));
        FreqField.Stepped += (up, big) => PatchHeld(FreqField, b => b with { Freq = EqMath.SteppedF(b.Freq, up, big) });
        GainField.Committed += raw => Typed(raw, k: false, -30, 30, v => PatchHeld(GainField, b => b with { Gain = v }));
        GainField.Stepped += (up, big) => PatchHeld(GainField, b => b with { Gain = EqMath.SteppedG(b.Gain, up, big) });
        QField.Committed += raw => Typed(raw, k: false, 0.05, 50, v => PatchHeld(QField, b => b with { Q = v }));
        QField.Stepped += (up, _) => PatchHeld(QField, b => b with { Q = EqMath.SteppedQ(b.Q, up) });
        PreampField.Committed += raw => Typed(raw, k: false, -60, 30, v => Eq.PatchOf(HeldPreset(PreampField), p => p with { Preamp = v }));
        PreampField.Stepped += (up, big) => Eq.PatchOf(HeldPreset(PreampField), p => p with { Preamp = Math.Clamp(EqMath.RoundG(p.Preamp + (up ? 1 : -1) * (big ? 1 : 0.1)), -60, 30) });

        // The balance's drag: begun by the primary press, over at its release however it ends.
        BalanceSlider.AddHandler(PointerPressedEvent, new PointerEventHandler(OnBalancePressed), handledEventsToo: true);
        BalanceSlider.AddHandler(PointerReleasedEvent, new PointerEventHandler(OnBalanceLetGo), handledEventsToo: true);
        BalanceSlider.AddHandler(PointerCanceledEvent, new PointerEventHandler(OnBalanceLetGo), handledEventsToo: true);
        BalanceSlider.AddHandler(PointerExitedEvent, new PointerEventHandler(OnBalanceLeft), handledEventsToo: true);
        AddHandler(KeyDownEvent, new KeyEventHandler(OnPageKey), handledEventsToo: false);

        Loaded += (_, _) =>
        {
            Eq.PropertyChanged += OnModelChanged;
            Store.PropertyChanged += OnModelChanged;
            session.HeadphonesAsked += OnHeadphonesAsked;
            Render();
            _ = OpenAsync();
        };
        Unloaded += (_, _) =>
        {
            Eq.PropertyChanged -= OnModelChanged;
            Store.PropertyChanged -= OnModelChanged;
            session.HeadphonesAsked -= OnHeadphonesAsked;
        };
        SizeChanged += (_, e) =>
        {
            Fit(e.NewSize.Width);
            FitCurve();
        };
    }

    public PlayerStore Store => session.Store;

    public EqStore Eq => session.Eq;

    private Strings S => Store.Strings;

    /// <summary>The chosen band (−1: none, which the model's band edits take for nothing).</summary>
    private int Chosen => Eq.SelectedBand ?? -1;

    /// <summary>What a field stands for: band <paramref name="Band"/> (−1: the preset's own) of preset <paramref name="Preset"/>.</summary>
    internal sealed record FieldOf(string? Preset, int Band);

    /// <summary>A band field's edit, for the band (of the preset) it took the focus on.</summary>
    internal void PatchHeld(NumField field, Func<EqBand, EqBand> change)
    {
        if (field.Held is FieldOf of)
        {
            Eq.PatchBandOf(of.Preset, of.Band, change);
        }
    }

    private static string? HeldPreset(NumField field) => (field.Held as FieldOf)?.Preset;

    private async Task OpenAsync()
    {
        await Eq.OpenAsync();
        if (session.Options.Core == CoreChoice.Fake && session.Options.Section == StartOptions.EqualizerSection && Eq.Draft is { Bands.Count: > 4 } && Eq.SelectedBand is null)
        {
            // (The design mock has the fifth band chosen.)
            Eq.SelectedBand = 4;
        }
        OnHeadphonesAsked();
    }

    private void OnModelChanged(object? sender, PropertyChangedEventArgs e)
    {
        if (sender is PlayerStore && e.PropertyName is not (nameof(PlayerStore.Strings) or nameof(PlayerStore.Ir) or nameof(PlayerStore.Error) or nameof(PlayerStore.EqState)))
        {
            return;
        }
        Render();
    }

    // MARK: Layout

    /// <summary>Side by side when there is room; the presets under the editor when not. The curve keeps the mock's proportion.</summary>
    private void Fit(double width)
    {
        bool narrow = width < NarrowAt;
        SideColumn.Width = narrow ? new GridLength(0) : new GridLength(300);
        MainGrid.ColumnSpacing = narrow ? 0 : 32;
        Grid.SetRow(SidePanel, narrow ? 1 : 0);
        Grid.SetColumn(SidePanel, narrow ? 0 : 1);
        SidePanel.MaxWidth = narrow ? 520 : double.PositiveInfinity;
        SidePanel.HorizontalAlignment = narrow ? HorizontalAlignment.Left : HorizontalAlignment.Stretch;
    }

    private void OnPlotSized(object sender, SizeChangedEventArgs e) => FitCurve();

    /// <summary>
    /// The curve as tall as the mock has it for its width (0.44 of it, 220 to 360), but no taller
    /// than leaves the chosen band's fields in sight in a short window.
    /// </summary>
    private void FitCurve()
    {
        double byWidth = Plot.ActualWidth * 0.44;
        double byHeight = Scroller.ActualHeight > 0 ? Scroller.ActualHeight - 300 : byWidth;
        double h = Math.Clamp(Math.Round(Math.Min(byWidth, byHeight)), 220, 360);
        if (Math.Abs(Curve.Height - h) > 0.5)
        {
            Curve.Height = h;
        }
    }

    // MARK: From the model

    private void Render()
    {
        syncing = true;
        try
        {
            var s = S;
            SyncMenus(s);
            var eqs = Eq.Eqs;
            var d = Eq.Draft;
            bool empty = eqs is { Presets.Count: 0 };
            EmptyPanel.Visibility = Ui.Shown(empty);
            EditorPanel.Visibility = Ui.Shown(!empty && d is not null);

            ErrorText.Text = Eq.Error is { } error ? s.ErrorText(error) : "";
            ErrorText.Visibility = Ui.ShownIf(ErrorText.Text);
            NoteText.Text = Eq.Note is { } note ? s.EqNoteText(note) : "";
            NoteRow.Visibility = Ui.ShownIf(NoteText.Text);
            ToolTipService.SetToolTip(NoteText, NoteText.Text.Length > 0 ? NoteText.Text : null);

            SyncPresets(s, eqs);
            SyncIr(s);

            if (d is null || empty)
            {
                Curve.Draw();
                return;
            }

            // The bar.
            // (The switch is the output's own: kept on through its Bit-perfect mode, which only passes the EQ by.)
            OnSwitch.IsOn = Eq.Bound;
            OnSwitch.IsEnabled = Eq.Device.Length > 0;
            if (NameBox.FocusState == FocusState.Unfocused && NameBox.Text != d.Name)
            {
                NameBox.Text = d.Name;
            }
            ForText.Text = Eq.DeviceName is { } output ? s.ForOutput(output) : "";
            ToolTipService.SetToolTip(ForText, ForText.Text.Length > 0 ? ForText.Text : null);
            UndoKey.IsEnabled = Eq.CanUndo;
            RedoKey.IsEnabled = Eq.CanRedo;
            bool armed = Eq.ConfirmDelete;
            DeleteGlyph.Visibility = Ui.Hidden(armed);
            DeleteWord.Visibility = Ui.Shown(armed);
            string deleteName = armed ? s.T("eq.deleteConfirm", ("name", d.Name)) : s.T("eq.delete");
            AutomationProperties.SetName(DeleteKey, deleteName);
            ToolTipService.SetToolTip(DeleteKey, deleteName);

            // Compare, the phase, what it does.
            CompareKey.IsChecked = Eq.Bypass;
            CompareKey.IsEnabled = Eq.Heard;
            var phases = new[] { EqPhase.Minimum, EqPhase.Linear }
                .Select(ph => s.SplitHelp(s.T($"eq.phaseHelp.{Key(ph)}"))?.Name ?? s.T($"eq.phase.{Key(ph)}"))
                .ToList();
            SetSegments(PhaseRow, phases, d.Phase == EqPhase.Linear ? 1 : 0);
            string help = s.T(d.Phase == EqPhase.Linear ? "eq.phaseHelp.linear" : "eq.phaseHelp.minimum");
            StatusText.Text = Eq.Bound && !Eq.Heard ? s.T("bp.bypassed")
                : !Eq.Heard ? s.T("eq.offForDevice", ("device", s.DeviceLabel(Eq.DeviceName ?? "")))
                : Eq.Bypass ? s.T("eq.comparing")
                : s.SplitHelp(help)?.After ?? help;

            // The curve and its scale.
            Curve.Dim = !Eq.Heard || Eq.Bypass;
            Curve.Draw();
            SyncScale(s);
            ClipWarn.Visibility = Ui.Shown(EqMath.Clips(d));

            SyncBand(s, d);

            // The preamp and the balance.
            PreampField.Unit = s.T("unit.db");
            PreampField.Label = s.T("eq.preamp");
            PreampField.Show(s.Signed(EqMath.EffectivePreamp(d)));
            PreampField.CanType = !d.AutoPreamp;
            AutoKey.IsChecked = d.AutoPreamp;
            if (!balanceDragging && Math.Abs(BalanceSlider.Value - d.Balance) > 0.001)
            {
                BalanceSlider.Value = d.Balance;
            }
            BalanceText.Text = d.Balance == 0 ? s.T("eq.centre") : s.BalanceText(d.Balance);
            AutomationProperties.SetItemStatus(BalanceSlider, s.BalanceSpoken(d.Balance));

            // Below the fold.
            LayerRow.Visibility = Ui.Shown(d.Curve.Count > 0);
            LayerText.Text = s.Tn("eq.curveLayer", d.Curve.Count);
            NoBandsText.Visibility = Ui.Shown(d.Bands.Count == 0);
            TableScroller.Visibility = Ui.Shown(d.Bands.Count > 0);
            SyncTable(s, d);
        }
        finally
        {
            syncing = false;
        }
    }

    /// <summary>The scale's keys (±6, ±12, ±24 dB), the one shown lit.</summary>
    private void SyncScale(Strings s)
    {
        var resources = Application.Current.Resources;
        while (ScaleKeys.Children.Count < EqMath.Ranges.Count)
        {
            int range = EqMath.Ranges[ScaleKeys.Children.Count];
            var key = new Button
            {
                Style = (Style)resources["SubtleButtonStyle"],
                Height = 22,
                MinWidth = 30,
                Padding = new Thickness(6, 0, 6, 1),
                FontSize = 11.5,
                CornerRadius = new CornerRadius(4),
            };
            key.Click += (_, _) =>
            {
                Eq.Range = range;
                Render();
            };
            ScaleKeys.Children.Add(key);
        }
        for (int i = 0; i < EqMath.Ranges.Count; i++)
        {
            var key = (Button)ScaleKeys.Children[i];
            bool on = EqMath.Ranges[i] == Eq.Range;
            key.Content = $"±{s.Num(EqMath.Ranges[i])}";
            key.Foreground = (Brush)resources[on ? "PorcelainBrush" : "MistDimBrush"];
            key.Background = new SolidColorBrush(on ? Windows.UI.Color.FromArgb(0x1F, 0xFF, 0xFF, 0xFF) : Microsoft.UI.Colors.Transparent);
            AutomationProperties.SetName(key, $"{s.T("eq.range")} ±{s.Num(EqMath.Ranges[i])} {s.T("unit.db")}");
        }
    }

    private static string Key(EqPhase phase) => phase == EqPhase.Linear ? "linear" : "minimum";

    private static void SetSegments(Segmented row, List<string> words, int index)
    {
        if (row.ItemsSource is not List<string> shown || !shown.SequenceEqual(words))
        {
            row.ItemsSource = words;
        }
        if (row.SelectedIndex != index)
        {
            row.SelectedIndex = index;
        }
    }

    private static void SetChoices(ComboBox box, List<string> words, int index)
    {
        if (box.ItemsSource is not List<string> shown || !shown.SequenceEqual(words))
        {
            box.ItemsSource = words;
        }
        if (box.SelectedIndex != index)
        {
            box.SelectedIndex = index;
        }
    }

    private static List<string> KindWords(Strings s) => [.. EqKinds.All.Select(k => s.T($"eq.kind.{k.Key()}"))];

    private static List<string> ChannelWords(Strings s) => [.. EqKinds.Channels.Select(c => s.T($"eq.ch.{c.Key()}"))];

    private static List<string> SlopeWords(Strings s) => [.. EqMath.Slopes.Select(v => s.T("eq.slopeValue", ("db", s.Num(v))))];

    /// <summary>The chosen band's fields (the mock's band row), or how to choose one.</summary>
    private void SyncBand(Strings s, EqPreset d)
    {
        if (Eq.SelectedBand is not int i || i >= d.Bands.Count)
        {
            BandRow.Visibility = Visibility.Collapsed;
            BandHelp.Text = s.T("eq.editorHelp");
            BandHelp.Visibility = Ui.Shown(d.Bands.Count > 0);
            return;
        }
        var b = d.Bands[i];
        BandRow.Visibility = Visibility.Visible;
        BandHelp.Visibility = Visibility.Collapsed;
        BandNumber.Text = b.Channels switch { BandChannels.Left => "L", BandChannels.Right => "R", _ => s.Num(i + 1) };
        BandName.Text = s.T("eq.band", ("n", s.Num(i + 1)));
        SetChoices(KindBox, KindWords(s), EqKinds.All.ToList().IndexOf(b.Kind));
        SetChoices(ChannelsBox, ChannelWords(s), EqKinds.Channels.ToList().IndexOf(b.Channels));
        FreqField.Unit = s.T("unit.hz");
        FreqField.Label = s.T("eq.col.freq");
        FreqField.Show(s.PlainNum(b.Freq, 1));
        GainGroup.Visibility = Ui.Shown(b.Kind.HasGain());
        GainField.Unit = s.T("unit.db");
        GainField.Label = s.T("eq.col.gain");
        GainField.Show(s.Signed(b.Gain));
        SlopeGroup.Visibility = Ui.Shown(b.Kind.HasSlope());
        SetChoices(SlopeBox, SlopeWords(s), EqMath.Slopes.ToList().IndexOf(b.Slope));
        QGroup.Visibility = Ui.Shown(!b.Kind.HasSlope() || b.Slope == 12);
        QField.Unit = "";
        QField.Label = s.T("eq.col.q");
        QField.Show(s.PlainNum(b.Q, 3));
    }

    /// <summary>The menus' words (export formats, templates), set again when the language changes.</summary>
    private void SyncMenus(Strings s)
    {
        if (menusIn == s.Locale.Code && ExportMenu.Items.Count > 0)
        {
            return;
        }
        menusIn = s.Locale.Code;
        ExportMenu.Items.Clear();
        foreach (var format in EqKinds.Menu)
        {
            var item = new MenuFlyoutItem { Text = s.T($"eq.fmt.{format.Key()}"), Tag = format };
            item.Click += OnExport;
            ExportMenu.Items.Add(item);
        }
        ExportMenu.Items.Add(new MenuFlyoutSeparator());
        var copy = new MenuFlyoutItem { Text = s.T("eq.copy") };
        copy.Click += OnCopy;
        ExportMenu.Items.Add(copy);

        NewMenu.Items.Clear();
        NewMenu.Items.Add(new MenuFlyoutItem { Text = s.T("eq.newFrom"), IsEnabled = false });
        TemplateChips.Children.Clear();
        foreach (var template in EqTemplate.All)
        {
            var item = new MenuFlyoutItem { Text = s.T($"eq.tpl.{template.Key}"), Tag = template };
            item.Click += OnTemplate;
            NewMenu.Items.Add(item);
            var chip = new Button
            {
                Content = s.T($"eq.tpl.{template.Key}"),
                Tag = template,
                Style = (Style)Resources["WordKeyStyle"],
                CornerRadius = new CornerRadius(16),
                Padding = new Thickness(14, 0, 14, 1),
            };
            chip.Click += OnTemplate;
            TemplateChips.Children.Add(chip);
        }
    }

    // MARK: The preset list

    private void SyncPresets(Strings s, EqState? eqs)
    {
        var presets = eqs?.Presets ?? [];
        string? editId = Eq.EditId;
        bool heard = Eq.Heard;
        string shown = string.Join("\u0001", presets.Select(p => $"{p.Id}\u0002{p.Name}\u0002{s.PresetMeta(p.Preset)}")) + $"|{editId}|{heard}|{s.Locale.Code}";
        BackupKey.Visibility = Ui.Shown(presets.Count > 0);
        if (shown == listShown)
        {
            return;
        }
        listShown = shown;
        PresetList.Children.Clear();
        foreach (var p in presets)
        {
            bool current = p.Id == editId;
            PresetList.Children.Add(PresetRow(s, p, current, current && heard));
        }
    }

    private Button PresetRow(Strings s, StoredPreset p, bool current, bool playing)
    {
        string meta = s.PresetMeta(p.Preset);
        var grid = new Grid { ColumnSpacing = 10 };
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        var words = new StackPanel { VerticalAlignment = VerticalAlignment.Center };
        words.Children.Add(new TextBlock
        {
            Text = p.Name,
            FontFamily = (FontFamily)Application.Current.Resources["BarlowMedium"],
            FontSize = 14.5,
            Foreground = (Brush)Application.Current.Resources["PorcelainBrush"],
            TextTrimming = TextTrimming.CharacterEllipsis,
        });
        words.Children.Add(new TextBlock
        {
            Text = meta,
            FontSize = 13,
            Foreground = (Brush)Application.Current.Resources["MistBrush"],
            TextTrimming = TextTrimming.CharacterEllipsis,
        });
        grid.Children.Add(words);
        if (playing)
        {
            var live = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, VerticalAlignment = VerticalAlignment.Center };
            live.Children.Add(new Ellipse { Width = 7, Height = 7, Fill = (Brush)Application.Current.Resources["VioletBrush"], VerticalAlignment = VerticalAlignment.Center });
            live.Children.Add(new TextBlock { Text = s.T("eq.playing"), FontSize = 12.5, Foreground = (Brush)Application.Current.Resources["VioletBrush"] });
            Grid.SetColumn(live, 1);
            grid.Children.Add(live);
        }
        var host = new Grid();
        host.Children.Add(grid);
        if (current)
        {
            // The chosen row's mark, as Windows' lists draw it.
            host.Children.Add(new Rectangle
            {
                Width = 3,
                Height = 16,
                RadiusX = 1.5,
                RadiusY = 1.5,
                Margin = new Thickness(-14, 0, 0, 0),
                HorizontalAlignment = HorizontalAlignment.Left,
                VerticalAlignment = VerticalAlignment.Center,
                Fill = (Brush)Application.Current.Resources["PorcelainBrush"],
            });
        }
        var row = new Button
        {
            Content = host,
            Tag = p.Id,
            Style = (Style)Application.Current.Resources["SubtleButtonStyle"],
            HorizontalAlignment = HorizontalAlignment.Stretch,
            HorizontalContentAlignment = HorizontalAlignment.Stretch,
            Padding = new Thickness(14, 8, 12, 9),
            Background = current ? new SolidColorBrush(Windows.UI.Color.FromArgb(0x0F, 0xFF, 0xFF, 0xFF)) : new SolidColorBrush(Microsoft.UI.Colors.Transparent),
        };
        AutomationProperties.SetName(row, s.List(p.Name, meta, playing ? s.T("eq.playing") : null));
        row.Click += (_, _) => _ = Eq.ChooseAsync(p.Id);
        return row;
    }

    // MARK: The impulse response

    private void SyncIr(Strings s)
    {
        var ir = Store.Ir;
        IrLoadKey.Visibility = Ui.Shown(ir is null);
        IrRow.Visibility = Ui.Shown(ir is not null);
        if (ir is not null)
        {
            IrName.Text = ir.Name;
            ToolTipService.SetToolTip(IrName, ir.Name);
            IrMeta.Text = s.List(
                s.T(ir.Channels == 1 ? "eq.mono" : "eq.stereo"),
                s.T("eq.seconds", ("s", s.Num(ir.Seconds, 2))),
                $"{s.Num(ir.Rate / 1000)} {s.T("unit.khz")}");
        }
        // (The core's refusal of a file is the player's error, about the processing.)
        IrError.Text = Store.Error is { Key: "err.dsp" } e ? s.ErrorLine(e) : "";
        IrError.Visibility = Ui.ShownIf(IrError.Text);
    }

    // MARK: The band table

    private void SyncTable(Strings s, EqPreset d)
    {
        if (BandTable.Children.Count == 0)
        {
            BandTable.Children.Add(TableRow.Header());
        }
        // (The number columns as wide as their fields are in this language: "Hz" or "هرتز".)
        double freqWidth = NumField.WidthFor(TableRow.FreqRoom, s.T("unit.hz"));
        double gainWidth = NumField.WidthFor(TableRow.GainRoom, s.T("unit.db"));
        if (BandTable.Children[0] is Grid header)
        {
            TableRow.SetHeader(header, s);
            TableRow.Fit(header, freqWidth, gainWidth);
        }
        while (rows.Count < d.Bands.Count)
        {
            var row = new TableRow(this);
            rows.Add(row);
            BandTable.Children.Add(row.Root);
        }
        for (int i = 0; i < rows.Count; i++)
        {
            if (i < d.Bands.Count)
            {
                rows[i].Root.Visibility = Visibility.Visible;
                TableRow.Fit(rows[i].Root, freqWidth, gainWidth);
                rows[i].Show(s, d.Bands[i], i, Eq.SelectedBand == i);
            }
            else
            {
                rows[i].Root.Visibility = Visibility.Collapsed;
            }
        }
    }

    /// <summary>A band's row in the table (Equalizer.svelte's <c>tbody tr</c>): on, number, type, channels, frequency, gain, Q or slope, remove.</summary>
    private sealed class TableRow
    {
        public const double FreqRoom = 48;
        public const double GainRoom = 40;

        private static readonly double[] Widths = [36, 30, 136, 120, 100, 90, 196, 36];

        private readonly EqualizerPage page;
        private readonly CheckBox on = new() { MinWidth = 0, Padding = new Thickness(0), VerticalAlignment = VerticalAlignment.Center };
        private readonly TextBlock number = new() { VerticalAlignment = VerticalAlignment.Center, FontSize = 13 };
        private readonly ComboBox kind = new() { MinWidth = 0, Height = 32, HorizontalAlignment = HorizontalAlignment.Stretch, VerticalAlignment = VerticalAlignment.Center };
        private readonly ComboBox channels = new() { MinWidth = 0, Height = 32, HorizontalAlignment = HorizontalAlignment.Stretch, VerticalAlignment = VerticalAlignment.Center };
        private readonly NumField freq = new() { TextRoom = FreqRoom, HorizontalAlignment = HorizontalAlignment.Left };
        private readonly NumField gain = new() { TextRoom = GainRoom, HorizontalAlignment = HorizontalAlignment.Left };
        private readonly TextBlock noGain = new() { Text = "—", VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(12, 0, 0, 0) };
        private readonly ComboBox slope = new() { MinWidth = 0, Width = 120, Height = 32, VerticalAlignment = VerticalAlignment.Center };
        private readonly TextBlock qLabel = new() { Text = "Q", VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(2, 0, 0, 0) };
        private readonly NumField q = new() { TextRoom = 40 };
        private readonly Button remove;
        private int index;
        private bool setting;

        public TableRow(EqualizerPage page)
        {
            this.page = page;
            var resources = Application.Current.Resources;
            number.Foreground = (Brush)resources["MistDimBrush"];
            noGain.Foreground = (Brush)resources["MistDimBrush"];
            qLabel.Foreground = (Brush)resources["MistBrush"];
            remove = new Button
            {
                Width = 28,
                Height = 28,
                Style = (Style)resources["SubtleButtonStyle"],
                Content = new FontIcon { Glyph = "", FontSize = 11, Style = (Style)resources["GlyphIcon"] },
            };
            Root = Frame();
            Root.Padding = new Thickness(0, 3, 0, 3);
            Root.CornerRadius = new CornerRadius(4);
            Root.Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent);
            Place(on, 0);
            Place(number, 1);
            Place(kind, 2);
            Place(channels, 3);
            Place(freq, 4);
            var gainCell = new Grid { Children = { gain, noGain } };
            Place(gainCell, 5);
            var qCell = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, Children = { slope, qLabel, q } };
            Place(qCell, 6);
            Place(remove, 7);

            Root.AddHandler(UIElement.PointerPressedEvent, new PointerEventHandler((_, _) => Choose()), handledEventsToo: true);
            Root.GotFocus += (_, _) => Choose();
            on.Click += (_, _) => page.Eq.PatchBand(index, b => b with { Enabled = on.IsChecked == true });
            kind.SelectionChanged += (_, _) =>
            {
                if (!setting && kind.SelectedIndex >= 0)
                {
                    var k = EqKinds.All[kind.SelectedIndex];
                    page.Eq.PatchBand(index, b => b with { Kind = k });
                }
            };
            channels.SelectionChanged += (_, _) =>
            {
                if (!setting && channels.SelectedIndex >= 0)
                {
                    var c = EqKinds.Channels[channels.SelectedIndex];
                    page.Eq.PatchBand(index, b => b with { Channels = c });
                }
            };
            slope.SelectionChanged += (_, _) =>
            {
                if (!setting && slope.SelectedIndex >= 0)
                {
                    int v = EqMath.Slopes[slope.SelectedIndex];
                    page.Eq.PatchBand(index, b => b with { Slope = v });
                }
            };
            // (A row's fields are its band's; of the preset shown when they took the focus.)
            foreach (var field in new[] { freq, gain, q })
            {
                field.Capture = () => new FieldOf(page.Eq.DraftOf, index);
            }
            freq.Committed += raw => page.Typed(raw, k: true, 10, 40000, v => page.PatchHeld(freq, b => b with { Freq = v }));
            freq.Stepped += (up, big) => page.PatchHeld(freq, b => b with { Freq = EqMath.SteppedF(b.Freq, up, big) });
            gain.Committed += raw => page.Typed(raw, k: false, -30, 30, v => page.PatchHeld(gain, b => b with { Gain = v }));
            gain.Stepped += (up, big) => page.PatchHeld(gain, b => b with { Gain = EqMath.SteppedG(b.Gain, up, big) });
            q.Committed += raw => page.Typed(raw, k: false, 0.05, 50, v => page.PatchHeld(q, b => b with { Q = v }));
            q.Stepped += (up, _) => page.PatchHeld(q, b => b with { Q = EqMath.SteppedQ(b.Q, up) });
            remove.Click += (_, _) => page.Eq.RemoveBand(index);
        }

        public Grid Root { get; }

        private void Choose()
        {
            if (page.Eq.SelectedBand != index)
            {
                page.Eq.SelectedBand = index;
            }
        }

        private void Place(FrameworkElement element, int column)
        {
            Grid.SetColumn(element, column);
            Root.Children.Add(element);
        }

        private static Grid Frame()
        {
            var grid = new Grid { ColumnSpacing = 8 };
            foreach (double w in Widths)
            {
                grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(w) });
            }
            return grid;
        }

        /// <summary>The frequency and gain columns of <paramref name="row"/> (or the header) set to their fields' widths.</summary>
        public static void Fit(Grid row, double freqWidth, double gainWidth)
        {
            if (Math.Abs(row.ColumnDefinitions[4].Width.Value - freqWidth) > 0.5)
            {
                row.ColumnDefinitions[4].Width = new GridLength(freqWidth);
            }
            if (Math.Abs(row.ColumnDefinitions[5].Width.Value - gainWidth) > 0.5)
            {
                row.ColumnDefinitions[5].Width = new GridLength(gainWidth);
            }
        }

        public static Grid Header()
        {
            var grid = Frame();
            grid.Margin = new Thickness(0, 0, 0, 4);
            for (int c = 1; c < 7; c++)
            {
                var label = new TextBlock
                {
                    FontSize = 12.5,
                    Foreground = (Brush)Application.Current.Resources["MistDimBrush"],
                    TextTrimming = TextTrimming.CharacterEllipsis,
                };
                Grid.SetColumn(label, c);
                grid.Children.Add(label);
            }
            AutomationProperties.SetAccessibilityView(grid, Microsoft.UI.Xaml.Automation.Peers.AccessibilityView.Raw);
            return grid;
        }

        public static void SetHeader(Grid header, Strings s)
        {
            string[] words = ["#", s.T("eq.col.type"), s.T("eq.col.channels"), s.T("eq.col.freq"), s.T("eq.col.gain"), $"{s.T("eq.col.q")} / {s.T("eq.col.slope")}"];
            for (int i = 0; i < words.Length && i < header.Children.Count; i++)
            {
                ((TextBlock)header.Children[i]).Text = words[i];
            }
        }

        public void Show(Strings s, EqBand b, int i, bool chosen)
        {
            setting = true;
            try
            {
                index = i;
                string n = s.Num(i + 1);
                Root.Background = new SolidColorBrush(chosen ? Windows.UI.Color.FromArgb(0x10, 0xFF, 0xFF, 0xFF) : Microsoft.UI.Colors.Transparent);
                Root.Opacity = b.Enabled ? 1 : 0.6;
                on.IsChecked = b.Enabled;
                AutomationProperties.SetName(on, s.T("eq.bandOn", ("n", n)));
                number.Text = n;
                number.Foreground = (Brush)Application.Current.Resources[chosen ? "VioletBrush" : "MistDimBrush"];
                SetChoices(kind, KindWords(s), EqKinds.All.ToList().IndexOf(b.Kind));
                AutomationProperties.SetName(kind, s.T("eq.col.type"));
                SetChoices(channels, ChannelWords(s), EqKinds.Channels.ToList().IndexOf(b.Channels));
                AutomationProperties.SetName(channels, s.T("eq.col.channels"));
                freq.Unit = s.T("unit.hz");
                freq.Label = s.T("eq.col.freq");
                freq.Show(s.PlainNum(b.Freq, 1));
                bool hasGain = b.Kind.HasGain();
                gain.Visibility = Ui.Shown(hasGain);
                noGain.Visibility = Ui.Hidden(hasGain);
                gain.Unit = s.T("unit.db");
                gain.Label = s.T("eq.col.gain");
                gain.Show(s.Signed(b.Gain));
                slope.Visibility = Ui.Shown(b.Kind.HasSlope());
                SetChoices(slope, SlopeWords(s), EqMath.Slopes.ToList().IndexOf(b.Slope));
                AutomationProperties.SetName(slope, s.T("eq.col.slope"));
                bool hasQ = !b.Kind.HasSlope() || b.Slope == 12;
                q.Visibility = Ui.Shown(hasQ);
                qLabel.Visibility = Ui.Shown(hasQ);
                q.Label = s.T("eq.col.q");
                q.Show(s.PlainNum(b.Q, 3));
                string removeName = s.T("eq.removeBand", ("n", n));
                AutomationProperties.SetName(remove, removeName);
                ToolTipService.SetToolTip(remove, removeName);
            }
            finally
            {
                setting = false;
            }
        }
    }

    // MARK: Edits

    /// <summary>A number typed in a field, read as the web reads it, kept between <paramref name="lo"/> and <paramref name="hi"/>; an unreadable one changes nothing.</summary>
    private void Typed(string raw, bool k, double lo, double hi, Action<double> apply)
    {
        if (EqMath.ParseTyped(raw, k) is double v)
        {
            apply(Math.Clamp(v, lo, hi));
        }
    }

    private void OnSwitchToggled(object sender, RoutedEventArgs e)
    {
        if (!syncing && OnSwitch.IsOn != Eq.Bound)
        {
            _ = Eq.ToggleOnAsync();
        }
    }

    private void OnNameKey(object sender, KeyRoutedEventArgs e)
    {
        if (e.Key == VirtualKey.Enter)
        {
            Eq.Rename(NameBox.Text);
            NameBox.Text = Eq.Draft?.Name ?? NameBox.Text;
            NameBox.SelectAll();
            e.Handled = true;
        }
        else if (e.Key == VirtualKey.Escape)
        {
            NameBox.Text = Eq.Draft?.Name ?? "";
            NameBox.SelectAll();
            e.Handled = true;
        }
    }

    private void OnNameLeft(object sender, RoutedEventArgs e)
    {
        Eq.Rename(NameBox.Text);
        NameBox.Text = Eq.Draft?.Name ?? NameBox.Text;
    }

    private void OnUndo(object sender, RoutedEventArgs e) => Eq.Undo();

    private void OnRedo(object sender, RoutedEventArgs e) => Eq.Redo();

    private void OnDuplicate(object sender, RoutedEventArgs e)
    {
        if (Eq.Draft is { } d)
        {
            _ = Eq.DuplicateAsync(S.T("eq.copyName", ("name", d.Name)));
        }
    }

    private void OnDelete(object sender, RoutedEventArgs e) => _ = Eq.RemoveAsync();

    private void OnCompare(object sender, RoutedEventArgs e)
    {
        // (The key shows what the model says, once it has said it.)
        CompareKey.IsChecked = Eq.Bypass;
        _ = Eq.ToggleCompareAsync();
    }

    private void OnPhasePicked(object sender, SelectionChangedEventArgs e)
    {
        if (syncing || PhaseRow.SelectedIndex < 0 || Eq.Draft is not { } d)
        {
            return;
        }
        var phase = PhaseRow.SelectedIndex == 1 ? EqPhase.Linear : EqPhase.Minimum;
        if (d.Phase != phase)
        {
            Eq.Patch(p => p with { Phase = phase });
        }
    }

    private void OnKindPicked(object sender, SelectionChangedEventArgs e)
    {
        if (!syncing && KindBox.SelectedIndex >= 0)
        {
            var kind = EqKinds.All[KindBox.SelectedIndex];
            Eq.PatchBand(Chosen, b => b with { Kind = kind });
        }
    }

    private void OnChannelsPicked(object sender, SelectionChangedEventArgs e)
    {
        if (!syncing && ChannelsBox.SelectedIndex >= 0)
        {
            var channels = EqKinds.Channels[ChannelsBox.SelectedIndex];
            Eq.PatchBand(Chosen, b => b with { Channels = channels });
        }
    }

    private void OnSlopePicked(object sender, SelectionChangedEventArgs e)
    {
        if (!syncing && SlopeBox.SelectedIndex >= 0)
        {
            int slope = EqMath.Slopes[SlopeBox.SelectedIndex];
            Eq.PatchBand(Chosen, b => b with { Slope = slope });
        }
    }

    private void OnAuto(object sender, RoutedEventArgs e)
    {
        bool on = AutoKey.IsChecked == true;
        Eq.Patch(p => p with { AutoPreamp = on, Preamp = on ? p.Preamp : EqMath.RoundG(EqMath.EffectivePreamp(p)) });
    }

    private void OnBalanceMoved(object sender, RangeBaseValueChangedEventArgs e)
    {
        if (syncing || Eq.Draft is not { } d)
        {
            return;
        }
        if (balanceDragging && balanceOf != Eq.DraftOf)
        {
            // Another output's preset came up mid-drag: the drag was the other's (written as
            // heard), not this one's.
            return;
        }
        double v = e.NewValue;
        double b = Math.Abs(v) < 0.15 ? 0 : EqMath.RoundG(v);
        if (b != d.Balance)
        {
            // A drag is heard as it goes and written when let go; a key's step at once.
            Eq.Edit(d with { Balance = b }, final: !balanceDragging);
        }
    }

    private void OnBalancePressed(object sender, PointerRoutedEventArgs e)
    {
        var point = e.GetCurrentPoint(BalanceSlider);
        if (point.Properties.IsLeftButtonPressed)
        {
            balanceDragging = true;
            balanceOf = Eq.DraftOf;
        }
    }

    /// <summary>The press is over (let go, cancelled, its capture lost): what the drag changed is written.</summary>
    private void OnBalanceLetGo(object sender, PointerRoutedEventArgs e)
    {
        if (balanceDragging)
        {
            balanceDragging = false;
            if (balanceOf == Eq.DraftOf)
            {
                Eq.Commit();
            }
            Render();
        }
    }

    /// <summary>The pointer left the slider: a drag holding it goes on; a press without one (a tap that took nothing) is over.</summary>
    private void OnBalanceLeft(object sender, PointerRoutedEventArgs e)
    {
        if (BalanceSlider.PointerCaptures is not { Count: > 0 })
        {
            OnBalanceLetGo(sender, e);
        }
    }

    private void OnAddBand(object sender, RoutedEventArgs e)
    {
        Eq.AddBand();
        if (Eq.SelectedBand is int i)
        {
            Curve.FocusDot(i);
        }
    }

    private void OnRemoveCurve(object sender, RoutedEventArgs e) => Eq.Patch(p => p with { Curve = [] });

    private void OnDismissNote(object sender, RoutedEventArgs e) => Eq.DismissNote();

    private void OnTemplate(object sender, RoutedEventArgs e)
    {
        if ((sender as FrameworkElement)?.Tag is EqTemplate template)
        {
            string name = S.T($"eq.tpl.{template.Key}");
            _ = Eq.CreateAsync(template.Make(Eq.FreshName(name)));
        }
    }

    // MARK: Files, the clipboard, the dialogs

    private async void OnExport(object sender, RoutedEventArgs e)
    {
        if ((sender as FrameworkElement)?.Tag is EqFormat format)
        {
            await ExportAsync(format, all: false);
        }
    }

    private async void OnBackup(object sender, RoutedEventArgs e) => await ExportAsync(EqFormat.Hifi, all: true);

    private async Task ExportAsync(EqFormat format, bool all)
    {
        if (Eq.ExportIds(all).Count == 0)
        {
            return;
        }
        string name = Eq.ExportName(format, all);
        var picker = new FileSavePicker(session.Window)
        {
            SuggestedFileName = System.IO.Path.GetFileNameWithoutExtension(name),
            SuggestedStartLocation = PickerLocationId.DocumentsLibrary,
        };
        string ext = format.Ext();
        picker.FileTypeChoices.Add(ext.ToUpperInvariant(), ["." + ext]);
        var file = await picker.PickSaveFileAsync();
        if (file is not null)
        {
            await Eq.ExportFileAsync(format, all, file.Path);
        }
    }

    private void OnCopy(object sender, RoutedEventArgs e) =>
        _ = Eq.CopyTextAsync(text =>
        {
            var package = new DataPackage();
            package.SetText(text);
            Clipboard.SetContent(package);
        });

    private async void OnImportFile(object sender, RoutedEventArgs e)
    {
        var picker = new FileOpenPicker(session.Window) { ViewMode = PickerViewMode.List };
        picker.FileTypeChoices.Add(S.T("eq.title"), PresetTypes);
        var picked = await picker.PickMultipleFilesAsync();
        if (picked is { Count: > 0 })
        {
            await Eq.ImportFilesAsync(picked.Select(f => f.Path).ToArray());
        }
    }

    private async void OnLoadIr(object sender, RoutedEventArgs e)
    {
        var picker = new FileOpenPicker(session.Window) { ViewMode = PickerViewMode.List };
        picker.FileTypeChoices.Add(S.T("dialog.ir"), IrTypes);
        var picked = await picker.PickSingleFileAsync();
        if (picked is not null)
        {
            await Eq.SetIrAsync(picked.Path);
        }
    }

    private void OnClearIr(object sender, RoutedEventArgs e) => _ = Eq.SetIrAsync(null);

    private void OnImportPaste(object sender, RoutedEventArgs e) => _ = ShowAsync(new PasteDialog(session) { XamlRoot = XamlRoot });

    private void OnHeadphones(object sender, RoutedEventArgs e) => _ = ShowAsync(new HeadphonesDialog(session, "") { XamlRoot = XamlRoot });

    /// <summary>The headphone profiles were asked for elsewhere (the hint's Choose, --open=headphones): opened here, with the model typed in.</summary>
    private void OnHeadphonesAsked()
    {
        if (IsLoaded && XamlRoot is not null && !dialogUp && session.TakeHeadphones() is { } query)
        {
            _ = ShowAsync(new HeadphonesDialog(session, query) { XamlRoot = XamlRoot });
        }
    }

    private async Task ShowAsync(ContentDialog dialog)
    {
        if (dialogUp)
        {
            return;
        }
        dialogUp = true;
        try
        {
            await dialog.ShowAsync();
        }
        finally
        {
            dialogUp = false;
        }
    }

    // MARK: The keys

    private void OnPageKey(object sender, KeyRoutedEventArgs e)
    {
        if (e.OriginalSource is TextBox or ComboBox or ComboBoxItem or Slider || Eq.Draft is not { } d)
        {
            return;
        }
        bool ctrl = InputKeyboardSource.GetKeyStateForCurrentThread(VirtualKey.Control).HasFlag(CoreVirtualKeyStates.Down);
        bool shift = InputKeyboardSource.GetKeyStateForCurrentThread(VirtualKey.Shift).HasFlag(CoreVirtualKeyStates.Down);
        if (ctrl)
        {
            switch (e.Key)
            {
                case VirtualKey.Z when shift:
                case VirtualKey.Y:
                    Eq.Redo();
                    break;
                case VirtualKey.Z:
                    Eq.Undo();
                    break;
                default:
                    return;
            }
            e.Handled = true;
            return;
        }
        if (Eq.SelectedBand is not int i || i >= d.Bands.Count)
        {
            return;
        }
        var b = d.Bands[i];
        Func<EqBand, EqBand>? change = e.Key switch
        {
            VirtualKey.Right => x => x with { Freq = EqMath.SteppedF(x.Freq, true, shift) },
            VirtualKey.Left => x => x with { Freq = EqMath.SteppedF(x.Freq, false, shift) },
            VirtualKey.Up => b.Kind.HasGain() ? x => x with { Gain = EqMath.SteppedG(x.Gain, true, shift) } : x => x with { Q = EqMath.SteppedQ(x.Q, true) },
            VirtualKey.Down => b.Kind.HasGain() ? x => x with { Gain = EqMath.SteppedG(x.Gain, false, shift) } : x => x with { Q = EqMath.SteppedQ(x.Q, false) },
            _ => null,
        };
        if (change is not null)
        {
            Eq.PatchBand(i, change);
            e.Handled = true;
        }
        else if (e.Key == VirtualKey.Delete)
        {
            Eq.RemoveBand(i);
            e.Handled = true;
        }
    }
}
