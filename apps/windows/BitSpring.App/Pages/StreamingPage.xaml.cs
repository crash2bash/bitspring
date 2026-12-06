using System.ComponentModel;
using BitSpring.Model;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Navigation;
using Windows.System;

namespace BitSpring.App.Pages;

/// <summary>
/// The Streaming section over its model (<see cref="StreamingStore"/>): the switch and the
/// sections kept in step with it, the quality menu, the tiles' size. The lists are asked for only
/// while the section is on screen. (The sign-in page's window is the main window's, for the
/// app's whole life: this page is made anew each time it is shown.)
/// </summary>
public sealed partial class StreamingPage : Page
{
    /// <summary>The least a tile's slot is wide (with its 14 of spacing), and what a tile adds under its cover.</summary>
    private const double TileSlot = 200;
    private const double TileGap = 14;
    private const double TileWords = 94;

    private readonly Session session = Session.Current;
    private bool syncing;

    public StreamingPage()
    {
        InitializeComponent();
        FlowDirection = Ui.FlowOf(Store.Strings);
        Loaded += (_, _) =>
        {
            Streaming.PropertyChanged += OnStreamingChanged;
            Store.PropertyChanged += OnStoreChanged;
            Sync();
            Streaming.SetVisible(true);
            if (session.Options.Open == "streaming:signin" && session.Rust is null)
            {
                // (A look at the sign-in panel: the stand-in's TIDAL is signed out.)
                Streaming.PickService("tidal");
            }
            else if (session.Options.Open == "streaming" && session.Rust is null)
            {
                // (The mock's look: the favourite albums on Qobuz.)
                Streaming.PickService("qobuz");
                Streaming.PickTab(StreamTab.Favorites);
            }
        };
        Unloaded += (_, _) =>
        {
            Streaming.PropertyChanged -= OnStreamingChanged;
            Store.PropertyChanged -= OnStoreChanged;
            Streaming.SetVisible(false);
        };
    }

    public PlayerStore Store => session.Store;

    public StreamingStore Streaming => session.Streaming;

    protected override void OnNavigatedFrom(NavigationEventArgs e)
    {
        base.OnNavigatedFrom(e);
        Streaming.SetVisible(false);
    }

    private void OnStoreChanged(object? sender, PropertyChangedEventArgs e)
    {
        if (e.PropertyName == nameof(PlayerStore.Strings))
        {
            FlowDirection = Ui.FlowOf(Store.Strings);
        }
    }

    private void OnStreamingChanged(object? sender, PropertyChangedEventArgs e)
    {
        if (e.PropertyName is nameof(StreamingStore.Service) or nameof(StreamingStore.Tab))
        {
            Sync();
        }
    }

    /// <summary>The switch and the sections as the model has them.</summary>
    private void Sync()
    {
        syncing = true;
        try
        {
            int service = Streaming.Service == "tidal" ? 1 : 0;
            if (ServiceSwitch.SelectedIndex != service)
            {
                ServiceSwitch.SelectedIndex = service;
            }
            var tab = Tabs.Items[(int)Streaming.Tab];
            if (Tabs.SelectedItem != tab)
            {
                Tabs.SelectedItem = tab;
            }
            if (Streaming.Tab == StreamTab.Search && SearchBox.Text != Streaming.Query)
            {
                SearchBox.Text = Streaming.Query;
            }
        }
        finally
        {
            syncing = false;
        }
    }

    // MARK: The bar

    private void OnServicePicked(object sender, SelectionChangedEventArgs e)
    {
        if (syncing || ServiceSwitch.SelectedIndex < 0)
        {
            return;
        }
        Streaming.PickService(Model.Streaming.Services[ServiceSwitch.SelectedIndex]);
        Sync();
    }

    private void OnTabPicked(SelectorBar sender, SelectorBarSelectionChangedEventArgs args)
    {
        if (syncing || sender.SelectedItem is null)
        {
            return;
        }
        var tab = (StreamTab)sender.Items.IndexOf(sender.SelectedItem);
        if (tab != Streaming.Tab || Streaming.Open is not null)
        {
            Streaming.PickTab(tab);
        }
    }

    /// <summary>The search, typed and sent: the Search section shows what it found.</summary>
    private void OnSearch(AutoSuggestBox sender, AutoSuggestBoxQuerySubmittedEventArgs args)
    {
        string query = (args.QueryText ?? "").Trim();
        if (query.Length == 0)
        {
            return;
        }
        Streaming.Query = query;
        if (Streaming.Tab != StreamTab.Search)
        {
            Streaming.PickTab(StreamTab.Search);
        }
        _ = Streaming.SearchAsync();
    }

    /// <summary>The stream quality's choices, the one on ticked.</summary>
    private void OnQualityMenuOpening(object sender, object e)
    {
        var s = Store.Strings;
        QualityMenu.Items.Clear();
        string now = Streaming.Status?.Quality ?? "max";
        foreach (string q in new[] { "max", "hires96", "cd" })
        {
            var item = new RadioMenuFlyoutItem { Text = s.T($"stream.q.{q}"), GroupName = "stream-quality", IsChecked = q == now };
            item.Click += (_, _) => _ = Streaming.SetQualityAsync(q);
            QualityMenu.Items.Add(item);
        }
    }

    private void OnSignOut(object sender, RoutedEventArgs e) => _ = Streaming.SignOutAsync();

    private void OnSignIn(object sender, RoutedEventArgs e) => _ = Streaming.SignInAsync();

    private void OnHideError(InfoBar sender, object args) => Streaming.HideError();

    private void OnHideNote(InfoBar sender, object args) => Streaming.HideNote();

    // MARK: The lists

    /// <summary>As many tile columns as fit, sharing the width; a tile's height follows its square cover.</summary>
    private void OnTilesSizeChanged(object sender, SizeChangedEventArgs e)
    {
        if (Tiles.ItemsPanelRoot is not ItemsWrapGrid panel || e.NewSize.Width < 1)
        {
            return;
        }
        double room = e.NewSize.Width - Tiles.Padding.Left - Tiles.Padding.Right;
        int columns = Math.Max(2, (int)Math.Floor(room / TileSlot));
        double slot = Math.Floor(room / columns);
        panel.ItemWidth = slot;
        panel.ItemHeight = slot - TileGap - 16 + TileWords;
    }

    private void OnArtSizeChanged(object sender, SizeChangedEventArgs e)
    {
        if (sender is FrameworkElement art && (double.IsNaN(art.Height) || Math.Abs(art.Height - e.NewSize.Width) > 0.5))
        {
            art.Height = e.NewSize.Width;
        }
    }

    private void OnTileClick(object sender, ItemClickEventArgs e)
    {
        if (e.ClickedItem is StreamAlbumItem tile)
        {
            _ = Streaming.OpenAlbumAsync(tile.Album);
        }
    }

    private void OnServiceListClick(object sender, ItemClickEventArgs e)
    {
        if (e.ClickedItem is StreamPlaylistItem list)
        {
            _ = Streaming.OpenPlaylistAsync(list.Playlist);
        }
    }

    private IReadOnlyList<STrack> Tracks() => Streaming.TrackRows.Select(r => r.Track).ToArray();

    /// <summary>A track found plays with the others found after it.</summary>
    private void PlayRow(ListView list)
    {
        if (list.SelectedItem is StreamTrackItem row)
        {
            _ = Streaming.PlayAsync(Tracks(), row.Index);
        }
    }

    private void OnFoundTrackPlay(object sender, DoubleTappedRoutedEventArgs e) => PlayRow(FoundTracks);

    private void OnFoundTrackKey(object sender, KeyRoutedEventArgs e)
    {
        if (e.Key == VirtualKey.Enter)
        {
            PlayRow(FoundTracks);
            e.Handled = true;
        }
    }

    // MARK: The page open

    private void OnBack(object sender, RoutedEventArgs e) => Streaming.Back();

    private void OnPagePlay(object sender, RoutedEventArgs e) => _ = Streaming.PlayAsync(Tracks());

    private void OnPageShuffle(object sender, RoutedEventArgs e) => _ = Streaming.ShuffleAsync(Tracks());

    private void OnPageEnqueue(object sender, RoutedEventArgs e) => _ = Streaming.EnqueueAsync(Tracks());

    private void OnPageTrackPlay(object sender, DoubleTappedRoutedEventArgs e) => PlayRow(PageTracks);

    private void OnPageTrackKey(object sender, KeyRoutedEventArgs e)
    {
        if (e.Key == VirtualKey.Enter)
        {
            PlayRow(PageTracks);
            e.Handled = true;
        }
    }

    /// <summary>"Save to my playlists": a copy in Library в†’ Playlists (the model says so when it's done).</summary>
    private async void OnSaveToMine(object sender, RoutedEventArgs e)
    {
        if (Streaming.Open?.Playlist is { } list && await Streaming.ImportPlaylistAsync(list) is not null)
        {
            await session.Playlists.LoadAsync();
        }
    }
}
