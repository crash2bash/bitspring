using System.ComponentModel;
using BitSpring.Model;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Windows.System;

namespace BitSpring.App.Controls;

/// <summary>
/// "Add to playlist" from anywhere (AddToPlaylist.svelte, PlaylistPicker.svelte): a flyout by the
/// key pressed, with what is added, the playlists (a tick where the one track is in already:
/// picked again, it comes out), a search when there are many, and a new playlist made of it.
/// </summary>
public static class PlaylistPickerFlyout
{
    /// <summary>Opens the picker for <paramref name="entries"/> by <paramref name="target"/>.</summary>
    public static Flyout? Show(FrameworkElement target, IReadOnlyList<PlaylistEntry> entries, string title, string? subtitle = null, bool inWindow = false)
    {
        var session = Session.Current;
        if (entries.Count == 0)
        {
            return null;
        }
        var picker = new PlaylistPicker(session);
        var flyout = new Flyout
        {
            Content = picker,
            Placement = FlyoutPlacementMode.BottomEdgeAlignedLeft,
            ShouldConstrainToRootBounds = inWindow,
        };
        var presenter = new Style(typeof(FlyoutPresenter)) { BasedOn = (Style)Application.Current.Resources["DefaultFlyoutPresenterStyle"] };
        presenter.Setters.Add(new Setter(FrameworkElement.MaxWidthProperty, 420));
        presenter.Setters.Add(new Setter(Control.PaddingProperty, new Thickness(16, 14, 16, 14)));
        flyout.FlyoutPresenterStyle = presenter;
        picker.Done += flyout.Hide;
        PlaylistPick? mine = null;
        flyout.Closed += (_, _) =>
        {
            picker.Detach();
            if (session.Playlists.Picking == mine)
            {
                session.Playlists.ClosePicker();
            }
        };
        _ = session.Playlists.PickAsync(entries, title, subtitle);
        mine = session.Playlists.Picking;
        flyout.ShowAt(target);
        return flyout;
    }
}

/// <summary>The picker's content (see <see cref="PlaylistPickerFlyout"/>), made in code: it is small, and its rows change with the search.</summary>
public sealed partial class PlaylistPicker : UserControl
{
    /// <summary>The search shows from this many playlists on.</summary>
    private const int SearchFrom = 7;

    private readonly Session session;
    private readonly TextBlock title = new() { FontFamily = Font("BarlowSemiBold"), FontSize = 15, TextTrimming = TextTrimming.CharacterEllipsis };
    private readonly TextBlock subtitle = new() { FontSize = 13, TextTrimming = TextTrimming.CharacterEllipsis };
    private readonly TextBox search = new();
    private readonly StackPanel rows = new() { Spacing = 2 };
    private readonly ProgressRing waiting = new() { Width = 20, Height = 20, IsActive = true, Margin = new Thickness(0, 8, 0, 8) };
    private readonly TextBlock error = new() { FontSize = 13, TextWrapping = TextWrapping.WrapWholeWords, Visibility = Visibility.Collapsed };
    private readonly Button newKey = new();
    private readonly StackPanel newRow = new() { Orientation = Orientation.Horizontal, Spacing = 8, Visibility = Visibility.Collapsed };
    private readonly TextBox newName = new() { Width = 220 };
    private readonly Button create = new();

    public PlaylistPicker(Session session)
    {
        this.session = session;
        FlowDirection = Ui.FlowOf(session.Store.Strings);
        FontFamily = Font("BarlowRegular");
        subtitle.Style = (Style)Application.Current.Resources["MistText"];
        error.Foreground = (Brush)Application.Current.Resources["AlarmBrush"];
        search.TextChanged += (_, _) => Playlists.PickQuery = search.Text;
        newKey.Style = (Style)Application.Current.Resources["SubtleButtonStyle"];
        newKey.Padding = new Thickness(8, 6, 8, 6);
        newKey.HorizontalAlignment = HorizontalAlignment.Stretch;
        newKey.HorizontalContentAlignment = HorizontalAlignment.Left;
        newKey.Click += (_, _) =>
        {
            newKey.Visibility = Visibility.Collapsed;
            newRow.Visibility = Visibility.Visible;
            newName.Focus(FocusState.Programmatic);
        };
        newName.KeyDown += (_, e) =>
        {
            if (e.Key == VirtualKey.Enter)
            {
                e.Handled = true;
                Create();
            }
        };
        create.Click += (_, _) => Create();
        create.Style = (Style)Application.Current.Resources["AccentButtonStyle"];
        newRow.Children.Add(newName);
        newRow.Children.Add(create);
        var scroll = new ScrollViewer { Content = rows, MaxHeight = 300, Margin = new Thickness(-8, 0, -8, 0), Padding = new Thickness(8, 0, 8, 0) };
        var body = new StackPanel { Spacing = 8, MinWidth = 280 };
        body.Children.Add(new StackPanel { Children = { title, subtitle } });
        body.Children.Add(search);
        body.Children.Add(waiting);
        body.Children.Add(scroll);
        body.Children.Add(error);
        body.Children.Add(new Border { Height = 1, Background = (Brush)Application.Current.Resources["CardEdgeBrush"] });
        body.Children.Add(newKey);
        body.Children.Add(newRow);
        Content = body;
        Words();
        Show();
        Playlists.PropertyChanged += OnChanged;
    }

    /// <summary>A playlist was picked or made: the flyout closes.</summary>
    public event Action? Done;

    private PlaylistStore Playlists => session.Playlists;

    private static FontFamily Font(string key) => (FontFamily)Application.Current.Resources[key];

    public void Detach() => Playlists.PropertyChanged -= OnChanged;

    private void OnChanged(object? sender, PropertyChangedEventArgs e)
    {
        if (e.PropertyName is nameof(PlaylistStore.PickRows) or nameof(PlaylistStore.Picking) or nameof(PlaylistStore.PickError) or nameof(PlaylistStore.PickBusy))
        {
            Show();
        }
    }

    private void Words()
    {
        var s = session.Store.Strings;
        AutomationProperties.SetName(this, s.T("pl.addDialog"));
        search.PlaceholderText = s.T("lib.search");
        AutomationProperties.SetName(search, s.T("lib.search"));
        newKey.Content = s.T("pl.newEllipsis");
        newName.PlaceholderText = s.T("pl.newName");
        AutomationProperties.SetName(newName, s.T("pl.newName"));
        create.Content = s.T("pl.create");
    }

    private void Show()
    {
        var s = session.Store.Strings;
        if (Playlists.Picking is { } pick)
        {
            title.Text = pick.Title;
            subtitle.Text = pick.Subtitle ?? s.T("pl.addDialog");
        }
        var list = Playlists.PickRows;
        waiting.Visibility = Ui.Shown(list is null && Playlists.PickError is null);
        search.Visibility = Ui.Shown(list is not null && (list.Count >= SearchFrom || Playlists.PickQuery.Length > 0));
        error.Text = Playlists.PickError ?? "";
        error.Visibility = Ui.ShownIf(Playlists.PickError);
        create.IsEnabled = !Playlists.PickBusy;
        rows.Children.Clear();
        foreach (var row in list ?? [])
        {
            rows.Children.Add(Row(s, row));
        }
    }

    private Button Row(Strings s, PickRow row)
    {
        var grid = new Grid { ColumnSpacing = 10 };
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(18) });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        var tick = new FontIcon { Glyph = "", FontSize = 14, Visibility = Ui.Shown(row.Holds), Style = (Style)Application.Current.Resources["GlyphIcon"] };
        var name = new TextBlock { Text = row.Name, FontSize = 14, TextTrimming = TextTrimming.CharacterEllipsis, VerticalAlignment = VerticalAlignment.Center };
        var count = new TextBlock { Text = row.Count, FontSize = 12.5, VerticalAlignment = VerticalAlignment.Center, Style = (Style)Application.Current.Resources["MistText"] };
        Grid.SetColumn(name, 1);
        Grid.SetColumn(count, 2);
        grid.Children.Add(tick);
        grid.Children.Add(name);
        grid.Children.Add(count);
        var key = new Button
        {
            Content = grid,
            Style = (Style)Application.Current.Resources["SubtleButtonStyle"],
            HorizontalAlignment = HorizontalAlignment.Stretch,
            HorizontalContentAlignment = HorizontalAlignment.Stretch,
            Padding = new Thickness(8, 7, 8, 7),
            IsEnabled = !Playlists.PickBusy,
        };
        string label = s.T(row.Holds ? "pl.removeFrom" : "pl.addTo", ("name", row.Name));
        AutomationProperties.SetName(key, label);
        ToolTipService.SetToolTip(key, label);
        key.Click += async (_, _) =>
        {
            await Playlists.PickIntoAsync(row);
            if (Playlists.Picking is null)
            {
                Done?.Invoke();
            }
        };
        return key;
    }

    private async void Create()
    {
        await Playlists.PickCreateAsync(newName.Text);
        if (Playlists.Picking is null)
        {
            Done?.Invoke();
        }
    }
}
