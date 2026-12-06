using System.Collections.ObjectModel;
using System.ComponentModel;
using System.Numerics;
using BitSpring.App.Pages;
using BitSpring.App.Theme;
using BitSpring.Model;
using Microsoft.UI.Input;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.Windows.Storage.Pickers;
using Windows.System;
using Windows.UI.Core;

namespace BitSpring.App.Controls;

/// <summary>
/// The Playlists section's two columns (see PlaylistsView.xaml). The lists come bound from the
/// <see cref="PlaylistStore"/>; the lines go through a collection of the view's own, so the list
/// can be reordered by dragging, and each drop is told to the store as a move.
/// </summary>
public sealed partial class PlaylistsView : UserControl
{
    private readonly Session session = Session.Current;
    private readonly ObservableCollection<PlaylistEntryItem> lines = [];
    private bool syncing;
    private Glow? headShadow;
    /// <summary>The playlist the rename field was opened for: what is typed goes to it, whichever is open by then.</summary>
    private string? renaming;
    private int dragFrom = -1;
    private bool dialogUp;

    public PlaylistsView()
    {
        InitializeComponent();
        LineList.ItemsSource = lines;
        Loaded += OnLoaded;
        Unloaded += OnUnloaded;
    }

    public PlaylistStore Playlists => session.Playlists;

    public PlayerStore Store => session.Store;

    private void OnLoaded(object sender, RoutedEventArgs e)
    {
        Playlists.PropertyChanged += OnPlaylistsChanged;
        Store.PropertyChanged += OnStoreChanged;
        headShadow ??= Glow.Under(HeadShadowHost, HeadShadowShape, Microsoft.UI.Colors.Black, 0.45f, 18, new Vector2(0, 8));
        SyncLines();
        SyncPicked();
        ShowReport();
        MakeExportMenu();
        MakeFindKeys();
        Arrange();
    }

    private void OnUnloaded(object sender, RoutedEventArgs e)
    {
        Playlists.PropertyChanged -= OnPlaylistsChanged;
        Store.PropertyChanged -= OnStoreChanged;
    }

    private void OnStoreChanged(object? sender, PropertyChangedEventArgs e)
    {
        if (e.PropertyName == nameof(PlayerStore.Strings))
        {
            MakeExportMenu();
            MakeFindKeys();
        }
    }

    private void OnPlaylistsChanged(object? sender, PropertyChangedEventArgs e)
    {
        switch (e.PropertyName)
        {
            case nameof(PlaylistStore.Entries) or nameof(PlaylistStore.IsSmart):
                SyncLines();
                break;
            case nameof(PlaylistStore.OpenItem) or nameof(PlaylistStore.Lists):
                SyncPicked();
                Arrange();
                break;
            case nameof(PlaylistStore.Report):
                ShowReport();
                break;
            case nameof(PlaylistStore.FindOn):
                MakeFindKeys();
                break;
        }
    }

    /// <summary>None yet: the section's words; else the playlist open.</summary>
    private void Arrange()
    {
        bool none = Playlists.Loaded && Playlists.Lists.Count == 0;
        NonePane.Visibility = Ui.Shown(none);
        DetailPane.Visibility = Ui.Shown(!none && Playlists.OpenItem is not null);
    }

    /// <summary>
    /// The lines as the store has them, patched into the view's own collection in place (the store
    /// keeps the lines that didn't change: those stay, with their selection, focus and place).
    /// </summary>
    private void SyncLines()
    {
        var next = Playlists.Entries;
        for (int i = 0; i < next.Count; i++)
        {
            if (i == lines.Count)
            {
                lines.Add(next[i]);
            }
            else if (!ReferenceEquals(lines[i], next[i]))
            {
                int at = IndexOfFrom(next[i], i + 1);
                if (at > i && at < lines.Count)
                {
                    // (A line moved or one before it went: moved, not made again.)
                    lines.Move(at, i);
                }
                else
                {
                    lines[i] = next[i];
                }
            }
        }
        while (lines.Count > next.Count)
        {
            lines.RemoveAt(lines.Count - 1);
        }
        bool editable = !Playlists.IsSmart;
        LineList.CanDragItems = editable;
        LineList.CanReorderItems = editable;
        LineList.AllowDrop = editable;
    }

    private int IndexOfFrom(PlaylistEntryItem line, int from)
    {
        for (int i = from; i < lines.Count; i++)
        {
            if (ReferenceEquals(lines[i], line))
            {
                return i;
            }
        }
        return -1;
    }

    private void SyncPicked()
    {
        syncing = true;
        ListsList.SelectedItem = Playlists.OpenItem;
        syncing = false;
    }

    private void OnListPicked(object sender, SelectionChangedEventArgs e)
    {
        if (!syncing && ListsList.SelectedItem is PlaylistListItem item)
        {
            Playlists.Open(item.Id);
        }
    }

    // MARK: Making playlists

    /// <summary>"New": an empty playlist, its name ready to be typed.</summary>
    private async void OnNew(object sender, RoutedEventArgs e)
    {
        if (await Playlists.CreateAsync() is not null && IsLoaded)
        {
            RenameFlyout.ShowAt(RenameKey);
        }
    }

    private void OnNewSmart(object sender, RoutedEventArgs e) => _ = ShowSmartAsync(Playlists.NewSmart());

    /// <summary>The smart rules' editor, for a new smart playlist or the one open.</summary>
    public async Task ShowSmartAsync(SmartDraft draft)
    {
        if (dialogUp || XamlRoot is null)
        {
            return;
        }
        dialogUp = true;
        try
        {
            await new SmartDialog(session, draft) { XamlRoot = XamlRoot }.ShowAsync();
        }
        finally
        {
            dialogUp = false;
        }
    }

    /// <summary>Playlist files from elsewhere (M3U, PLS, XSPF, WPL, iTunes XML, CSV): each becomes a playlist.</summary>
    private async void OnImport(object sender, RoutedEventArgs e)
    {
        var picker = new FileOpenPicker(session.Window) { ViewMode = PickerViewMode.List, SuggestedStartLocation = PickerLocationId.DocumentsLibrary };
        picker.FileTypeFilter.Add("*");
        foreach (string ext in PlaylistEdits.ImportExtensions)
        {
            picker.FileTypeFilter.Add("." + ext);
        }
        var picked = await picker.PickMultipleFilesAsync();
        if (picked is { Count: > 0 })
        {
            await Playlists.ImportFilesAsync(picked.Select(f => f.Path).ToArray());
        }
    }

    private void OnPaste(object sender, RoutedEventArgs e) => _ = ShowPasteAsync();

    /// <summary>A list pasted as text.</summary>
    public async Task ShowPasteAsync()
    {
        if (dialogUp || XamlRoot is null)
        {
            return;
        }
        dialogUp = true;
        try
        {
            await new PlaylistPasteDialog(session) { XamlRoot = XamlRoot }.ShowAsync();
        }
        finally
        {
            dialogUp = false;
        }
    }

    // MARK: The playlist open

    private void OnPlay(object sender, RoutedEventArgs e) => _ = Playlists.PlayAsync();

    private void OnShuffle(object sender, RoutedEventArgs e) => _ = Playlists.ShuffleAsync();

    /// <summary>Export: one entry per format, with what it is for.</summary>
    private void MakeExportMenu()
    {
        var s = Store.Strings;
        ExportMenu.Items.Clear();
        foreach (var format in Enum.GetValues<PlaylistFormat>())
        {
            string ext = PlaylistEdits.Name(format);
            var item = new MenuFlyoutItem { Text = $"{ext.ToUpperInvariant()} — {s.T($"pl.fmt.{ext}")}", Tag = format };
            item.Click += OnExport;
            ExportMenu.Items.Add(item);
        }
    }

    /// <summary>The system's save dialog, then the file written in that format.</summary>
    private async void OnExport(object sender, RoutedEventArgs e)
    {
        if ((sender as FrameworkElement)?.Tag is not PlaylistFormat format || Playlists.OpenId is not { } id)
        {
            return;
        }
        string ext = PlaylistEdits.Name(format);
        var picker = new FileSavePicker(session.Window)
        {
            SuggestedFileName = Path.GetFileNameWithoutExtension(Playlists.ExportName(format)),
            SuggestedStartLocation = PickerLocationId.DocumentsLibrary,
        };
        picker.FileTypeChoices.Add(ext.ToUpperInvariant(), ["." + ext]);
        var picked = await picker.PickSaveFileAsync();
        if (picked is not null)
        {
            await Playlists.ExportAsync(id, picked.Path);
        }
    }

    private void OnRenameOpening(object sender, object e)
    {
        renaming = Playlists.OpenId;
        RenameBox.Text = Playlists.OpenItem?.Name ?? "";
        RenameBox.SelectAll();
    }

    private void OnRenameKey(object sender, KeyRoutedEventArgs e)
    {
        if (e.Key == VirtualKey.Enter)
        {
            e.Handled = true;
            CommitRename();
        }
    }

    private void OnRenameDone(object sender, RoutedEventArgs e) => CommitRename();

    private void CommitRename()
    {
        if (renaming is { } id)
        {
            _ = Playlists.RenameAsync(id, RenameBox.Text);
        }
        renaming = null;
        RenameFlyout.Hide();
    }

    /// <summary>More: into the queue, the smart rules, the missing looked for on a service, delete.</summary>
    private void OnMoreOpening(object sender, object e)
    {
        var s = Store.Strings;
        MoreMenu.Items.Clear();
        Add(s.T("lib.enqueue"), "", () => _ = Playlists.EnqueueAsync(), Playlists.CanPlay);
        if (Playlists.IsSmart)
        {
            Add(s.T("sp.edit"), "", () =>
            {
                if (Playlists.EditSmart() is { } draft)
                {
                    _ = ShowSmartAsync(draft);
                }
            });
        }
        foreach (string service in Playlists.FindOn)
        {
            string name = Streaming.ServiceName(service);
            Add(s.T("pl.findMissing", ("service", name)), "", () => _ = Playlists.FindMissingAsync(service));
        }
        MoreMenu.Items.Add(new MenuFlyoutSeparator());
        Add(s.T("pl.delete"), "", () => _ = ConfirmDeleteAsync());

        void Add(string text, string glyph, Action act, bool enabled = true)
        {
            var item = new MenuFlyoutItem { Text = text, Icon = new FontIcon { Glyph = glyph }, IsEnabled = enabled };
            item.Click += (_, _) => act();
            MoreMenu.Items.Add(item);
        }
    }

    /// <summary>Delete, once asked "Really delete?" (the web's second press, as a dialog).</summary>
    private async Task ConfirmDeleteAsync()
    {
        if (dialogUp || XamlRoot is null || Playlists.OpenItem is not { } open)
        {
            return;
        }
        var s = Store.Strings;
        var ask = new ContentDialog
        {
            XamlRoot = XamlRoot,
            Title = open.Name,
            Content = s.T("pl.deleteConfirm"),
            PrimaryButtonText = s.T("pl.delete"),
            CloseButtonText = s.T("pl.cancel"),
            DefaultButton = ContentDialogButton.Close,
            FlowDirection = Ui.FlowOf(s),
            Style = (Style)Application.Current.Resources["DefaultContentDialogStyle"],
        };
        dialogUp = true;
        try
        {
            if (await ask.ShowAsync() == ContentDialogResult.Primary && Playlists.OpenId == open.Id)
            {
                await Playlists.DeleteNowAsync();
            }
        }
        finally
        {
            dialogUp = false;
        }
    }

    private void MakeFindKeys()
    {
        var s = Store.Strings;
        FindMissingKeys.Children.Clear();
        foreach (string service in Playlists.FindOn)
        {
            var key = new HyperlinkButton
            {
                Content = s.T("pl.findMissing", ("service", Streaming.ServiceName(service))),
                Foreground = (Microsoft.UI.Xaml.Media.Brush)Application.Current.Resources["PorcelainBrush"],
                Padding = new Thickness(8, 2, 8, 2),
            };
            key.Click += (_, _) => _ = Playlists.FindMissingAsync(service);
            FindMissingKeys.Children.Add(key);
        }
    }

    private void ShowReport()
    {
        var report = Playlists.Report;
        ReportBar.IsOpen = report is { Count: > 0 };
        ReportBar.Visibility = Ui.Shown(ReportBar.IsOpen);
        if (report is not { Count: > 0 })
        {
            return;
        }
        var s = Store.Strings;
        ReportBar.Title = string.Join(" ", report.Select(r => r.Line));
        var missing = report.Where(r => r.MissingTitle is not null).ToList();
        ReportBar.Message = string.Join("\n", missing.Select(r => s.Sentences(r.MissingTitle + ": " + string.Join(s.T("list.sep"), r.Missing), r.Hint)));
    }

    private void OnHideReport(InfoBar sender, object args) => Playlists.HideReport();

    private void OnHideError(InfoBar sender, object args) => Playlists.HideError();

    private void OnHideNote(InfoBar sender, object args) => Playlists.HideNote();

    private void OnUndo(object sender, RoutedEventArgs e) => _ = Playlists.PutBackAsync();

    // MARK: The lines

    private static PlaylistEntryItem? LineOf(object sender) => (sender as FrameworkElement)?.Tag as PlaylistEntryItem;

    private void OnLineHeart(object sender, RoutedEventArgs e)
    {
        if (LineOf(sender) is { } line)
        {
            _ = Playlists.ToggleFavoriteAsync(line);
        }
    }

    private void OnLinePlay(object sender, RoutedEventArgs e)
    {
        if (LineOf(sender) is { } line)
        {
            _ = Playlists.PlayAsync(line.Index);
        }
    }

    private void OnLineAdd(object sender, RoutedEventArgs e)
    {
        if (LineOf(sender) is { } line && LineList.ContainerFromItem(line) is FrameworkElement row)
        {
            PlaylistPickerFlyout.Show(row, new[] { line.Entry.Entry }, line.Title);
        }
    }

    private void OnLineUp(object sender, RoutedEventArgs e)
    {
        if (LineOf(sender) is { } line)
        {
            _ = Playlists.MoveByAsync(line.Index, -1);
        }
    }

    private void OnLineDown(object sender, RoutedEventArgs e)
    {
        if (LineOf(sender) is { } line)
        {
            _ = Playlists.MoveByAsync(line.Index, +1);
        }
    }

    private void OnLineRemove(object sender, RoutedEventArgs e)
    {
        if (LineOf(sender) is { } line)
        {
            _ = Playlists.RemoveAsync(line.Index);
        }
    }

    private void OnLineDoubleTapped(object sender, DoubleTappedRoutedEventArgs e)
    {
        if ((e.OriginalSource as FrameworkElement)?.DataContext is PlaylistEntryItem { Available: true } line)
        {
            _ = Playlists.PlayAsync(line.Index);
        }
    }

    /// <summary>Enter plays from the line, Delete takes it out, Alt+↑/↓ moves it (focus follows it).</summary>
    private async void OnLineKey(object sender, KeyRoutedEventArgs e)
    {
        if (LineList.SelectedItem is not PlaylistEntryItem line)
        {
            return;
        }
        bool alt = InputKeyboardSource.GetKeyStateForCurrentThread(VirtualKey.Menu).HasFlag(CoreVirtualKeyStates.Down);
        switch (e.Key)
        {
            case VirtualKey.Enter when line.Available:
                e.Handled = true;
                await Playlists.PlayAsync(line.Index);
                break;
            case VirtualKey.Delete when !Playlists.IsSmart:
                e.Handled = true;
                int at = line.Index;
                await Playlists.RemoveAsync(at);
                FocusLine(Math.Min(at, lines.Count - 1));
                break;
            case VirtualKey.Up or VirtualKey.Down when alt && !Playlists.IsSmart:
                e.Handled = true;
                int by = e.Key == VirtualKey.Up ? -1 : 1;
                int to = line.Index + by;
                await Playlists.MoveByAsync(line.Index, by);
                FocusLine(to);
                break;
        }
    }

    private void FocusLine(int index)
    {
        if (index < 0 || index >= lines.Count)
        {
            return;
        }
        LineList.SelectedIndex = index;
        DispatcherQueue.TryEnqueue(() => (LineList.ContainerFromIndex(index) as Control)?.Focus(FocusState.Keyboard));
    }

    private void OnLinesDragStarting(object sender, DragItemsStartingEventArgs e)
    {
        if (Playlists.IsSmart || e.Items.FirstOrDefault() is not PlaylistEntryItem line)
        {
            e.Cancel = true;
            return;
        }
        dragFrom = line.Index;
    }

    /// <summary>A line dropped elsewhere in the list: the store moves it (before the line it now precedes).</summary>
    private void OnLinesDragged(ListViewBase sender, DragItemsCompletedEventArgs args)
    {
        int from = dragFrom;
        dragFrom = -1;
        if (from < 0 || args.Items.FirstOrDefault() is not PlaylistEntryItem line)
        {
            return;
        }
        int now = lines.IndexOf(line);
        if (now < 0 || now == from)
        {
            return;
        }
        _ = Playlists.MoveAsync(new[] { from }, now > from ? now + 1 : now);
    }
}
