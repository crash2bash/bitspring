using BitSpring.Model;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;
using Windows.Storage.Streams;

namespace BitSpring.App.Controls;

/// <summary>
/// An album's artwork in a tile, a row or the album page: the file from the core's cover cache
/// (<see cref="LibraryStore.CoverPathAsync"/>; its small copy up to 300 px shown), read off the
/// UI thread and decoded at the size shown, only once the view is on screen (a list's tiles as
/// they are realised), faded in over the empty cover. The pictures decoded lately are kept, so
/// a grid scrolled back shows them at once.
/// </summary>
public sealed partial class CoverView : Grid
{
    public static readonly DependencyProperty AlbumIdProperty =
        DependencyProperty.Register(nameof(AlbumId), typeof(string), typeof(CoverView), new PropertyMetadata(null, (d, _) => ((CoverView)d).Load()));

    /// <summary>A picture by its address (a streaming service's cover; the stand-in's, a file), shown where there is no <see cref="AlbumId"/>.</summary>
    public static readonly DependencyProperty SourceProperty =
        DependencyProperty.Register(nameof(Source), typeof(string), typeof(CoverView), new PropertyMetadata(null, (d, _) => ((CoverView)d).Load()));

    /// <summary>
    /// A picture a network entry names (<see cref="NetEntry.Art"/>): asked of the core
    /// (<c>network_art</c>, the answers kept for the session by <see cref="NetworkStore.ArtAsync"/>)
    /// only once the view is on screen, shown where there is no <see cref="AlbumId"/> or <see cref="Source"/>.
    /// </summary>
    public static readonly DependencyProperty NetArtProperty =
        DependencyProperty.Register(nameof(NetArt), typeof(string), typeof(CoverView), new PropertyMetadata(null, (d, _) => ((CoverView)d).Load()));

    /// <summary>How many decoded pictures are kept (a few screens of tiles).</summary>
    private const int Kept = 240;

    private static readonly Dictionary<(string Id, int Px), BitmapImage> Recent = [];
    private static readonly LinkedList<(string Id, int Px)> Order = new();

    private readonly Image image = new() { Stretch = Stretch.UniformToFill, Opacity = 0 };
    private readonly FontIcon empty;
    private int loads;

    public CoverView()
    {
        Background = (Brush)Application.Current.Resources["EmptyCoverBrush"];
        empty = new FontIcon
        {
            Glyph = "",
            Foreground = (Brush)Application.Current.Resources["MistDimBrush"],
            Opacity = 0.55,
            Style = (Style)Application.Current.Resources["GlyphIcon"],
        };
        image.OpacityTransition = new ScalarTransition { Duration = TimeSpan.FromMilliseconds(200) };
        Children.Add(empty);
        Children.Add(image);
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetAccessibilityView(this, Microsoft.UI.Xaml.Automation.Peers.AccessibilityView.Raw);
        Loaded += (_, _) => Load();
        SizeChanged += (_, e) =>
        {
            empty.FontSize = Math.Clamp(e.NewSize.Width / 5, 14, 56);
            if (e.PreviousSize.Width < 1 && e.NewSize.Width >= 1)
            {
                Load();
            }
        };
    }

    /// <summary>The album whose artwork to show; null: the empty cover.</summary>
    public string? AlbumId
    {
        get => (string?)GetValue(AlbumIdProperty);
        set => SetValue(AlbumIdProperty, value);
    }

    public string? Source
    {
        get => (string?)GetValue(SourceProperty);
        set => SetValue(SourceProperty, value);
    }

    public string? NetArt
    {
        get => (string?)GetValue(NetArtProperty);
        set => SetValue(NetArtProperty, value);
    }

    /// <summary>The whole picture rather than the cache's small copy (the album page's 300 px is the copy's size; a larger display wants the file).</summary>
    public bool Large { get; set; }

    private async void Load()
    {
        int mine = ++loads;
        string? id = AlbumId;
        if (id is null && Source is { Length: > 0 } source && IsLoaded && ActualWidth >= 1)
        {
            LoadSource(source, mine);
            return;
        }
        if (id is null && NetArt is { Length: > 0 } art && IsLoaded && ActualWidth >= 1)
        {
            LoadNetArt(art, mine);
            return;
        }
        if (id is null || Session.Current?.Library is not { } library)
        {
            Show(null);
            return;
        }
        if (!IsLoaded || ActualWidth < 1)
        {
            // (Not on screen yet: loaded when it is.)
            Show(null);
            return;
        }
        double scale = XamlRoot?.RasterizationScale ?? 1;
        int px = (int)Math.Ceiling(ActualWidth * scale);
        if (Recent.TryGetValue((id, px), out var known))
        {
            Show(known, at: true);
            return;
        }
        Show(null);
        try
        {
            string? path = await library.CoverPathAsync(id, small: !Large && px <= 512);
            if (path is null || mine != loads)
            {
                return;
            }
            byte[] bytes = await Task.Run(() => File.ReadAllBytes(path));
            if (mine != loads)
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
            var bitmap = new BitmapImage { DecodePixelWidth = px, DecodePixelType = DecodePixelType.Physical };
            await bitmap.SetSourceAsync(stream);
            Keep((id, px), bitmap);
            if (mine == loads)
            {
                Show(bitmap);
            }
        }
        catch (Exception)
        {
            // Unreadable artwork: the empty cover stays.
        }
    }

    /// <summary>A picture by its address: a file read here, else the address handed to the image (fetched as it is shown).</summary>
    private async void LoadSource(string source, int mine)
    {
        double scale = XamlRoot?.RasterizationScale ?? 1;
        int px = (int)Math.Ceiling(ActualWidth * scale);
        if (Recent.TryGetValue((source, px), out var known))
        {
            Show(known, at: true);
            return;
        }
        Show(null);
        try
        {
            var bitmap = new BitmapImage { DecodePixelWidth = px, DecodePixelType = DecodePixelType.Physical };
            if (Uri.TryCreate(source, UriKind.Absolute, out var uri) && uri.IsFile)
            {
                byte[] bytes = await Task.Run(() => File.ReadAllBytes(uri.LocalPath));
                if (mine != loads)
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
                await bitmap.SetSourceAsync(stream);
            }
            else if (uri is not null && uri.Scheme == "https")
            {
                bitmap.UriSource = uri;
            }
            else
            {
                return;
            }
            Keep((source, px), bitmap);
            if (mine == loads)
            {
                Show(bitmap);
            }
        }
        catch (Exception)
        {
            // Unreadable artwork: the empty cover stays.
        }
    }

    /// <summary>A network entry's picture: its data: URL asked of the store (once a session), its bytes decoded at the size shown.</summary>
    private async void LoadNetArt(string key, int mine)
    {
        double scale = XamlRoot?.RasterizationScale ?? 1;
        int px = (int)Math.Ceiling(ActualWidth * scale);
        if (Recent.TryGetValue((key, px), out var known))
        {
            Show(known, at: true);
            return;
        }
        Show(null);
        if (Session.Current?.Network is not { } network)
        {
            return;
        }
        try
        {
            string? dataUrl = await network.ArtAsync(key);
            if (mine != loads || Network.PictureBytes(dataUrl) is not { } bytes)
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
            var bitmap = new BitmapImage { DecodePixelWidth = px, DecodePixelType = DecodePixelType.Physical };
            await bitmap.SetSourceAsync(stream);
            Keep((key, px), bitmap);
            if (mine == loads)
            {
                Show(bitmap);
            }
        }
        catch (Exception)
        {
            // Unreadable artwork: the empty cover stays.
        }
    }

    private void Show(ImageSource? source, bool at = false)
    {
        if (source is null)
        {
            image.Opacity = 0;
            image.Source = null;
            empty.Visibility = Visibility.Visible;
            return;
        }
        image.Source = source;
        if (at)
        {
            // (Known already: no fade, a recycled tile shows it as it comes into view.)
            image.OpacityTransition = null;
            image.Opacity = 1;
            image.OpacityTransition = new ScalarTransition { Duration = TimeSpan.FromMilliseconds(200) };
        }
        else
        {
            image.Opacity = 1;
        }
        empty.Visibility = Visibility.Collapsed;
    }

    private static void Keep((string, int) key, BitmapImage bitmap)
    {
        if (Recent.TryAdd(key, bitmap))
        {
            Order.AddLast(key);
            if (Order.Count > Kept)
            {
                Recent.Remove(Order.First!.Value);
                Order.RemoveFirst();
            }
        }
    }
}
