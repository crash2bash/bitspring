using BitSpring.Model;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;

namespace BitSpring.App.Pages;

/// <summary>What the playlists' dialogs share: the look (Theme/DialogLook.xaml), the title, the language's direction.</summary>
public abstract partial class BrandDialog : ContentDialog
{
    protected BrandDialog(Session session, string title, double width)
    {
        Session = session;
        Style = (Style)Application.Current.Resources["DefaultContentDialogStyle"];
        // (The switches, sliders and segments neutral, then the dialog's own fields over them.)
        Resources.MergedDictionaries.Add(new ResourceDictionary { Source = new Uri("ms-appx:///Theme/Neutral.xaml") });
        Resources.MergedDictionaries.Add(new ResourceDictionary { Source = new Uri("ms-appx:///Theme/DialogLook.xaml") });
        Resources["ContentDialogMaxWidth"] = width;
        Resources["ContentDialogMinWidth"] = width;
        Background = new SolidColorBrush(Windows.UI.Color.FromArgb(0xFF, 0x1B, 0x22, 0x27));
        FontFamily = Font("BarlowRegular");
        // (The words inside, the InfoBars' and the buttons' too, in Barlow: not the system's face.)
        Resources["ContentControlThemeFontFamily"] = Font("BarlowRegular");
        FlowDirection = Ui.FlowOf(S);
        Title = new TextBlock { Text = title, FontFamily = Font("CondensedSemiBold"), FontSize = 21 };
    }

    /// <summary>A line under the title ("II. Adagio, FLAC 24/96").</summary>
    protected void Subtitle(string text)
    {
        var line = Quiet(text, 13.5);
        line.Margin = new Thickness(0, 2, 0, 0);
        line.FontFamily = Font("BarlowRegular");
        line.FontWeight = Microsoft.UI.Text.FontWeights.Normal;
        Title = new StackPanel { Children = { new TextBlock { Text = ((TextBlock)Title).Text, FontFamily = Font("CondensedSemiBold"), FontSize = 21 }, line } };
    }

    protected Session Session { get; }

    protected Strings S => Session.Store.Strings;

    protected static FontFamily Font(string key) => (FontFamily)Application.Current.Resources[key];

    protected static Style StyleOf(string key) => (Style)Application.Current.Resources[key];

    /// <summary>A line of quiet words.</summary>
    protected static TextBlock Quiet(string text, double size = 13.5) => new()
    {
        Text = text,
        FontSize = size,
        Style = StyleOf("MistText"),
        TextWrapping = TextWrapping.WrapWholeWords,
    };
}

/// <summary>
/// A list pasted as text (Playlists.svelte's paste sheet): what it reads (one track a line, a
/// link, a path, a table), the name, the list. Import makes the playlist and opens it; a refusal
/// is said here and the dialog stays.
/// </summary>
public sealed partial class PlaylistPasteDialog : BrandDialog
{
    private readonly TextBox name = new();
    private readonly TextBox list = new() { AcceptsReturn = true, TextWrapping = TextWrapping.Wrap, Height = 220 };
    private readonly TextBlock error = new() { FontSize = 13, TextWrapping = TextWrapping.WrapWholeWords, Visibility = Visibility.Collapsed };
    private bool busy;

    public PlaylistPasteDialog(Session session)
        : base(session, session.Store.Strings.T("pl.paste"), 560)
    {
        var s = S;
        name.Header = s.T("pl.name");
        name.PlaceholderText = s.T("pl.importedName");
        list.Header = s.T("pl.trackList");
        list.PlaceholderText = "Ada Marlow — Ebb\nClara Voss — Glass Garden";
        ScrollViewer.SetVerticalScrollBarVisibility(list, ScrollBarVisibility.Auto);
        error.Foreground = (Brush)Application.Current.Resources["AlarmBrush"];
        Content = new StackPanel { Spacing = 12, Children = { Quiet(session.Playlists.PasteHint), name, list, error } };
        PrimaryButtonText = s.T("pl.importButton");
        CloseButtonText = s.T("pl.cancel");
        DefaultButton = ContentDialogButton.Primary;
        IsPrimaryButtonEnabled = false;
        list.TextChanged += (_, _) => IsPrimaryButtonEnabled = !busy && list.Text.Trim().Length > 0;
        PrimaryButtonClick += OnImport;
        Opened += (_, _) => list.Focus(FocusState.Programmatic);
    }

    /// <summary>Puts <paramref name="text"/> in the list (a look at the dialog with something in it).</summary>
    public void Fill(string text) => list.Text = text;

    private async void OnImport(ContentDialog sender, ContentDialogButtonClickEventArgs args)
    {
        args.Cancel = true;
        if (busy || list.Text.Trim().Length == 0)
        {
            return;
        }
        busy = true;
        IsPrimaryButtonEnabled = false;
        var playlists = Session.Playlists;
        playlists.HideError();
        bool ok = await playlists.ImportTextAsync(list.Text, name.Text);
        busy = false;
        if (ok)
        {
            Hide();
            return;
        }
        error.Text = playlists.Error ?? "";
        error.Visibility = Ui.ShownIf(error.Text);
        playlists.HideError();
        IsPrimaryButtonEnabled = list.Text.Trim().Length > 0;
    }
}

/// <summary>
/// A smart playlist's rules (SmartPlaylistEditor.svelte): its name, all or any of the rules, each
/// rule a field, a condition and a value (a choice for the quality check, nothing for yes/no), the
/// order, and at most so many tracks. Saved, the playlist opens with the tracks that match.
/// </summary>
public sealed partial class SmartDialog : BrandDialog
{
    private readonly SmartDraft draft;
    private readonly TextBox name = new();
    private readonly ComboBox match = new() { MinWidth = 180 };
    private readonly StackPanel rules = new() { Spacing = 8 };
    private readonly ComboBox sort = new() { MinWidth = 180 };
    private readonly CheckBox limited = new();
    private readonly NumberBox limit = new() { Minimum = 1, Maximum = 100000, SpinButtonPlacementMode = NumberBoxSpinButtonPlacementMode.Compact, Width = 120 };
    private readonly bool ratings;
    private bool busy;

    public SmartDialog(Session session, SmartDraft draft)
        : base(session, session.Store.Strings.T(draft.Id is null ? "sp.new" : "sp.edit"), 640)
    {
        this.draft = draft;
        ratings = session.Settings.Ratings;
        var s = S;
        name.Header = s.T("pl.name");
        name.Text = draft.Name;
        name.TextChanged += (_, _) => draft.Name = name.Text;

        match.Items.Add(s.T("sp.all"));
        match.Items.Add(s.T("sp.any"));
        match.SelectedIndex = draft.MatchAll ? 0 : 1;
        match.SelectionChanged += (_, _) => draft.MatchAll = match.SelectedIndex == 0;
        AutomationProperties.SetName(match, s.T("sp.match"));
        var matchRow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 10 };
        matchRow.Children.Add(new TextBlock { Text = s.T("sp.match"), VerticalAlignment = VerticalAlignment.Center, FontSize = 14 });
        matchRow.Children.Add(match);

        var add = new Button { Content = s.T("sp.add") };
        add.Click += (_, _) =>
        {
            draft.Add();
            ShowRules();
        };

        foreach (string key in Smart.SortsFor(ratings, draft.Sort))
        {
            sort.Items.Add(new ComboBoxItem { Content = s.T($"sp.sort.{key}"), Tag = key });
        }
        sort.SelectedItem = sort.Items.OfType<ComboBoxItem>().FirstOrDefault(i => (string)i.Tag == draft.Sort);
        sort.SelectionChanged += (_, _) =>
        {
            if (sort.SelectedItem is ComboBoxItem { Tag: string key })
            {
                draft.Sort = key;
            }
        };
        sort.Header = s.T("sp.sort");

        limited.Content = s.T("sp.limit");
        limited.IsChecked = draft.Limited;
        limited.Checked += (_, _) => Limit(true);
        limited.Unchecked += (_, _) => Limit(false);
        limit.Value = double.TryParse(draft.Limit, out double n) ? n : 100;
        limit.IsEnabled = draft.Limited;
        limit.ValueChanged += (_, _) => draft.Limit = double.IsNaN(limit.Value) ? "" : Math.Round(limit.Value).ToString(System.Globalization.CultureInfo.InvariantCulture);
        AutomationProperties.SetName(limit, s.T("sp.limit"));
        var limitRow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 10, Children = { limited, limit } };

        Content = new ScrollViewer
        {
            Content = new StackPanel
            {
                Spacing = 14,
                Children = { Quiet(s.T("sp.note")), name, matchRow, rules, add, sort, limitRow },
            },
        };
        PrimaryButtonText = s.T("pl.editDone");
        CloseButtonText = s.T("pl.cancel");
        DefaultButton = ContentDialogButton.Primary;
        PrimaryButtonClick += OnSave;
        ShowRules();
    }

    private void Limit(bool on)
    {
        draft.Limited = on;
        limit.IsEnabled = on;
    }

    /// <summary>The rules, one line each: field, condition, value, and the key that takes it out.</summary>
    private void ShowRules()
    {
        var s = S;
        rules.Children.Clear();
        var fields = Smart.FieldsFor(ratings, draft.Rows.Select(r => r.Rule).ToArray());
        foreach (var row in draft.Rows)
        {
            var line = new Grid { ColumnSpacing = 8 };
            line.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(170) });
            line.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(170) });
            line.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            line.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

            var field = Choice(s.T("sp.field"), fields.Select(f => (f, s.T($"sp.f.{f}"))), row.Field);
            field.SelectionChanged += (_, _) =>
            {
                if (field.SelectedItem is ComboBoxItem { Tag: string f } && f != row.Field)
                {
                    row.SetField(f);
                    ShowRules();
                }
            };
            var op = Choice(s.T("sp.condition"), Smart.Ops(row.Kind).Select(o => (o, s.T($"sp.op.{o}"))), row.Op);
            op.SelectionChanged += (_, _) =>
            {
                if (op.SelectedItem is ComboBoxItem { Tag: string o })
                {
                    row.SetOp(o);
                }
            };
            Grid.SetColumn(op, 1);
            line.Children.Add(field);
            line.Children.Add(op);

            if (row.Kind == SmartKind.Quality)
            {
                var value = Choice(s.T("sp.value"), Smart.Quality.Select(q => (q, s.T($"sp.q.{q}"))), row.Value);
                value.SelectionChanged += (_, _) =>
                {
                    if (value.SelectedItem is ComboBoxItem { Tag: string q })
                    {
                        row.SetValue(q);
                    }
                };
                Grid.SetColumn(value, 2);
                line.Children.Add(value);
            }
            else if (row.Kind != SmartKind.Flag)
            {
                var value = new TextBox { Text = row.Value, HorizontalAlignment = HorizontalAlignment.Stretch };
                AutomationProperties.SetName(value, s.T("sp.value"));
                if (row.Kind is SmartKind.Number or SmartKind.Days)
                {
                    value.InputScope = new Microsoft.UI.Xaml.Input.InputScope { Names = { new Microsoft.UI.Xaml.Input.InputScopeName(Microsoft.UI.Xaml.Input.InputScopeNameValue.Number) } };
                }
                // (Typed into the rule it was made for: a rule taken out meanwhile takes its words with it.)
                value.TextChanged += (_, _) => row.SetValue(value.Text);
                Grid.SetColumn(value, 2);
                line.Children.Add(value);
            }

            var remove = new Button
            {
                Content = new FontIcon { Glyph = "", FontSize = 12, Style = StyleOf("GlyphIcon") },
                Style = StyleOf("SubtleButtonStyle"),
                Width = 32,
                Height = 32,
                IsEnabled = draft.Rows.Count > 1,
            };
            AutomationProperties.SetName(remove, s.T("sp.remove"));
            ToolTipService.SetToolTip(remove, s.T("sp.remove"));
            remove.Click += (_, _) =>
            {
                draft.Remove(row);
                ShowRules();
            };
            Grid.SetColumn(remove, 3);
            line.Children.Add(remove);
            rules.Children.Add(line);
        }
    }

    private static ComboBox Choice(string name, IEnumerable<(string Key, string Label)> items, string picked)
    {
        var box = new ComboBox { HorizontalAlignment = HorizontalAlignment.Stretch };
        AutomationProperties.SetName(box, name);
        foreach (var (key, label) in items)
        {
            var item = new ComboBoxItem { Content = label, Tag = key };
            box.Items.Add(item);
            if (key == picked)
            {
                box.SelectedItem = item;
            }
        }
        return box;
    }

    private async void OnSave(ContentDialog sender, ContentDialogButtonClickEventArgs args)
    {
        args.Cancel = true;
        if (busy)
        {
            return;
        }
        busy = true;
        IsPrimaryButtonEnabled = false;
        try
        {
            await Session.Playlists.SaveSmartAsync(draft);
        }
        finally
        {
            busy = false;
            IsPrimaryButtonEnabled = true;
        }
        if (Session.Playlists.Error is null)
        {
            Hide();
        }
    }
}
