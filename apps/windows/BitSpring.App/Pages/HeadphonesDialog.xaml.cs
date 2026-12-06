using BitSpring.Model;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Documents;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Windows.System;

namespace BitSpring.App.Pages;

/// <summary>
/// The headphone profiles dialog (HeadphonePicker.svelte, the search HeadphoneSearch's). The
/// built-in models come first, then AutoEQ's catalog, asked of the core only now that the
/// dialog is open (it downloads it when it has none recent). ↑ and ↓ in the search move through
/// the list, Enter or Choose opens the model: picked at once when it has one measurement, else
/// its measurements are listed to choose from (Backspace or the arrow goes back). The profile
/// becomes a preset playing on the output, and the dialog closes.
/// </summary>
public sealed partial class HeadphonesDialog : ContentDialog
{
    private enum Catalog
    {
        Loading,
        Ready,
        Failed,
    }

    private readonly Session session;
    private IReadOnlyList<HeadphoneProfile> builtIn = [];
    private HeadphoneIndex index = new(Array.Empty<HeadphoneProfile>());
    private Catalog catalog = Catalog.Loading;
    private string? catalogError;
    private HeadphoneModel? chosen;
    private IReadOnlyList<HeadphoneModel> shown = [];
    private bool busy;
    private bool closed;

    public HeadphonesDialog(Session session, string query)
    {
        this.session = session;
        InitializeComponent();
        SearchBox.Text = query;
        SearchBox.SelectionStart = query.Length;
        Opened += (_, _) =>
        {
            SearchBox.Focus(FocusState.Programmatic);
            _ = LoadAsync();
        };
        Closed += (_, _) => closed = true;
        Models.SelectionChanged += (_, _) => Badge();
        Refresh();
    }

    public PlayerStore Store => session.Store;

    private EqStore Eq => session.Eq;

    private Strings S => Store.Strings;

    private async Task LoadAsync()
    {
        var (profiles, error) = await Eq.BuiltInProfilesAsync();
        if (closed)
        {
            return;
        }
        builtIn = profiles;
        if (error is not null)
        {
            ShowError(S.ErrorText(error));
        }
        if (catalog != Catalog.Ready)
        {
            index = new HeadphoneIndex(builtIn);
        }
        Refresh();
        await LoadCatalogAsync(refresh: false);
    }

    private async Task LoadCatalogAsync(bool refresh)
    {
        catalog = Catalog.Loading;
        catalogError = null;
        Refresh();
        try
        {
            var all = await Eq.CatalogAsync(refresh);
            if (closed)
            {
                return;
            }
            index = new HeadphoneIndex(builtIn, all);
            catalog = Catalog.Ready;
        }
        catch (Exception e)
        {
            if (closed)
            {
                return;
            }
            catalog = Catalog.Failed;
            catalogError = S.ErrorText(PlayerApi.EngineErrorOf(e));
        }
        Refresh();
    }

    private void ShowError(string? text)
    {
        ErrorText.Text = text ?? "";
        ErrorText.Visibility = Ui.ShownIf(text);
    }

    // MARK: The list

    /// <summary>The list, the line above it and what is missing, as the search and the catalog stand.</summary>
    private void Refresh()
    {
        var s = S;
        string query = SearchBox.Text.Trim();
        SearchBox.PlaceholderText = catalog == Catalog.Ready ? s.T("eq.hpSearchAll", ("n", s.Num(index.Models.Count))) : s.T("eq.hpSearch");
        ChosenHead.Visibility = Ui.Shown(chosen is not null);
        SearchHost.Visibility = Ui.Hidden(chosen is not null);

        Models.Items.Clear();
        if (chosen is { } model)
        {
            StatusText.Visibility = Visibility.Collapsed;
            ChosenName.Text = model.Name;
            AutomationProperties.SetName(Models, model.Name);
            for (int i = 0; i < model.Measures.Count; i++)
            {
                var m = model.Measures[i];
                Models.Items.Add(Row(new[] { (Text: m.Source, Hit: false) }, m.Rig, i == 0 ? s.T("eq.hpBest") : null, m.Source));
            }
            NoneText.Visibility = Visibility.Collapsed;
            OfflineRow.Visibility = Visibility.Collapsed;
            Models.SelectedIndex = model.Measures.Count > 0 ? 0 : -1;
            return;
        }

        var matches = index.Search(query);
        shown = matches.Take(HeadphoneIndex.Limit).ToArray();
        AutomationProperties.SetName(Models, s.T("eq.hpTitle"));
        string status = query.Length == 0 ? s.T("eq.hpPopular")
            : matches.Count > HeadphoneIndex.Limit ? s.T("eq.hpFirst", ("n", s.Num(HeadphoneIndex.Limit)), ("total", s.Num(matches.Count)))
            : matches.Count > 0 ? s.Tn("eq.hpFound", matches.Count)
            : "";
        if (catalog == Catalog.Loading)
        {
            status = s.Sentences(status, s.T("eq.hpLoading"));
        }
        StatusText.Text = status;
        StatusText.Visibility = Ui.ShownIf(status);
        foreach (var m in shown)
        {
            Models.Items.Add(Row(HeadphoneIndex.Pieces(m.Name, query), Meta(s, m), null, m.Name));
        }
        Models.SelectedIndex = shown.Count > 0 ? 0 : -1;
        Badge();

        NoneText.Text = query.Length > 0 && matches.Count == 0
            ? s.Sentences(s.T("eq.hpNone", ("q", query)), catalog != Catalog.Ready ? s.T("eq.hpNoneOffline") : null)
            : "";
        NoneText.Visibility = Ui.ShownIf(NoneText.Text);
        OfflineText.Text = catalog == Catalog.Failed ? s.Sentences(s.T("eq.hpOffline"), catalogError) : "";
        OfflineRow.Visibility = Ui.ShownIf(OfflineText.Text);
        IsPrimaryButtonEnabled = !busy && Models.Items.Count > 0;
    }

    private static string Meta(Strings s, HeadphoneModel m) =>
        m.Measures.Count > 1 ? s.Tn("eq.hpMeasures", m.Measures.Count) : m.Measures.FirstOrDefault()?.Source ?? "";

    /// <summary>A row: the name (the parts typed marked), what is under it, a badge at its end.</summary>
    private static Grid Row(IReadOnlyList<(string Text, bool Hit)> name, string? meta, string? badge, string spoken)
    {
        var resources = Application.Current.Resources;
        var grid = new Grid { Padding = new Thickness(8, 6, 4, 7), ColumnSpacing = 12 };
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        var words = new StackPanel { VerticalAlignment = VerticalAlignment.Center };
        var title = new TextBlock { FontSize = 14.5, TextTrimming = TextTrimming.CharacterEllipsis, Foreground = (Brush)resources["PorcelainBrush"] };
        foreach (var (text, hit) in name)
        {
            title.Inlines.Add(new Run { Text = text, FontFamily = (FontFamily)resources[hit ? "BarlowSemiBold" : "BarlowRegular"] });
        }
        words.Children.Add(title);
        if (!string.IsNullOrEmpty(meta))
        {
            words.Children.Add(new TextBlock { Text = meta, FontSize = 13, Foreground = (Brush)resources["MistBrush"], Margin = new Thickness(0, 1, 0, 0) });
        }
        grid.Children.Add(words);
        var tag = new Border
        {
            Padding = new Thickness(8, 2, 8, 3),
            CornerRadius = new CornerRadius(4),
            Background = new SolidColorBrush(Windows.UI.Color.FromArgb(0x12, 0xFF, 0xFF, 0xFF)),
            VerticalAlignment = VerticalAlignment.Center,
            Visibility = Ui.ShownIf(badge),
            Child = new TextBlock { Text = badge ?? "", FontSize = 12.5, Foreground = (Brush)resources["MistBrush"] },
        };
        Grid.SetColumn(tag, 1);
        grid.Children.Add(tag);
        AutomationProperties.SetName(grid, string.Join(", ", new[] { spoken, meta, badge }.Where(t => !string.IsNullOrEmpty(t))));
        return grid;
    }

    /// <summary>The chosen model's badge: whose measurement is recommended (the first, by the rigs' standing).</summary>
    private void Badge()
    {
        if (chosen is not null)
        {
            return;
        }
        var s = S;
        for (int i = 0; i < Models.Items.Count; i++)
        {
            if (Models.Items[i] is Grid { Children: [_, Border tag] } && i < shown.Count)
            {
                bool on = i == Models.SelectedIndex && shown[i].Measures.Count > 0;
                ((TextBlock)tag.Child).Text = on ? $"{s.T("eq.hpBest")}: {shown[i].Measures[0].Source}" : "";
                tag.Visibility = Ui.Shown(on);
            }
        }
    }

    // MARK: Choosing

    private void OnSearchChanged(object sender, TextChangedEventArgs e)
    {
        PlaceGlyph();
        if (chosen is null)
        {
            Refresh();
        }
    }

    private void OnSearchFocus(object sender, RoutedEventArgs e) => PlaceGlyph();

    /// <summary>The magnifier beside the field's own clear key (there while it is focused with text), not under it.</summary>
    private void PlaceGlyph()
    {
        bool clearing = SearchBox.FocusState != FocusState.Unfocused && SearchBox.Text.Length > 0;
        SearchGlyph.Margin = new Thickness(0, 0, clearing ? 42 : 12, 0);
        SearchBox.Padding = new Thickness(12, 7, clearing ? 30 : 36, 6);
    }

    private void OnSearchKey(object sender, KeyRoutedEventArgs e)
    {
        int count = Models.Items.Count;
        switch (e.Key)
        {
            case VirtualKey.Down or VirtualKey.Up when count > 0:
                Models.SelectedIndex = (Math.Max(Models.SelectedIndex, 0) + (e.Key == VirtualKey.Down ? 1 : count - 1)) % count;
                Models.ScrollIntoView(Models.SelectedItem);
                Badge();
                break;
            case VirtualKey.Enter:
                _ = OpenAsync(Models.SelectedIndex);
                break;
            default:
                return;
        }
        e.Handled = true;
    }

    private void OnModelClick(object sender, ItemClickEventArgs e)
    {
        int i = Models.Items.IndexOf(e.ClickedItem);
        Models.SelectedIndex = i;
        Badge();
        _ = OpenAsync(i);
    }

    private void OnChoose(ContentDialog sender, ContentDialogButtonClickEventArgs args)
    {
        args.Cancel = true;
        _ = OpenAsync(Models.SelectedIndex);
    }

    private void OnBack(object sender, RoutedEventArgs e) => Back();

    private void Back()
    {
        chosen = null;
        Refresh();
        SearchBox.Focus(FocusState.Programmatic);
    }

    private void OnRetry(object sender, RoutedEventArgs e) => _ = LoadCatalogAsync(refresh: true);

    /// <summary>Row <paramref name="i"/>: a measurement picked, or a model opened (picked at once with one measurement).</summary>
    private async Task OpenAsync(int i)
    {
        if (i < 0 || busy)
        {
            return;
        }
        if (chosen is { } model)
        {
            if (i < model.Measures.Count)
            {
                await PickAsync(model, model.Measures[i]);
            }
            return;
        }
        if (i >= shown.Count)
        {
            return;
        }
        var m = shown[i];
        if (m.Measures.Count == 1)
        {
            await PickAsync(m, m.Measures[0]);
            return;
        }
        chosen = m;
        Refresh();
        Models.Focus(FocusState.Programmatic);
    }

    private async Task PickAsync(HeadphoneModel model, HeadphoneMeasure measure)
    {
        busy = true;
        IsPrimaryButtonEnabled = false;
        ShowError(null);
        try
        {
            await Eq.AddProfileAsync(model.Name, measure.Index, measure.Source);
            Hide();
        }
        catch (Exception e)
        {
            ShowError(S.ErrorText(PlayerApi.EngineErrorOf(e)));
        }
        finally
        {
            busy = false;
            if (!closed)
            {
                IsPrimaryButtonEnabled = Models.Items.Count > 0;
            }
        }
    }

    protected override void OnKeyDown(KeyRoutedEventArgs e)
    {
        // Backspace in the measurements (not in the search) goes back to the models; so does Escape.
        if (chosen is not null && e.Key is VirtualKey.Back or VirtualKey.Escape)
        {
            Back();
            e.Handled = true;
            return;
        }
        base.OnKeyDown(e);
    }
}
