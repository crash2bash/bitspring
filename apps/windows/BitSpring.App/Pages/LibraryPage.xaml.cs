using System.ComponentModel;
using System.Numerics;
using BitSpring.App.Controls;
using BitSpring.App.Theme;
using BitSpring.Model;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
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
                SyncViews();
                Arrange();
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
                MakeHeads();
                ShowFolder();
                ShowAlbumCrumbs();
                break;
            case nameof(LibraryStore.FolderRows) or nameof(LibraryStore.FolderTracks) or nameof(LibraryStore.FolderChain):
                ShowFolder();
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
        double tools = SearchLeast + Math.Max(Width(Sort), Width(ShuffleAll)) + Width(Filters) + Width(Counter) + Tools.ColumnSpacing * 4;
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

    private void SyncViews()
    {
        syncing = true;
        Views.SelectedItem = Views.Items[(int)Library.View];
        syncing = false;
    }

    private void OnViewChanged(SelectorBar sender, SelectorBarSelectionChangedEventArgs args)
    {
        int picked = sender.Items.IndexOf(sender.SelectedItem);
        if (!syncing && picked >= 0)
        {
            Library.View = (LibView)picked;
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

    private void OnShuffleAll(object sender, RoutedEventArgs e) => _ = Library.ShuffleAsync(Library.TrackList);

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
                HorizontalContentAlignment = figure ? HorizontalAlignment.Right : HorizontalAlignment.Left,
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

    private void OnTrackDoubleTapped(object sender, DoubleTappedRoutedEventArgs e) => PlayIn(Library.TrackList, RowOf(e));

    private void OnTrackKeyDown(object sender, KeyRoutedEventArgs e)
    {
        if (e.Key == VirtualKey.Enter && TrackList.SelectedItem is TrackItem row)
        {
            PlayIn(Library.TrackList, row);
            e.Handled = true;
        }
    }

    /// <summary>A row picked: its list plays, from it.</summary>
    private void PlayIn(IReadOnlyList<TrackItem> list, TrackItem? row)
    {
        int at = row is null ? -1 : IndexOf(list, row);
        if (at >= 0)
        {
            _ = Library.PlayFromAsync(list, at);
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

    /// <summary>The path bar (the library folders' list first, where there are several) and the folders and files of the folder shown.</summary>
    private void ShowFolder()
    {
        var s = Library.Strings;
        var chain = Library.FolderChain;
        List<Crumb> crumbs = [];
        bool several = chain.Count == 0 || chain[0].Parent is null && Library.Folder is not null && !IsOnlyRoot(chain[0]);
        if (several)
        {
            crumbs.Add(new Crumb(s.T("lib.folders"), null));
        }
        crumbs.AddRange(chain.Select((f, i) => new Crumb(i == 0 ? f.Path : f.Name, f.Path)));
        FolderCrumbs.ItemsSource = crumbs;
        List<object> entries = [.. Library.FolderRows, .. Library.FolderTracks];
        FolderList.ItemsSource = entries;
    }

    /// <summary>The one library folder (the section starts inside it: no list of them above).</summary>
    private bool IsOnlyRoot(FolderNode node) => Library.Status is { Folders.Count: 1 } && node.Parent is null;

    private void OnFolderCrumbClicked(BreadcrumbBar sender, BreadcrumbBarItemClickedEventArgs args)
    {
        if (args.Item is Crumb crumb)
        {
            Library.OpenFolder(crumb.Path);
        }
    }

    private void OnFolderUp(object sender, RoutedEventArgs e) => Library.FolderUp();

    private void OnFolderItemClick(object sender, ItemClickEventArgs e)
    {
        if (e.ClickedItem is FolderItem folder)
        {
            Library.OpenFolder(folder.Path);
        }
    }

    private void OnFolderDoubleTapped(object sender, DoubleTappedRoutedEventArgs e) => PlayIn(Library.FolderTracks, RowOf(e));

    private void OnFolderKeyDown(object sender, KeyRoutedEventArgs e)
    {
        if (e.Key == VirtualKey.Enter && FolderList.SelectedItem is TrackItem row)
        {
            PlayIn(Library.FolderTracks, row);
            e.Handled = true;
        }
        else if (e.Key == VirtualKey.Back && Library.CanGoUp)
        {
            Library.FolderUp();
            e.Handled = true;
        }
    }

    private void OnFolderPlayAll(object sender, RoutedEventArgs e) => _ = Library.PlayFromAsync(Library.FolderAllTracks(), 0);

    private void OnFolderShuffle(object sender, RoutedEventArgs e) => _ = Library.ShuffleAsync(Library.FolderAllTracks());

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
            var near = (FrameworkElement?)AlbumTrackList.ContainerFromItem(row) ?? (FrameworkElement?)TrackList.ContainerFromItem(row) ?? AlbumAddKey;
            PlaylistPickerFlyout.Show(near, PlaylistStore.EntriesOf(new[] { row }), row.Title, row.Artist);
        }
    }

    private void OnAlbumRowPlay(object sender, RoutedEventArgs e) => PlayAlbumFrom((sender as FrameworkElement)?.Tag as TrackItem);

    private void OnCheckQuality(object sender, RoutedEventArgs e) => _ = Library.CheckQualityAsync();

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

/// <summary>The Folders section's list holds folders and tracks: each its own row.</summary>
public sealed partial class FolderEntryTemplates : DataTemplateSelector
{
    public DataTemplate? Folder { get; set; }

    public DataTemplate? Track { get; set; }

    protected override DataTemplate? SelectTemplateCore(object item) => item is FolderItem ? Folder : Track;

    protected override DataTemplate? SelectTemplateCore(object item, DependencyObject container) => SelectTemplateCore(item);
}
