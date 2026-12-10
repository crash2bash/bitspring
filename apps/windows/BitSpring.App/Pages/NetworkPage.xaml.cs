using System.ComponentModel;
using BitSpring.Model;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Navigation;
using Windows.System;

namespace BitSpring.App.Pages;

/// <summary>
/// The Network section over its model (<see cref="NetworkStore"/>): the servers, a folder open,
/// the sign-in form when a computer asks for one (or "Add a computer"). The network is looked at
/// only while the section is on screen (the servers listed, then searched for each time it opens).
/// </summary>
public sealed partial class NetworkPage : Page
{
    private readonly Session session = Session.Current;
    private NetworkSignInDialog? dialog;

    public NetworkPage()
    {
        InitializeComponent();
        FlowDirection = Ui.FlowOf(Store.Strings);
        Loaded += (_, _) =>
        {
            Network.PropertyChanged += OnNetworkChanged;
            Store.PropertyChanged += OnStoreChanged;
            Network.SetVisible(true);
            SyncSort();
            if (session.Rust is null && session.Options.Open is "network" or "network:signin")
            {
                _ = LookAsync(session.Options.Open);
            }
            if (Network.SignIn is not null)
            {
                AskSignIn();
            }
        };
        Unloaded += (_, _) =>
        {
            Network.PropertyChanged -= OnNetworkChanged;
            Store.PropertyChanged -= OnStoreChanged;
            Network.SetVisible(false);
        };
    }

    public PlayerStore Store => session.Store;

    public NetworkStore Network => session.Network;

    protected override void OnNavigatedFrom(NavigationEventArgs e)
    {
        base.OnNavigatedFrom(e);
        Network.SetVisible(false);
    }

    /// <summary>
    /// A look at the section over the stand-in (<c>--open=network</c>): an album of its media
    /// server open; <c>network:signin</c>: the form its studio computer asks for.
    /// </summary>
    private async Task LookAsync(string open)
    {
        await Network.ListAsync();
        if (open == "network:signin")
        {
            if (Network.Servers.FirstOrDefault(s => s.Host == FakeBackend.StudioHost) is { } studio)
            {
                await Network.OpenServerAsync(studio);
            }
            return;
        }
        if (Network.Servers.FirstOrDefault(s => s.Id == FakeBackend.MediaServerId) is not { } media)
        {
            return;
        }
        await Network.OpenServerAsync(media);
        if (Network.FolderRows.FirstOrDefault() is { } albums)
        {
            await Network.OpenFolderAsync(albums.Entry);
            if (Network.FolderRows.FirstOrDefault() is { } album)
            {
                await Network.OpenFolderAsync(album.Entry);
            }
        }
    }

    private void OnStoreChanged(object? sender, PropertyChangedEventArgs e)
    {
        if (e.PropertyName == nameof(PlayerStore.Strings))
        {
            FlowDirection = Ui.FlowOf(Store.Strings);
        }
    }

    private void OnNetworkChanged(object? sender, PropertyChangedEventArgs e)
    {
        if (e.PropertyName == nameof(NetworkStore.SignIn) && Network.SignIn is not null)
        {
            AskSignIn();
        }
        else if (e.PropertyName == nameof(NetworkStore.Sort))
        {
            SyncSort();
        }
        else if (e.PropertyName == nameof(NetworkStore.Crumbs))
        {
            // (Another level: from its top.)
            FolderPane.ChangeView(null, 0, null, true);
        }
    }

    // MARK: The bar

    private void OnCrumbClicked(BreadcrumbBar sender, BreadcrumbBarItemClickedEventArgs args) => Network.GoTo(args.Index);

    private void OnSearchAgain(object sender, RoutedEventArgs e) => _ = Network.DiscoverAsync();

    private void OnAddComputer(object sender, RoutedEventArgs e) => Network.AskSignIn();

    private void OnHideError(InfoBar sender, object args) => Network.HideError();

    /// <summary>Backspace (not while typing): a level up.</summary>
    private void OnBodyKey(object sender, KeyRoutedEventArgs e)
    {
        if (e.Key == VirtualKey.Back && Network.IsOpen && e.OriginalSource is not TextBox and not AutoSuggestBox and not PasswordBox)
        {
            Network.Up();
            e.Handled = true;
        }
    }

    // MARK: The sign-in

    /// <summary>The form the model asks for, one at a time; connected, the computer opens.</summary>
    private async void AskSignIn()
    {
        if (Network.SignIn is not { } ask || dialog is not null || XamlRoot is null)
        {
            return;
        }
        Network.SignInShown();
        dialog = new NetworkSignInDialog(session, ask) { XamlRoot = XamlRoot };
        try
        {
            await dialog.ShowAsync();
            if (dialog.Added is { } server)
            {
                await Network.OpenServerAsync(server);
            }
        }
        catch (Exception)
        {
            // (Another dialog was up: the form isn't shown; the server can be clicked again.)
        }
        finally
        {
            dialog = null;
        }
    }

    // MARK: The servers

    private void OnServerClick(object sender, ItemClickEventArgs e)
    {
        if (e.ClickedItem is NetServerItem row)
        {
            _ = Network.OpenServerAsync(row.Server);
        }
    }

    private void OnForget(object sender, RoutedEventArgs e)
    {
        if (sender is FrameworkElement { Tag: NetServer server })
        {
            _ = Network.ForgetAsync(server);
        }
    }

    // MARK: A folder open

    private void OnFolderClick(object sender, ItemClickEventArgs e)
    {
        if (e.ClickedItem is NetFolderItem folder)
        {
            _ = Network.OpenFolderAsync(folder.Entry);
        }
    }

    private void OnPlay(object sender, RoutedEventArgs e) => _ = Network.PlayAsync(Network.Tracks);

    private void OnShuffle(object sender, RoutedEventArgs e) => _ = Network.ShuffleAsync(Network.Tracks);

    private void OnEnqueue(object sender, RoutedEventArgs e) => _ = Network.EnqueueAsync(Network.Tracks);

    private bool syncing;

    /// <summary>The order of a media server's folder's tracks: the menu's entries are <see cref="FolderSorts.Network"/>, in its order.</summary>
    private void SyncSort()
    {
        syncing = true;
        SortBox.SelectedIndex = Math.Max(0, FolderSorts.Network.ToList().IndexOf(Network.Sort));
        syncing = false;
    }

    /// <summary>Another order picked: the rows, Play and the queue follow it (the store sorts them).</summary>
    private void OnSortChanged(object sender, SelectionChangedEventArgs e)
    {
        if (!syncing && SortBox.SelectedIndex >= 0 && SortBox.SelectedIndex < FolderSorts.Network.Count)
        {
            Network.Sort = FolderSorts.Network[SortBox.SelectedIndex];
        }
    }

    /// <summary>A track plays with the folder's others after it.</summary>
    private void PlayRow()
    {
        if (TrackList.SelectedItem is NetTrackItem row)
        {
            _ = Network.PlayAsync(Network.Tracks, row.Index);
        }
    }

    private void OnTrackPlay(object sender, DoubleTappedRoutedEventArgs e) => PlayRow();

    private void OnTrackKey(object sender, KeyRoutedEventArgs e)
    {
        if (e.Key == VirtualKey.Enter)
        {
            PlayRow();
            e.Handled = true;
        }
    }
}
