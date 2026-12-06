using System.ComponentModel;
using BitSpring.App.Pages;
using BitSpring.Model;
using Microsoft.UI.Dispatching;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media.Imaging;
using Windows.Storage.Streams;

namespace BitSpring.App.Controls;

/// <summary>
/// The bar at the foot of the Library and the Equalizer while there is a track. Its line moves
/// on a timer (four times a second, while the window can be seen and the track plays); its cover
/// is the track's own artwork, as the Now Playing screen's.
/// </summary>
public sealed partial class NowBar : UserControl
{
    private readonly Session session = Session.Current;
    private readonly DispatcherQueueTimer ticks;
    private string? coverShown;
    private int coverLoads;

    public NowBar()
    {
        InitializeComponent();
        ticks = DispatcherQueue.CreateTimer();
        ticks.Interval = TimeSpan.FromMilliseconds(250);
        ticks.Tick += (_, _) => ShowProgress();
        Loaded += (_, _) =>
        {
            Store.PropertyChanged += OnStoreChanged;
            session.VisibleChanged += UpdateTicks;
            ShowCover();
            ShowProgress();
            UpdateTicks();
        };
        Unloaded += (_, _) =>
        {
            Store.PropertyChanged -= OnStoreChanged;
            session.VisibleChanged -= UpdateTicks;
            ticks.Stop();
        };
    }

    public PlayerStore Store => session.Store;

    private void OnStoreChanged(object? sender, PropertyChangedEventArgs e)
    {
        switch (e.PropertyName)
        {
            case nameof(PlayerStore.Cover):
                ShowCover();
                break;
            case nameof(PlayerStore.Playing):
                UpdateTicks();
                ShowProgress();
                break;
            case nameof(PlayerStore.Position) or nameof(PlayerStore.Duration) or nameof(PlayerStore.Shown):
                ShowProgress();
                break;
        }
    }

    private void UpdateTicks()
    {
        if (IsLoaded && session.Visible && Store.Playing)
        {
            ticks.Start();
        }
        else
        {
            ticks.Stop();
        }
    }

    private void ShowProgress()
    {
        double length = Store.Duration;
        ProgressScale.ScaleX = Store.Shown is null || length <= 0 ? 0 : Math.Clamp(Store.PositionNow() / length, 0, 1);
    }

    private async void ShowCover()
    {
        string? url = Store.Cover;
        if (url == coverShown)
        {
            return;
        }
        coverShown = url;
        int mine = ++coverLoads;
        Cover.Opacity = 0;
        EmptyCover.Visibility = Visibility.Visible;
        if (url is null)
        {
            return;
        }
        try
        {
            byte[] bytes = await Task.Run(() => NowPlayingPage.CoverBytes(url));
            if (mine != coverLoads)
            {
                return;
            }
            using var stream = new InMemoryRandomAccessStream();
            using (var writer = new DataWriter(stream.GetOutputStreamAt(0)))
            {
                writer.WriteBytes(bytes);
                await writer.StoreAsync();
                await writer.FlushAsync();
            }
            stream.Seek(0);
            double scale = XamlRoot?.RasterizationScale ?? 1;
            var image = new BitmapImage { DecodePixelWidth = (int)Math.Ceiling(44 * scale), DecodePixelType = DecodePixelType.Physical };
            await image.SetSourceAsync(stream);
            if (mine != coverLoads)
            {
                return;
            }
            Cover.Source = image;
            Cover.Opacity = 1;
            EmptyCover.Visibility = Visibility.Collapsed;
        }
        catch (Exception)
        {
            // Unreadable artwork: the empty cover stays.
        }
    }

    private void OnCoverClick(object sender, RoutedEventArgs e)
    {
        if (Store.Shown is { } shown)
        {
            session.Goto(new LibraryGoto(false, shown.Path, null, shown.Album));
        }
    }

    private void OnArtistClick(object sender, RoutedEventArgs e)
    {
        if (Store.Shown is { } shown)
        {
            session.Goto(new LibraryGoto(true, shown.Path, shown.Artist, null));
        }
    }

    private void OnQueueClick(object sender, RoutedEventArgs e) => session.OpenPlayer();
}
