using System.ComponentModel;
using BitSpring.Model;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;

namespace BitSpring.App.Pages;

/// <summary>
/// The settings page over its model (<see cref="SettingsStore"/>). The lists (the languages, the
/// crossfade's lengths) are kept in step with the model here: their words when the language
/// changes, their choice when the setting does. Escape, the back arrow, Alt+← and the mouse's
/// back key all return to the section the page was opened over.
/// </summary>
public sealed partial class SettingsPage : Page
{
    private readonly Session session = Session.Current;
    private bool syncing;

    public SettingsPage()
    {
        InitializeComponent();
        Loaded += (_, _) =>
        {
            Settings.PropertyChanged += OnSettingsChanged;
            Sync();
            _ = Settings.LoadRemoteAsync();
            if (session.Options is { Open: "settings", ScrollToEnd: true })
            {
                // (For a look at the page's foot: --open=settings --scroll=end.)
                LayoutUpdated += ScrollOnce;
            }
        };
        Unloaded += (_, _) => Settings.PropertyChanged -= OnSettingsChanged;
        PointerPressed += OnPointerPressed;
    }

    public PlayerStore Store => session.Store;

    public SettingsStore Settings => session.Settings;

    public UpdateStore Updates => session.Updates;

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

    /// <summary>The phone remote on or off: on, the core listens on the local network.</summary>
    private void OnRemoteToggled(object sender, RoutedEventArgs e)
    {
        if (RemoteSwitch.IsOn != Settings.RemoteOn)
        {
            _ = Settings.SetRemoteAsync(RemoteSwitch.IsOn);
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
