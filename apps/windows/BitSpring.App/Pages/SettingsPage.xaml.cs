using System.ComponentModel;
using BitSpring.Model;
using CommunityToolkit.WinUI.Controls;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.Windows.Storage.Pickers;

namespace BitSpring.App.Pages;

/// <summary>
/// The settings page over its model (<see cref="SettingsStore"/>). The lists (the languages, the
/// crossfade's lengths) are kept in step with the model here: their words when the language
/// changes, their choice when the setting does. Escape, the back arrow, Alt+← and the mouse's
/// back key all return to the section the page was opened over. The backup's files are picked
/// with the system's save and open dialogs, here; what is in them is the model's. The library's
/// tabs are the library's own (<see cref="LibraryStore.Tabs"/>): their rows are made here.
/// </summary>
public sealed partial class SettingsPage : Page
{
    private readonly Session session = Session.Current;
    private bool syncing;

    public SettingsPage()
    {
        InitializeComponent();
        MakeTabRows();
        Loaded += (_, _) =>
        {
            Settings.PropertyChanged += OnSettingsChanged;
            Library.PropertyChanged += OnLibraryChanged;
            Sync();
            SyncTabs();
            _ = Settings.LoadRemoteAsync();
            if (session.Options is { Open: "settings", ScrollToEnd: true })
            {
                // (For a look at the page's foot: --open=settings --scroll=end.)
                LayoutUpdated += ScrollOnce;
            }
        };
        Unloaded += (_, _) =>
        {
            Settings.PropertyChanged -= OnSettingsChanged;
            Library.PropertyChanged -= OnLibraryChanged;
        };
        PointerPressed += OnPointerPressed;
    }

    public PlayerStore Store => session.Store;

    public SettingsStore Settings => session.Settings;

    public UpdateStore Updates => session.Updates;

    public LibraryStore Library => session.Library;

    private void OnCheckUpdates(object sender, RoutedEventArgs e) => _ = Updates.CheckAsync(manual: true);

    private void OnShowUpdate(object sender, RoutedEventArgs e) => Updates.ShowAgain();

    private void ScrollOnce(object? sender, object e)
    {
        if (Scroller.ScrollableHeight > 0)
        {
            LayoutUpdated -= ScrollOnce;
            Scroller.ChangeView(null, Scroller.ScrollableHeight, null, disableAnimation: true);
        }
    }

    private void OnSettingsChanged(object? sender, PropertyChangedEventArgs e) => Sync();

    private void Sync()
    {
        syncing = true;
        try
        {
            SyncList(LanguageBox, Settings.Languages, Settings.LanguageIndex);
            SyncList(CrossfadeLength, Settings.CrossfadeChoices, Settings.CrossfadeIndex);
        }
        finally
        {
            syncing = false;
        }
    }

    private static void SyncList(ComboBox box, IReadOnlyList<string> items, int index)
    {
        if (box.ItemsSource is not IReadOnlyList<string> shown || !shown.SequenceEqual(items))
        {
            box.ItemsSource = items.ToList();
        }
        if (box.SelectedIndex != index)
        {
            box.SelectedIndex = index;
        }
    }

    private void OnBackClick(object sender, RoutedEventArgs e) => session.LeaveSettings();

    /// <summary>The mouse's back key: back too.</summary>
    private void OnPointerPressed(object sender, PointerRoutedEventArgs e)
    {
        if (e.GetCurrentPoint(this).Properties.IsXButton1Pressed)
        {
            e.Handled = true;
            session.LeaveSettings();
        }
    }

    private void OnFadesToggled(object sender, RoutedEventArgs e) => Settings.SetFades(FadesSwitch.IsOn);

    private void OnFolderPlayOnToggled(object sender, RoutedEventArgs e) => Settings.SetFolderPlayOn(FolderPlayOnSwitch.IsOn);

    private void OnPlayOnPlugToggled(object sender, RoutedEventArgs e) => Settings.SetPlayOnPlug(PlayOnPlugSwitch.IsOn);

    private void OnCrossfadeToggled(object sender, RoutedEventArgs e) => Settings.SetCrossfade(CrossfadeSwitch.IsOn);

    private void OnCrossfadeLengthPicked(object sender, SelectionChangedEventArgs e)
    {
        if (!syncing && CrossfadeLength.SelectedIndex >= 0 && CrossfadeLength.SelectedIndex != Settings.CrossfadeIndex)
        {
            Settings.PickCrossfadeLength(CrossfadeLength.SelectedIndex);
        }
    }

    private void OnLanguagePicked(object sender, SelectionChangedEventArgs e)
    {
        if (!syncing && LanguageBox.SelectedIndex >= 0 && LanguageBox.SelectedIndex != Settings.LanguageIndex)
        {
            Settings.PickLanguage(LanguageBox.SelectedIndex);
        }
    }

    private void OnRatingsToggled(object sender, RoutedEventArgs e)
    {
        if (RatingsSwitch.IsOn != Settings.Ratings)
        {
            Settings.SetRatings(RatingsSwitch.IsOn);
        }
    }

    private void OnLyricsToggled(object sender, RoutedEventArgs e)
    {
        if (LyricsSwitch.IsOn != Settings.LyricsOnline)
        {
            Settings.SetLyricsOnline(LyricsSwitch.IsOn);
        }
    }

    // MARK: The library's tabs

    /// <summary>A place in the list of the library's tabs: whichever tab stands there now, its keys and its switch.</summary>
    private sealed record TabRow(SettingsCard Card, Button Up, Button Down, ToggleSwitch Shown);

    private readonly List<TabRow> tabRows = [];

    /// <summary>
    /// A row for each place in the list. The rows stay where they are and show the tab at their
    /// place (<see cref="SyncTabs"/>), so a move takes no key away from under the keyboard's focus.
    /// </summary>
    private void MakeTabRows()
    {
        for (int i = 0; i < Library.Tabs.Count; i++)
        {
            int place = i;
            var up = TabKey("\uE70E");
            var down = TabKey("\uE70D");
            var shown = new ToggleSwitch { OnContent = "", OffContent = "", MinWidth = 0 };
            up.Click += (_, _) => MoveTab(place, -1);
            down.Click += (_, _) => MoveTab(place, 1);
            shown.Toggled += (_, _) =>
            {
                if (!syncing && Library.Tabs[place] is var tab && shown.IsOn != tab.Shown)
                {
                    Library.SetTabShown(tab.View, shown.IsOn);
                }
            };
            var keys = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4, Children = { up, down, shown } };
            var card = new SettingsCard { Content = keys };
            tabRows.Add(new TabRow(card, up, down, shown));
            TabsCard.Items.Add(card);
        }
    }

    private static Button TabKey(string glyph) => new()
    {
        Width = 32,
        Height = 32,
        Content = new FontIcon { Glyph = glyph, FontSize = 12, Style = (Style)Application.Current.Resources["GlyphIcon"] },
        Style = (Style)Application.Current.Resources["SubtleButtonStyle"],
    };

    /// <summary>Each row's tab, in words and switches: the last one shown can't be hidden, the first can't go up nor the last down.</summary>
    private void SyncTabs()
    {
        var s = Store.Strings;
        var tabs = Library.Tabs;
        int count = tabs.Count(t => t.Shown);
        syncing = true;
        try
        {
            for (int i = 0; i < tabRows.Count; i++)
            {
                var (card, up, down, shown) = tabRows[i];
                string name = s.T($"lib.{tabs[i].View.Name()}");
                card.Header = name;
                Name(up, s.T("settings.libTabUp", ("name", name)));
                Name(down, s.T("settings.libTabDown", ("name", name)));
                AutomationProperties.SetName(shown, name);
                up.IsEnabled = i > 0;
                down.IsEnabled = i < tabRows.Count - 1;
                shown.IsOn = tabs[i].Shown;
                shown.IsEnabled = !tabs[i].Shown || count > 1;
            }
        }
        finally
        {
            syncing = false;
        }

        static void Name(Button key, string label)
        {
            AutomationProperties.SetName(key, label);
            ToolTipService.SetToolTip(key, label);
        }
    }

    /// <summary>The tab at <paramref name="place"/> a place up or down; the focus goes with it, to the same key (at an end, to the one that still moves it).</summary>
    private void MoveTab(int place, int by)
    {
        int to = place + by;
        if (to < 0 || to >= tabRows.Count)
        {
            return;
        }
        Library.MoveTab(Library.Tabs[place].View, by);
        var row = tabRows[to];
        var key = by < 0 ? row.Up : row.Down;
        (key.IsEnabled ? key : by < 0 ? row.Down : row.Up).Focus(FocusState.Programmatic);
    }

    private void OnTabsReset(object sender, RoutedEventArgs e) => Library.ResetTabs();

    private void OnLibraryChanged(object? sender, PropertyChangedEventArgs e)
    {
        if (e.PropertyName is nameof(LibraryStore.Tabs) or nameof(LibraryStore.Strings))
        {
            SyncTabs();
        }
    }

    /// <summary>The phone remote on or off: on, the core listens on the local network.</summary>
    private void OnRemoteToggled(object sender, RoutedEventArgs e)
    {
        if (RemoteSwitch.IsOn != Settings.RemoteOn)
        {
            _ = Settings.SetRemoteAsync(RemoteSwitch.IsOn);
        }
    }

    // MARK: Backup

    /// <summary>Every setting to a file: the system's save dialog names it ("BitSpring settings 2026-12-13.json").</summary>
    private async void OnBackupSave(object sender, RoutedEventArgs e)
    {
        var picker = new FileSavePicker(session.Window)
        {
            SuggestedFileName = SettingsStore.BackupFileName(DateTime.Now),
            SuggestedStartLocation = PickerLocationId.DocumentsLibrary,
        };
        picker.FileTypeChoices.Add("JSON", [".json"]);
        var file = await picker.PickSaveFileAsync();
        if (file is null)
        {
            return;
        }
        string path = file.Path;
        await Settings.SaveBackupAsync(async text =>
        {
            // (Beside it first, then in its place: a failed write leaves the backup there before.)
            await SettingsBackup.WriteFileAsync(path, text);
            return Path.GetFileName(path);
        });
    }

    /// <summary>
    /// A backup file to restore, from the system's open dialog: read (only up to the bound a
    /// backup can be), checked, then asked about. The yes stages it and the app starts again.
    /// </summary>
    private async void OnBackupRestore(object sender, RoutedEventArgs e)
    {
        var picker = new FileOpenPicker(session.Window) { ViewMode = PickerViewMode.List, SuggestedStartLocation = PickerLocationId.DocumentsLibrary };
        picker.FileTypeChoices.Add("JSON", [".json"]);
        var file = await picker.PickSingleFileAsync();
        if (file is null)
        {
            return;
        }
        string path = file.Path;
        await Settings.OpenBackupAsync(async () =>
        {
            await using var input = File.OpenRead(path);
            return await SettingsBackup.ReadTextAsync(input);
        });
        if (Settings.BackupQuestion is not { } question || XamlRoot is null)
        {
            return;
        }
        var s = Store.Strings;
        var ask = new ContentDialog
        {
            XamlRoot = XamlRoot,
            FlowDirection = Ui.FlowOf(s),
            Title = s.T("settings.backupRestore"),
            Content = new TextBlock { Text = question, TextWrapping = TextWrapping.Wrap },
            PrimaryButtonText = s.T("settings.backupRestoreNow"),
            CloseButtonText = s.T("pl.cancel"),
            DefaultButton = ContentDialogButton.Close,
        };
        if (await ask.ShowAsync() == ContentDialogResult.Primary)
        {
            await Settings.ConfirmRestoreAsync();
        }
        else
        {
            Settings.CancelRestore();
        }
    }

    /// <summary>A new address cuts off every phone that has the old one: asked about first.</summary>
    private async void OnNewAddressClick(object sender, RoutedEventArgs e)
    {
        var s = Store.Strings;
        var ask = new ContentDialog
        {
            XamlRoot = XamlRoot,
            FlowDirection = Ui.FlowOf(s),
            Title = s.T("remote.newAddress"),
            Content = new TextBlock { Text = s.T("remote.newHelp"), TextWrapping = TextWrapping.Wrap },
            PrimaryButtonText = s.T("remote.newAddress"),
            CloseButtonText = s.T("pl.cancel"),
            DefaultButton = ContentDialogButton.Close,
        };
        if (await ask.ShowAsync() == ContentDialogResult.Primary)
        {
            await Settings.NewAddressAsync();
        }
    }
}
