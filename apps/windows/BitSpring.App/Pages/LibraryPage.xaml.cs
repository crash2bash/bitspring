using System.ComponentModel;
using System.Numerics;
using BitSpring.App.Controls;
using BitSpring.App.Theme;
using BitSpring.Model;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Windows.System;

namespace BitSpring.App.Pages;

/// <summary>
/// The Library section: the library's bar, the section picked in it, an album's page over it.
/// The lists come bound from the <see cref="LibraryStore"/>; what the layout can't say by itself
/// (which part shows, the tiles' size, the path bars, the column heads) is set here as the store
/// changes. The store asks the core for news while the page can be seen.
/// </summary>
public sealed partial class LibraryPage : Page
{
    /// <summary>The least a tile's slot is wide (with its 14 of spacing): the grid takes as many columns as fit.</summary>
    private const double TileSlot = 200;

    /// <summary>The gap between two tiles, and what a tile adds under its square cover (its padding and three lines).</summary>
    private const double TileGap = 14;
    private const double TileWords = 94;

    /// <summary>The track list's columns, in order: the store's names, which are also the heads' keys.</summary>
    private static readonly TrackSort[] Columns =
        [TrackSort.Number, TrackSort.Title, TrackSort.Artist, TrackSort.Album, TrackSort.Year, TrackSort.Format, TrackSort.Dr, TrackSort.Duration, TrackSort.Fav];

    private readonly Session session = Session.Current;
    private bool loaded;
    private bool started;
    private bool syncing;
    private Glow? albumShadow;
    private FoldersDialog? dialog;

    public LibraryPage()
    {
        InitializeComponent();
        TrackList.AddHandler(KeyDownEvent, new KeyEventHandler(OnTrackKeyDown), true);
        AlbumTrackList.AddHandler(KeyDownEvent, new KeyEventHandler(OnAlbumTrackKeyDown), true);
        FolderList.AddHandler(KeyDownEvent, new KeyEventHandler(OnFolderKeyDown), true);
        var back = new KeyboardAccelerator { Key = VirtualKey.Escape };
        back.Invoked += (_, e) =>
        {
            Library.CloseAlbum();
            e.Handled = true;
        };
        AlbumPage.KeyboardAccelerators.Add(back);
        // Up a level in Folders: Escape, Alt+Left, Alt+Up (the Mac's Escape, ⌘[ and ⌘↑).
        foreach (var (key, with) in new[] { (VirtualKey.Escape, VirtualKeyModifiers.None), (VirtualKey.Left, VirtualKeyModifiers.Menu), (VirtualKey.Up, VirtualKeyModifiers.Menu) })
        {
            var up = new KeyboardAccelerator { Key = key, Modifiers = with };
            up.Invoked += OnFolderUpKey;
            FoldersPane.KeyboardAccelerators.Add(up);
        }
        Bar.SizeChanged += (_, _) => FitBar();
        Views.SizeChanged += (_, _) => FitBar();
        Loaded += OnLoaded;
        Unloaded += OnUnloaded;
    }

    public LibraryStore Library => session.Library;

    public PlayerStore Store => session.Store;

    // MARK: Life

    private void OnLoaded(object sender, RoutedEventArgs e)
    {
        loaded = true;
        Library.PropertyChanged += OnLibraryChanged;
        session.VisibleChanged += UpdateVisible;
        albumShadow ??= Glow.Under(AlbumShadowHost, AlbumShadowShape, Microsoft.UI.Colors.Black, 0.45f, 24, new Vector2(0, 12));
        if (!started)
        {
            started = true;
            StartWith(session.Options);
        }
        Search.Text = Library.Query;
        SyncViews();
        SyncSort();
        SyncFolderSort();
        SyncGroup();
        MakeHeads();
        ShowFolder();
        ShowAlbumCrumbs();
        Arrange();
        UpdateVisible();
    }

    private void OnUnloaded(object sender, RoutedEventArgs e)
    {
        loaded = false;
        Library.PropertyChanged -= OnLibraryChanged;
        session.VisibleChanged -= UpdateVisible;
        UpdateVisible();
    }

    /// <summary>The store asks the core for news while the section can be seen.</summary>
    private void UpdateVisible() => Library.SetVisible(loaded && session.Visible);

    /// <summary>The command line's start (design work): a section of the library, an album's page, the folders.</summary>
    private void StartWith(StartOptions options)
    {
        if (options.View is LibView view)
        {
            Library.View = view;
        }
        if (options.OpenAlbum is { } title)
        {
            // (Done once the albums are there, if they aren't yet.)
            Library.Goto(new LibraryGoto(false, "", null, title));
        }
        if (options.Open == "folders")
        {
            ShowFolders();
        }
        if (options.Open == "playing")
        {
            Library.View = LibView.Tracks;
            _ = ShowPlayingRowAsync();
        }
        if (options.OpenFolder is { } folder)
        {
            Library.View = LibView.Folders;
            _ = OpenFolderAsync(folder, options.FolderMenu is not null);
        }
        if (options.OpenPlaylist is { } playlist)
        {
            Library.View = LibView.Playlists;
            _ = OpenPlaylistAsync(playlist, options.Open);
        }
        if (options.OpenQuality is { } track)
        {
            _ = OpenQualityAsync(track);
        }
        if (options.Open == "picker" || options.OpenAbx)
        {
            Library.Goto(new LibraryGoto(false, "", null, "Strings in Winter"));
            if (options.Open == "picker")
            {
                _ = OpenPickerAsync();
            }
            else
            {
                _ = OpenAbxAsync();
            }
        }
    }

    /// <summary>The blind test of the processing on the track playing (--open=abx, on the stand-in only: it plays by nature).</summary>
    private async Task OpenAbxAsync()
    {
        if (session.Rust is not null)
        {
            return;
        }
        for (int i = 0; i < 100 && session.Store.Shown is null; i++)
        {
            await Task.Delay(50);
        }
        await Task.Delay(600);
        if (session.Store.Shown is { } shown)
        {
            session.AskAbx(new AbxRequest(AbxKind.Processing, shown.Path, shown.Title));
        }
    }

    /// <summary>A playlist by its name (--open=playlist:…), its smart rules' editor or the paste dialog, once the playlists are there.</summary>
    private async Task OpenPlaylistAsync(string name, string? open)
    {
        var playlists = session.Playlists;
        for (int i = 0; i < 100 && !playlists.Loaded; i++)
        {
            await Task.Delay(50);
        }
        string want = open == "smart" ? "Jazz, newest first" : name;
        if (playlists.Lists.FirstOrDefault(l => l.Name == want) is { } item)
        {
            playlists.Open(item.Id);
        }
        await Task.Delay(400);
        if (open == "smart" && playlists.EditSmart() is { } draft)
        {
            _ = PlaylistsPane.ShowSmartAsync(draft);
        }
        else if (open == "paste")
        {
            _ = PlaylistsPane.ShowPasteAsync();
        }
    }

    /// <summary>The quality dialog of a track by its title (--open=quality:…): its album's page, the track checked, the dialog.</summary>
    private async Task OpenQualityAsync(string title)
    {
        for (int i = 0; i < 100 && !Library.Loaded; i++)
        {
            await Task.Delay(50);
        }
        var path = Library.Shelf.SelectMany(a => Library.Index.TracksOf(a.Album)).FirstOrDefault(t => t.Title == title)?.Path;
        if (Library.TrackOf(path) is not { } row || Library.AlbumOfPath(row.Path) is not { } album)
        {
            return;
        }
        Library.Open(album);
        await Library.QualityLoadedAsync();
        if (Library.QualityOf(row) is null)
        {
            await Library.CheckQualityAsync();
        }
        await Task.Delay(300);
        await ShowQualityAsync(row);
    }

    /// <summary>A folder by its path (--open=folder:…), once the library is there; with folder-menu:, its row's menu in the folder above it.</summary>
    /// <summary>The Tracks section scrolled to the track playing (--open=playing): its cover's ring in sight.</summary>
    private async Task ShowPlayingRowAsync()
    {
        for (int i = 0; i < 100 && Library.TrackList.FirstOrDefault(t => t.IsCurrent) is null; i++)
        {
            await Task.Delay(50);
        }
        if (Library.TrackList.FirstOrDefault(t => t.IsCurrent) is { } row)
        {
            TrackList.ScrollIntoView(row, ScrollIntoViewAlignment.Leading);
        }
    }

    private async Task OpenFolderAsync(string path, bool menu)
    {
        for (int i = 0; i < 100 && !Library.Loaded; i++)
        {
            await Task.Delay(50);
        }
        Library.OpenFolder(menu ? FolderPlace.Parent(path) : path);
        if (!menu)
        {
            return;
        }
        await Task.Delay(600);
        if (Library.FolderRows.FirstOrDefault(f => f.Path == path) is { } row && FolderList.ContainerFromItem(row) is ListViewItem item
            && item.ContentTemplateRoot is FrameworkElement root && root.ContextFlyout is MenuFlyout flyout)
        {
            // (Kept inside the window, where --snapshot-xaml can take its picture.)
            flyout.ShouldConstrainToRootBounds = true;
            flyout.ShowAt(root, new FlyoutShowOptions { Position = new Windows.Foundation.Point(root.ActualWidth * 0.48, root.ActualHeight * 0.75) });
        }
    }

    private async Task OpenPickerAsync()
    {
        for (int i = 0; i < 100 && Library.OpenAlbum is null; i++)
        {
            await Task.Delay(50);
        }
        await Task.Delay(400);
        OnAlbumAddToPlaylist(AlbumAddKey, new RoutedEventArgs());
    }

    private void OnLibraryChanged(object? sender, PropertyChangedEventArgs e)
    {
        switch (e.PropertyName)
        {
            case nameof(LibraryStore.View):
                SyncViewsSoon();
                Arrange();
                break;
            case nameof(LibraryStore.RowTabs):
                SyncViewsSoon();
                break;
            case nameof(LibraryStore.OpenAlbum):
                ShowAlbumCrumbs();
                Arrange();
                if (Library.OpenAlbum is not null)
                {
                    AlbumTrackList.ScrollIntoView(Library.AlbumTracks.FirstOrDefault());
                    AlbumPlay.Focus(FocusState.Programmatic);
                }
                break;
            case nameof(LibraryStore.IsEmpty) or nameof(LibraryStore.Nothing):
                Arrange();
                break;
            case nameof(LibraryStore.AlbumSort):
                SyncSort();
                break;
            case nameof(LibraryStore.FolderSort):
                SyncFolderSort();
                break;
            case nameof(LibraryStore.PickedGroup):
                SyncGroup();
                break;
            case nameof(LibraryStore.Query) when Search.Text != Library.Query:
                Search.Text = Library.Query;
                break;
            case nameof(LibraryStore.TrackSort) or nameof(LibraryStore.TrackAscending):
                MakeHeads();
                break;
            case nameof(LibraryStore.Strings):
                SyncViews();
                MakeHeads();
                ShowFolder();
                ShowAlbumCrumbs();
                break;
            case nameof(LibraryStore.FolderRows) or nameof(LibraryStore.FolderTracks) or nameof(LibraryStore.FolderChain) or nameof(LibraryStore.FolderSearching):
                ShowFolderSoon();
                break;
            case nameof(LibraryStore.CanGoUp):
                FitFolderBar();
                break;
            case nameof(LibraryStore.AlbumCrumb):
                ShowAlbumCrumbs();
                break;
        }
    }

    /// <summary>Which part of the page shows: the album page over everything, the empty library's way in, or the section picked.</summary>
    private void Arrange()
    {
        var view = Library.View;
        bool album = Library.OpenAlbum is not null;
        bool empty = Library.IsEmpty;
        AlbumPage.Visibility = Ui.Shown(album);
        Bar.Visibility = Ui.Shown(!album);
        EmptyPane.Visibility = Ui.Shown(!album && empty);
        Panes.Visibility = Ui.Shown(!album && !empty);

        bool shelf = view is LibView.Albums or LibView.Artists or LibView.Genres;
        ShelfPane.Visibility = Ui.Shown(shelf);
        GroupList.Visibility = Ui.Shown(view is LibView.Artists or LibView.Genres);
        TracksPane.Visibility = Ui.Shown(view == LibView.Tracks);
        FoldersPane.Visibility = Ui.Shown(view == LibView.Folders);
        PlaylistsPane.Visibility = Ui.Shown(view == LibView.Playlists);
        NothingText.Visibility = Ui.Shown(view != LibView.Playlists && Library.Nothing is not null);

        Sort.Visibility = Ui.Shown(shelf);
        FolderSortBox.Visibility = Ui.Shown(view == LibView.Folders);
        ShuffleAll.Visibility = Ui.Shown(view == LibView.Tracks);
        Filters.Visibility = Ui.Shown(view != LibView.Playlists);
        Search.Visibility = Ui.Shown(view != LibView.Playlists);
        FitBar();
        GroupList.SetValue(AutomationPropertiesName, Library.Strings.T(view == LibView.Genres ? "lib.genres" : "lib.artists"));
    }

    private static readonly DependencyProperty AutomationPropertiesName = Microsoft.UI.Xaml.Automation.AutomationProperties.NameProperty;

    // MARK: The bar

    /// <summary>The least the search is given beside the sections (its margin in).</summary>
    private const double SearchLeast = 150;

    /// <summary>The tools beside the sections where they fit, else on a row under them.</summary>
    private void FitBar()
    {
        if (Bar.ActualWidth < 1)
        {
            return;
        }
        static double Width(FrameworkElement e) => e.Visibility == Visibility.Visible ? e.DesiredSize.Width : 0;
        double tools = SearchLeast + Math.Max(Math.Max(Width(Sort), Width(FolderSortBox)), Width(ShuffleAll)) + Width(Filters) + Width(Counter) + Tools.ColumnSpacing * 4;
        double sections = Views.ActualWidth + Views.Margin.Left;
        bool under = sections + tools > Bar.ActualWidth;
        if (under == (Grid.GetRow(Tools) == 1))
        {
            return;
        }
        Grid.SetRow(Tools, under ? 1 : 0);
        Grid.SetColumn(Tools, under ? 0 : 1);
        Grid.SetColumnSpan(Tools, under ? 2 : 1);
        Search.Margin = new Thickness(under ? 0 : 12, 0, 0, 0);
    }

    /// <summary>The section of each of the bar's items, in their order.</summary>
    private readonly List<LibView> tabs = [];
    private bool viewsPending;

    /// <summary>The bar's tabs after the change that asked: a tab picked can take another one (hidden, open until now) from the bar, which waits for the pick to be over.</summary>
    private void SyncViewsSoon()
    {
        if (viewsPending)
        {
            return;
        }
        viewsPending = true;
        DispatcherQueue.TryEnqueue(() =>
        {
            viewsPending = false;
            SyncViews();
        });
    }

    /// <summary>The bar's items are the library's tabs, in its order (those that stay are kept, the focus with them), the section it is on picked.</summary>
    private void SyncViews()
    {
        var row = Library.RowTabs;
        syncing = true;
        for (int i = tabs.Count - 1; i >= 0; i--)
        {
            if (!row.Contains(tabs[i]))
            {
                TakeOut(i);
            }
        }
        for (int i = 0; i < row.Count; i++)
        {
            if (i >= tabs.Count || tabs[i] != row[i])
            {
                // (Moved up from further down: made anew in its place.)
                if (tabs.IndexOf(row[i]) is int old and >= 0)
                {
                    TakeOut(old);
                }
                tabs.Insert(i, row[i]);
                Views.Items.Insert(i, new SelectorBarItem { Style = (Style)Application.Current.Resources["SectionItemStyle"] });
            }
            Views.Items[i].Text = Library.Strings.T($"lib.{row[i].Name()}");
            if (row[i] == Library.View)
            {
                Views.SelectedItem = Views.Items[i];
            }
        }
        syncing = false;

        void TakeOut(int at)
        {
            tabs.RemoveAt(at);
            Views.Items.RemoveAt(at);
        }
    }

    private void OnViewChanged(SelectorBar sender, SelectorBarSelectionChangedEventArgs args)
    {
        int picked = sender.Items.IndexOf(sender.SelectedItem);
        if (!syncing && picked >= 0)
        {
            Library.View = tabs[picked];
        }
    }

    private void OnSearchChanged(AutoSuggestBox sender, AutoSuggestBoxTextChangedEventArgs args)
    {
        if (args.Reason == AutoSuggestionBoxTextChangeReason.UserInput)
        {
            Library.Query = sender.Text;
        }
    }

    private void OnFindInvoked(KeyboardAccelerator sender, KeyboardAcceleratorInvokedEventArgs args)
    {
        if (Search.Visibility == Visibility.Visible)
        {
            Search.Focus(FocusState.Keyboard);
            args.Handled = true;
        }
    }

    private void SyncSort()
    {
        syncing = true;
        Sort.SelectedIndex = (int)Library.AlbumSort;
        syncing = false;
    }

    private void OnSortChanged(object sender, SelectionChangedEventArgs e)
    {
        if (!syncing && Sort.SelectedIndex >= 0)
        {
            Library.AlbumSort = (AlbumSort)Sort.SelectedIndex;
        }
    }

    /// <summary>The Folders section's order of a folder's tracks: the menu's entries are <see cref="FolderSort"/>'s, in its order.</summary>
    private void SyncFolderSort()
    {
        syncing = true;
        FolderSortBox.SelectedIndex = (int)Library.FolderSort;
        syncing = false;
    }

    private void OnFolderSortChanged(object sender, SelectionChangedEventArgs e)
    {
        if (!syncing && FolderSortBox.SelectedIndex >= 0)
        {
            Library.FolderSort = (FolderSort)FolderSortBox.SelectedIndex;
        }
    }

    private void OnShuffleAll(object sender, RoutedEventArgs e) => _ = Library.ShuffleAsync(Library.TrackList, TracksSource);

    private void OnCounterClick(object sender, RoutedEventArgs e) => ShowFolders();

    /// <summary>The music folders dialog (one at a time).</summary>
    private async void ShowFolders()
    {
        if (dialog is not null || XamlRoot is null)
        {
            return;
        }
        dialog = new FoldersDialog(session) { XamlRoot = XamlRoot };
        try
        {
            await dialog.ShowAsync();
        }
        finally
        {
            dialog = null;
        }
    }

    private void OnChooseFolder(object sender, RoutedEventArgs e) => _ = Opening.AddLibraryFoldersAsync(session);

    // MARK: Albums

    /// <summary>As many columns as fit, the tiles sharing the width; a tile's height follows its square cover.</summary>
    private void OnShelfSizeChanged(object sender, SizeChangedEventArgs e)
    {
        if (Shelf.ItemsPanelRoot is not ItemsWrapGrid panel || e.NewSize.Width < 1)
        {
            return;
        }
        double room = e.NewSize.Width - Shelf.Padding.Left - Shelf.Padding.Right;
        int columns = Math.Max(2, (int)Math.Floor(room / TileSlot));
        double slot = Math.Floor(room / columns);
        double tile = slot - TileGap;
        panel.ItemWidth = slot;
        panel.ItemHeight = tile - 16 + TileWords;
    }

    /// <summary>A tile's cover is square.</summary>
    private void OnArtSizeChanged(object sender, SizeChangedEventArgs e)
    {
        if (sender is FrameworkElement art && (double.IsNaN(art.Height) || Math.Abs(art.Height - e.NewSize.Width) > 0.5))
        {
            art.Height = e.NewSize.Width;
        }
    }

    private void OnTilePointerEntered(object sender, PointerRoutedEventArgs e) => ShowTilePlay(sender, true);

    private void OnTilePointerExited(object sender, PointerRoutedEventArgs e) => ShowTilePlay(sender, false);

    private static void ShowTilePlay(object tile, bool on)
    {
        if (tile is FrameworkElement root && root.FindName("TilePlay") is Button play)
        {
            play.Opacity = on ? 1 : 0;
        }
    }

    private void OnAlbumClick(object sender, ItemClickEventArgs e)
    {
        if (e.ClickedItem is AlbumItem album)
        {
            Library.Open(album);
        }
    }

    private void OnTilePlay(object sender, RoutedEventArgs e)
    {
        if ((sender as FrameworkElement)?.Tag is AlbumItem album)
        {
            _ = Library.PlayAlbumAsync(album);
        }
    }

    private void OnTileShuffle(object sender, RoutedEventArgs e)
    {
        if ((sender as FrameworkElement)?.Tag is AlbumItem album)
        {
            _ = Library.ShuffleAlbumAsync(album);
        }
    }

    private void OnTileEnqueue(object sender, RoutedEventArgs e)
    {
        if ((sender as FrameworkElement)?.Tag is AlbumItem album)
        {
            _ = Library.EnqueueAlbumAsync(album);
        }
    }

    // MARK: Artists and genres

    private void SyncGroup()
    {
        syncing = true;
        GroupList.SelectedItem = Library.PickedGroup;
        syncing = false;
    }

    private void OnGroupChanged(object sender, SelectionChangedEventArgs e)
    {
        if (!syncing && GroupList.SelectedItem is BitSpring.Model.GroupItem group)
        {
            Library.Group = group.Name;
        }
    }

    // MARK: Tracks

    /// <summary>The track list's heads: each a key that sorts by it (again: the other way round), the one sorted by with its arrow.</summary>
    private void MakeHeads()
    {
        var s = Library.Strings;
        TrackHeads.Children.Clear();
        for (int i = 0; i < Columns.Length; i++)
        {
            var column = Columns[i];
            bool figure = column is not (TrackSort.Title or TrackSort.Artist or TrackSort.Album);
            string label = s.T(column.LabelKey());
            var words = new TextBlock
            {
                Text = column == TrackSort.Fav ? "" : label,
                Style = (Style)Resources["HeadText"],
            };
            var arrow = new FontIcon
            {
                Glyph = LibraryUi.SortArrow(Library.TrackSort, Library.TrackAscending, column.Name()),
                FontSize = 9,
                Style = (Style)Application.Current.Resources["GlyphIcon"],
                Visibility = LibraryUi.SortArrowShown(Library.TrackSort, column.Name()),
            };
            var inside = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4 };
            if (column == TrackSort.Fav)
            {
                inside.Children.Add(new FontIcon { Glyph = Ui.HeartGlyph(Library.TrackSort == TrackSort.Fav), FontSize = 12, Style = (Style)Application.Current.Resources["GlyphIcon"] });
            }
            else if (figure)
            {
                inside.Children.Add(arrow);
                inside.Children.Add(words);
            }
            else
            {
                inside.Children.Add(words);
                inside.Children.Add(arrow);
            }
            var head = new Button
            {
                Content = inside,
                Style = (Style)Resources["HeadButtonStyle"],
                // (The number's head over the covers, centred as the mock's .heads3.)
                HorizontalContentAlignment = column == TrackSort.Number ? HorizontalAlignment.Center : figure ? HorizontalAlignment.Right : HorizontalAlignment.Left,
                Tag = column,
                Margin = new Thickness(-4, 0, -4, 0),
            };
            Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(head, label);
            ToolTipService.SetToolTip(head, column == TrackSort.Dr ? s.T("dyn.help") : label);
            head.Click += (_, _) => Library.SortTracksBy(column);
            Grid.SetColumn(head, i);
            TrackHeads.Children.Add(head);
        }
    }

    private static TrackItem? RowOf(RoutedEventArgs e) => (e.OriginalSource as FrameworkElement)?.DataContext as TrackItem;

    /// <summary>Played from the Tracks section: the cover leads back to it.</summary>
    private static readonly PlayedFrom TracksSource = new(PlayedFromKind.Tracks);

    private void OnTrackDoubleTapped(object sender, DoubleTappedRoutedEventArgs e) => PlayIn(Library.TrackList, RowOf(e), TracksSource);

    private void OnTrackKeyDown(object sender, KeyRoutedEventArgs e)
    {
        if (e.Key == VirtualKey.Enter && TrackList.SelectedItem is TrackItem row)
        {
            PlayIn(Library.TrackList, row, TracksSource);
            e.Handled = true;
        }
    }

    private void OnTrackRowPlay(object sender, RoutedEventArgs e) => PlayIn(Library.TrackList, (sender as FrameworkElement)?.Tag as TrackItem, TracksSource);

    /// <summary>A click on a row's cover plays the list from it.</summary>
    private void OnRowCoverTapped(object sender, TappedRoutedEventArgs e)
    {
        PlayIn(Library.TrackList, (sender as FrameworkElement)?.Tag as TrackItem, TracksSource);
        e.Handled = true;
    }

    /// <summary>A double click on the cover: its first click has played already; the list's double tap mustn't play again.</summary>
    private void OnRowCoverDoubleTapped(object sender, DoubleTappedRoutedEventArgs e) => e.Handled = true;

    private void OnRowPointerEntered(object sender, PointerRoutedEventArgs e) => ShowCoverHover(sender, true);

    private void OnRowPointerExited(object sender, PointerRoutedEventArgs e) => ShowCoverHover(sender, false);

    /// <summary>A row taken for another track starts without the pointer's darkening (it may have left unseen, by the wheel).</summary>
    private void OnTrackContainerChanging(ListViewBase sender, ContainerContentChangingEventArgs args)
    {
        if (args.Phase == 0)
        {
            ShowCoverHover(args.ItemContainer.ContentTemplateRoot, false);
        }
    }

    /// <summary>Under the pointer a row's cover darkens under the play sign (the current one keeps its own mark).</summary>
    private static void ShowCoverHover(object row, bool on)
    {
        if (row is FrameworkElement root && root.FindName("CoverHover") is UIElement hover)
        {
            hover.Opacity = on && root.DataContext is TrackItem { IsCurrent: false } ? 1 : 0;
        }
    }

    /// <summary>A row picked: its list plays, from it.</summary>
    private void PlayIn(IReadOnlyList<TrackItem> list, TrackItem? row, PlayedFrom? source = null)
    {
        int at = row is null ? -1 : IndexOf(list, row);
        if (at >= 0)
        {
            _ = Library.PlayFromAsync(list, at, source);
        }
    }

    private static int IndexOf(IReadOnlyList<TrackItem> list, TrackItem row)
    {
        for (int i = 0; i < list.Count; i++)
        {
            if (ReferenceEquals(list[i], row))
            {
                return i;
            }
        }
        return -1;
    }

    private void OnRowHeart(object sender, RoutedEventArgs e)
    {
        if ((sender as FrameworkElement)?.Tag is TrackItem row)
        {
            _ = Library.ToggleFavoriteAsync(row);
        }
    }

    // MARK: Folders

    /// <summary>
    /// Each folder's place in its list, by path ("" the list of library folders): "Up" lands where
    /// the folder below was. A search's finds keep none: each new search starts at the top.
    /// </summary>
    private readonly Dictionary<string, double> folderPlaces = [];
    private string? folderShown;
    private string? folderShownPath;
    private bool folderPending;
    private bool hidingFolder;

    /// <summary>The store sets the folder's parts one after another: the list is made once they are all in.</summary>
    private void ShowFolderSoon()
    {
        if (folderPending)
        {
            return;
        }
        folderPending = true;
        DispatcherQueue.TryEnqueue(() =>
        {
            folderPending = false;
            ShowFolder();
        });
    }

    /// <summary>
    /// The path bar (the open folder and the folders above it, each a step back) and the folder's
    /// list: its folders, then its files under their column heads; the place in the list kept for
    /// each folder, and taken again when it shows. The keyboard's focus, when it was in the list,
    /// stays there: on the folder just left after a step up, else on the list.
    /// </summary>
    private void ShowFolder()
    {
        var chain = Library.FolderChain;
        // The library folder at the top by its whole path (C:\Users\Alex\Music), the folders inside by their names.
        FolderCrumbs.ItemsSource = chain.Select((f, i) => new Crumb(i == 0 ? f.Path : f.Name, f.Path)).ToList();
        List<object> entries = [.. Library.FolderRows];
        if (Library.FolderTracks.Count > 0)
        {
            entries.Add(new FolderHeads(Library.FolderSearching));
            entries.AddRange(Library.FolderTracks);
        }
        string path = Library.Folder?.Path ?? "";
        // (A search's key has its term: a new term's finds start at the top.)
        string key = Library.FolderSearching ? path + "\n?" + Library.Query : path;
        var scroller = ScrollerOf(FolderList);
        // The place left is kept only for a folder's own list in sight (not a search's, not the
        // empty list the other sections leave, which would put the library folders' at the top).
        if (folderShown is not null && folderShown == folderShownPath && scroller is not null
            && FolderList.Items.Count > 0 && Library.View == LibView.Folders && FoldersPane.Visibility == Visibility.Visible)
        {
            folderPlaces[folderShown] = scroller.VerticalOffset;
        }
        bool moved = key != folderShown;
        string? left = folderShownPath;
        var focus = moved ? FocusInFolderList() : null;
        folderShown = key;
        folderShownPath = Library.FolderSearching ? null : path;
        ((FolderEntryTemplates)Resources["FolderEntryTemplates"]).Searching = Library.FolderSearching;
        FolderList.ItemsSource = entries;
        // Back where this folder's list was left (a new list of the same folder: where it is).
        double place = Library.FolderSearching ? 0 : folderPlaces.GetValueOrDefault(key);
        if (scroller is not null && (place > 0 || moved))
        {
            FolderList.UpdateLayout();
            scroller.ChangeView(null, place, null, true);
        }
        if (focus is { } how)
        {
            FocusFolderList(how, UpFrom(left, path));
        }
        FitFolderBar();
    }

    /// <summary>How the keyboard's focus is in the folder list (a row of it), or null: elsewhere.</summary>
    private FocusState? FocusInFolderList()
    {
        if (XamlRoot is null || FocusManager.GetFocusedElement(XamlRoot) is not DependencyObject focused)
        {
            return null;
        }
        for (var at = focused; at is not null; at = VisualTreeHelper.GetParent(at))
        {
            if (at == FolderList)
            {
                return focused is Control { FocusState: FocusState.Keyboard } ? FocusState.Keyboard : FocusState.Programmatic;
            }
        }
        return null;
    }

    /// <summary>After a step up from <paramref name="left"/> to <paramref name="now"/>: the row of the folder left (or of the one holding it), else null.</summary>
    private FolderItem? UpFrom(string? left, string now)
    {
        if (left is not { Length: > 0 } || left == now || (now.Length > 0 && !FolderPlace.IsInside(left, now)))
        {
            return null;
        }
        return Library.FolderRows.FirstOrDefault(r => r.Path == left || FolderPlace.IsInside(left, r.Path));
    }

    /// <summary>The focus back in the list just made: on <paramref name="row"/> (in sight), else on the list's first row.</summary>
    private void FocusFolderList(FocusState how, FolderItem? row)
    {
        if (row is not null)
        {
            FolderList.SelectedItem = row;
            if (FolderList.ContainerFromItem(row) is not ListViewItem)
            {
                FolderList.ScrollIntoView(row);
                FolderList.UpdateLayout();
            }
            if (FolderList.ContainerFromItem(row) is ListViewItem item && item.Focus(how))
            {
                return;
            }
        }
        FolderList.Focus(how);
    }

    private static ScrollViewer? ScrollerOf(DependencyObject root)
    {
        if (root is ScrollViewer found)
        {
            return found;
        }
        for (int i = 0; i < VisualTreeHelper.GetChildrenCount(root); i++)
        {
            if (ScrollerOf(VisualTreeHelper.GetChild(root, i)) is { } inside)
            {
                return inside;
            }
        }
        return null;
    }

    private void OnFolderBarSizeChanged(object sender, SizeChangedEventArgs e) => FitFolderBar();

    /// <summary>A long path gives way first (the bar ends in "…" steps), then the facts: the keys keep their room.</summary>
    private void FitFolderBar()
    {
        if (FolderBar.ActualWidth < 1)
        {
            return;
        }
        static double Width(FrameworkElement e) => e.Visibility == Visibility.Visible ? e.ActualWidth + 6 : 0;
        double keys = Width(FolderUpKey) + Width(FolderPlayAll) + Width(FolderShuffleKey) + Width(FolderMoreKey);
        FolderCrumbs.MaxWidth = Math.Max(80, FolderBar.ActualWidth - keys - 6);
    }

    private void OnFolderCrumbClicked(BreadcrumbBar sender, BreadcrumbBarItemClickedEventArgs args)
    {
        if (args.Item is Crumb crumb && crumb.Path != Library.FolderPath)
        {
            Library.OpenFolder(crumb.Path);
        }
    }

    private void OnFolderUp(object sender, RoutedEventArgs e) => Library.FolderUp();

    /// <summary>Escape, Alt+Left, Alt+Up: a level up (not while typing in the search, whose Escape is its own).</summary>
    private void OnFolderUpKey(KeyboardAccelerator sender, KeyboardAcceleratorInvokedEventArgs args)
    {
        if (Library.OpenAlbum is not null || !Library.CanGoUp || XamlRoot is null
            || (sender.Key == VirtualKey.Escape && FocusManager.GetFocusedElement(XamlRoot) is TextBox))
        {
            return;
        }
        Library.FolderUp();
        args.Handled = true;
    }

    private void OnFolderItemClick(object sender, ItemClickEventArgs e)
    {
        if (e.ClickedItem is FolderItem folder)
        {
            Library.OpenFolder(folder.Path);
        }
        else if (e.ClickedItem is TrackItem file)
        {
            // (A click picks the file; a double click or Return plays.)
            FolderList.SelectedItem = file;
        }
    }

    /// <summary>
    /// The column heads take no pointer, no focus and no place among the rows Narrator reads: they
    /// are no row (a container used again for a row has all of these back). A hairline rule is
    /// over each folder but the first.
    /// </summary>
    private void OnFolderContainerChanging(ListViewBase sender, ContainerContentChangingEventArgs args)
    {
        bool heads = args.Item is FolderHeads;
        var container = args.ItemContainer;
        container.IsHitTestVisible = !heads;
        container.IsTabStop = !heads;
        if (heads)
        {
            AutomationProperties.SetAccessibilityView(container, AccessibilityView.Raw);
        }
        else
        {
            container.ClearValue(AutomationProperties.AccessibilityViewProperty);
        }
        if (container.ContentTemplateRoot is FrameworkElement root && root.FindName("FolderRule") is UIElement rule)
        {
            rule.Visibility = Ui.Shown(args.ItemIndex > 0);
        }
        // (A file's row taken for another starts without the pointer's darkening on its cover.)
        if (args.Phase == 0)
        {
            ShowCoverHover(container.ContentTemplateRoot, false);
        }
    }

    private void OnFolderDoubleTapped(object sender, DoubleTappedRoutedEventArgs e) => PlayInFolder(RowOf(e));

    private void OnFolderKeyDown(object sender, KeyRoutedEventArgs e)
    {
        if (e.Key == VirtualKey.Enter && FolderList.SelectedItem is TrackItem row)
        {
            PlayInFolder(row);
            e.Handled = true;
        }
        else if (e.Key == VirtualKey.Back && Library.CanGoUp)
        {
            Library.FolderUp();
            e.Handled = true;
        }
    }

    private void OnFolderFilePlay(object sender, RoutedEventArgs e) => PlayInFolder((sender as FrameworkElement)?.Tag as TrackItem);

    /// <summary>A click on a file's cover plays the files listed from it (as the Tracks section's).</summary>
    private void OnFolderCoverTapped(object sender, TappedRoutedEventArgs e)
    {
        PlayInFolder((sender as FrameworkElement)?.Tag as TrackItem);
        e.Handled = true;
    }

    /// <summary>A file of the folder played: the files listed, from that one.</summary>
    private void PlayInFolder(TrackItem? row)
    {
        int at = row is null ? -1 : IndexOf(Library.FolderTracks, row);
        if (at >= 0)
        {
            _ = Library.PlayInFolderAsync(Library.FolderTracks, at);
        }
    }

    private void OnFolderPlayAll(object sender, RoutedEventArgs e)
    {
        if (Library.Folder is { } folder)
        {
            _ = Library.PlayFolderAsync(folder);
        }
    }

    private void OnFolderShuffle(object sender, RoutedEventArgs e)
    {
        if (Library.Folder is { } folder)
        {
            _ = Library.ShuffleFolderAsync(folder);
        }
    }

    /// <summary>The open folder's "…": its actions but Play and Shuffle, which are keys beside it.</summary>
    private void OnFolderBarMenuOpening(object sender, object e)
    {
        if (sender is MenuFlyout menu && Library.Folder is { } folder)
        {
            FillFolderMenu(menu, folder, FolderMoreKey, playKeys: false);
        }
    }

    /// <summary>A folder row's menu (a right-click), made as it opens.</summary>
    private void OnFolderMenuOpening(object sender, object e)
    {
        if (sender is MenuFlyout { Target: FrameworkElement { DataContext: FolderItem row } at } menu)
        {
            FillFolderMenu(menu, row.Node, at, playKeys: true);
        }
    }

    /// <summary>
    /// A folder's actions (the Mac's FolderActions): Play, Shuffle, Add to queue, Add to playlist,
    /// Open the album (when every track in it is from one), and, for a folder inside a library
    /// folder, "Don't show this folder".
    /// </summary>
    private void FillFolderMenu(MenuFlyout menu, FolderNode folder, FrameworkElement near, bool playKeys)
    {
        var s = Library.Strings;
        menu.Items.Clear();
        void Add(string key, string glyph, Action act)
        {
            var item = new MenuFlyoutItem { Text = s.T(key), Icon = new FontIcon { Glyph = glyph } };
            item.Click += (_, _) => act();
            menu.Items.Add(item);
        }
        if (playKeys)
        {
            Add("common.play", "\uE768", () => _ = Library.PlayFolderAsync(folder));
            Add("common.shuffle", "\uE8B1", () => _ = Library.ShuffleFolderAsync(folder));
        }
        Add("lib.enqueue", "\uE710", () => _ = Library.EnqueueFolderAsync(folder));
        Add("pl.add", "\uE90B", () =>
            PlaylistPickerFlyout.Show(near, PlaylistStore.EntriesOf(Library.AllTracksOf(folder)), folder.Name, s.Tn("lib.nTracks", folder.TrackCount), inWindow: session.Options.Snapshot is not null));
        if (Library.AlbumOf(folder) is { } album)
        {
            Add("lib.openAlbum", "\uE93C", () => Library.Open(album));
        }
        if (folder.Parent is not null)
        {
            menu.Items.Add(new MenuFlyoutSeparator());
            Add("lib.hideFolder", "\uED1A", () => _ = HideFolderAsync(folder));
        }
    }

    /// <summary>"Don't show this folder": asked first ("Skip the folder “Live” with everything in it?"), then skipped as the music folders dialog skips one.</summary>
    private async Task HideFolderAsync(FolderNode folder)
    {
        if (hidingFolder || XamlRoot is null)
        {
            return;
        }
        hidingFolder = true;
        var s = Library.Strings;
        var ask = new ContentDialog
        {
            XamlRoot = XamlRoot,
            Title = s.T("lib.hideFolderAsk", ("name", folder.Name)),
            PrimaryButtonText = s.T("lib.skip"),
            CloseButtonText = s.T("pl.cancel"),
            DefaultButton = ContentDialogButton.Close,
            FlowDirection = Ui.FlowOf(s),
            Style = (Style)Application.Current.Resources["DefaultContentDialogStyle"],
        };
        try
        {
            if (await ask.ShowAsync() == ContentDialogResult.Primary)
            {
                await Library.SkipFolderAsync(folder);
            }
        }
        catch (Exception)
        {
            // (Another dialog was up.)
        }
        finally
        {
            hidingFolder = false;
        }
    }

    // MARK: The album page

    private void ShowAlbumCrumbs() =>
        AlbumCrumbs.ItemsSource = Library.OpenAlbum is { } album ? new List<Crumb> { new(Library.AlbumCrumb, null), new(album.Title, album.Id) } : null;

    private void OnAlbumCrumbClicked(BreadcrumbBar sender, BreadcrumbBarItemClickedEventArgs args)
    {
        if (args.Index == 0)
        {
            Library.CloseAlbum();
        }
    }

    private void OnAlbumPlay(object sender, RoutedEventArgs e)
    {
        if (Library.OpenAlbum is { } album)
        {
            _ = Library.PlayAlbumAsync(album);
        }
    }

    private void OnAlbumShuffle(object sender, RoutedEventArgs e)
    {
        if (Library.OpenAlbum is { } album)
        {
            _ = Library.ShuffleAlbumAsync(album);
        }
    }

    private void OnAlbumEnqueue(object sender, RoutedEventArgs e)
    {
        if (Library.OpenAlbum is { } album)
        {
            _ = Library.EnqueueAlbumAsync(album);
        }
    }

    private void OnAlbumShowInFolders(object sender, RoutedEventArgs e) => Library.ShowInFolders();

    /// <summary>"Don't show this folder" for the album's own: asked first, as in the Folders section; its page then closes.</summary>
    private void OnAlbumHideFolder(object sender, RoutedEventArgs e)
    {
        if (Library.AlbumFolder is { } folder)
        {
            _ = HideFolderAsync(folder);
        }
    }

    /// <summary>"Add to playlist": the album's tracks.</summary>
    private void OnAlbumAddToPlaylist(object sender, RoutedEventArgs e)
    {
        if (Library.OpenAlbum is { } album && sender is FrameworkElement key)
        {
            PlaylistPickerFlyout.Show(key, PlaylistStore.EntriesOf(Library.AlbumTracks), album.Title, album.Artist, inWindow: session.Options.Snapshot is not null);
        }
    }

    private void OnRowAddToPlaylist(object sender, RoutedEventArgs e)
    {
        if ((sender as FrameworkElement)?.Tag is TrackItem row)
        {
            var near = (FrameworkElement?)AlbumTrackList.ContainerFromItem(row) ?? (FrameworkElement?)TrackList.ContainerFromItem(row) ?? (FrameworkElement?)FolderList.ContainerFromItem(row) ?? AlbumAddKey;
            PlaylistPickerFlyout.Show(near, PlaylistStore.EntriesOf(new[] { row }), row.Title, row.Artist);
        }
    }

    private void OnAlbumRowPlay(object sender, RoutedEventArgs e) => PlayAlbumFrom((sender as FrameworkElement)?.Tag as TrackItem);

    private void OnCheckQuality(object sender, RoutedEventArgs e) => _ = Library.CheckQualityAsync();

    private bool ripAsked;

    /// <summary>"Verify the rip": asked first (the one thing in the library that goes online), then checked.</summary>
    private async void OnCheckRip(object sender, RoutedEventArgs e)
    {
        if (ripAsked || XamlRoot is null)
        {
            return;
        }
        ripAsked = true;
        bool yes = false;
        try
        {
            yes = await new RipDialog(session) { XamlRoot = XamlRoot }.ShowAsync() == ContentDialogResult.Primary;
        }
        catch (Exception)
        {
            // (Another dialog was up.)
        }
        finally
        {
            ripAsked = false;
        }
        if (yes)
        {
            await Library.CheckRipAsync();
        }
    }

    private void OnQualityBadge(object sender, RoutedEventArgs e)
    {
        if ((sender as FrameworkElement)?.Tag is TrackItem row)
        {
            _ = ShowQualityAsync(row);
        }
    }

    private bool qualityUp;

    /// <summary>A track's quality report, in its dialog (one at a time).</summary>
    private async Task ShowQualityAsync(TrackItem row)
    {
        if (qualityUp || XamlRoot is null || Library.QualityOf(row) is not { } report)
        {
            return;
        }
        qualityUp = true;
        try
        {
            await new QualityDialog(session, row, report, Library.DynamicsOf(row.Path)) { XamlRoot = XamlRoot }.ShowAsync();
        }
        catch (Exception)
        {
            // (Another dialog was up.)
        }
        finally
        {
            qualityUp = false;
        }
    }

    private void OnAlbumHeart(object sender, RoutedEventArgs e) => _ = Library.ToggleAlbumFavoriteAsync();

    /// <summary>The artist under the title: their albums, in Artists.</summary>
    private void OnAlbumArtist(object sender, RoutedEventArgs e)
    {
        if (Library.AlbumTracks.FirstOrDefault() is { } first)
        {
            Library.Goto(new LibraryGoto(true, first.Path, null, null));
        }
    }

    private void OnAlbumTrackDoubleTapped(object sender, DoubleTappedRoutedEventArgs e) => PlayAlbumFrom(RowOf(e));

    private void OnAlbumTrackKeyDown(object sender, KeyRoutedEventArgs e)
    {
        if (e.Key == VirtualKey.Enter && AlbumTrackList.SelectedItem is TrackItem row)
        {
            PlayAlbumFrom(row);
            e.Handled = true;
        }
    }

    private void PlayAlbumFrom(TrackItem? row)
    {
        if (Library.OpenAlbum is { } album && row is not null && IndexOf(Library.AlbumTracks, row) is int at and >= 0)
        {
            _ = Library.PlayAlbumAsync(album, at);
        }
    }
}

/// <summary>The files' column heads in the Folders section's list, between its folders and its files: <paramref name="WithAlbum"/> while a search finds them.</summary>
public sealed record FolderHeads(bool WithAlbum);

/// <summary>The Folders section's list holds folders, the files' heads and the files: each its own row (a search's files say their album).</summary>
public sealed partial class FolderEntryTemplates : DataTemplateSelector
{
    public DataTemplate? Folder { get; set; }

    public DataTemplate? Heads { get; set; }

    public DataTemplate? Track { get; set; }

    public DataTemplate? Hit { get; set; }

    /// <summary>The list shows a search's finds (set by the page before it hands the list over).</summary>
    public bool Searching { get; set; }

    protected override DataTemplate? SelectTemplateCore(object item) => item switch
    {
        FolderItem => Folder,
        FolderHeads => Heads,
        _ => Searching ? Hit : Track,
    };

    protected override DataTemplate? SelectTemplateCore(object item, DependencyObject container) => SelectTemplateCore(item);
}
