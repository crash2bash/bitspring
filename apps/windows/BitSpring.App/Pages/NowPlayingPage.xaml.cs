using System.ComponentModel;
using System.Diagnostics;
using System.Numerics;
using BitSpring.App.Controls;
using BitSpring.App.Theme;
using BitSpring.Model;
using Microsoft.UI.Composition;
using Microsoft.UI.Input;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Hosting;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;
using Microsoft.UI.Xaml.Shapes;
using Windows.Storage.Streams;
using Windows.System;
using Windows.UI.Core;

namespace BitSpring.App.Pages;

/// <summary>
/// Now Playing: what plays and the proof of what reaches the DAC. The words come bound from the
/// store (x:Bind); what changes every frame (the meters, the seek bar while music plays) is drawn
/// here, from <see cref="CompositionTarget.Rendering"/>, and only while the window can be seen
/// and something moves: at rest the page costs nothing.
/// </summary>
public sealed partial class NowPlayingPage : Page
{
    /// <summary>The queue keeps at least this much height before the whole column scrolls instead.</summary>
    private const double QueueMinHeight = 164;

    /// <summary>Narrower than this, the signal card's meters go under the rate instead of beside it.</summary>
    private const double MetersBesideMin = 470;

    private readonly Session session = Session.Current;
    private readonly Stopwatch clock = Stopwatch.StartNew();
    private readonly Rectangle[] links;
    private bool loaded;
    private bool ticking;
    private bool scrubbing;
    private bool settingSeek;
    private bool syncingQueue;
    private int playAsked = -1;
    private string? coverShown;
    private int coverLoads;
    private string? sweepKey;
    private Glow? playGlow;
    private Glow? lampGlow;
    private bool metersBelow;

    public NowPlayingPage()
    {
        InitializeComponent();
        links = [Link0, Link1, Link2];
        NowCover.Attach(CoverKey, "np.openAlbum", "np.openArtist");

        Seek.ThumbToolTipValueConverter = new ClockText();
        // The pointer on the seek bar: the thumb is the user's until it is let go (the position's
        // updates don't pull it back meanwhile); the track moves there then.
        Seek.AddHandler(PointerPressedEvent, new PointerEventHandler((_, _) => scrubbing = true), true);
        Seek.AddHandler(PointerReleasedEvent, new PointerEventHandler((_, _) => EndScrub()), true);
        Seek.AddHandler(PointerCaptureLostEvent, new PointerEventHandler((_, _) => EndScrub()), true);

        Loaded += OnLoaded;
        Unloaded += OnUnloaded;
    }

    public PlayerStore Store => session.Store;

    public LyricsStore Lyrics => session.Lyrics;

    public SettingsStore Settings => session.Settings;

    /// <summary>The signal card's "Bit-perfect": the output panel, where its switch is.</summary>
    private void OnBitPerfectLink(object sender, RoutedEventArgs e) => session.OpenOutput();

    private void OnLyricsKey(object sender, RoutedEventArgs e) => Lyrics.Toggle();

    /// <summary>"Add to playlist": the track on show.</summary>
    private void OnAddToPlaylist(object sender, RoutedEventArgs e)
    {
        if (Store.Shown is { } shown)
        {
            PlaylistPickerFlyout.Show(MoreKey, session.Playlists.EntriesOfPaths(new[] { shown.Path }), shown.Title, Store.Artist);
        }
    }

    /// <summary>"Save the queue to a playlist": the whole queue, in its order.</summary>
    private void OnSaveQueue(object sender, RoutedEventArgs e)
    {
        var entries = session.Playlists.QueueEntries();
        if (entries.Count > 0)
        {
            PlaylistPickerFlyout.Show(MoreKey, entries, Store.Strings.T("pl.saveQueue"), Store.Strings.Tn("lib.nTracks", entries.Count));
        }
    }

    // MARK: The sleep timer

    /// <summary>The panel opens: the times to choose from, in the language of the moment.</summary>
    private void OnSleepOpening(object sender, object e)
    {
        var s = Store.Strings;
        SleepTimes.Children.Clear();
        for (int i = 0; i < SleepTimer.Minutes.Count; i++)
        {
            int minutes = SleepTimer.Minutes[i];
            var key = new Button { Content = s.T("sleep.minutes", ("n", s.Num(minutes))), Style = (Style)Resources["SleepChoiceStyle"] };
            key.Click += (_, _) => PickSleep(Store.SleepInAsync(minutes));
            Grid.SetColumn(key, i % SleepTimes.ColumnDefinitions.Count);
            Grid.SetRow(key, i / SleepTimes.ColumnDefinitions.Count);
            SleepTimes.Children.Add(key);
        }
    }

    private void OnSleepAfterTrack(object sender, RoutedEventArgs e) => PickSleep(Store.SleepAfterTrackAsync());

    private void OnSleepOff(object sender, RoutedEventArgs e) => PickSleep(Store.SleepOffAsync());

    /// <summary>A choice closes the panel: the key says how it stands from there on.</summary>
    private void PickSleep(Task picked)
    {
        _ = picked;
        SleepFlyout.Hide();
    }

    // MARK: Life

    private void OnLoaded(object sender, RoutedEventArgs e)
    {
        loaded = true;
        Store.PropertyChanged += OnStoreChanged;
        session.VisibleChanged += UpdateTicking;
        var paint = session.Paint;
        paint.LiveChanged += OnLiveChanged;

        playGlow ??= Glow.Under(PlayGlowHost, PlayGlowShape, paint.LiveColor, 0.32f, 22, new Vector2(0, 6));
        lampGlow ??= Glow.Under(LampDotHost, LampDot, Palette.Of(Store.Readout.Tone), 0.7f, 8, default);
        _ = Glow.Under(CoverShadowHost, CoverShadowShape, Microsoft.UI.Colors.Black, 0.4f, 20, new Vector2(0, 8));

        ShowReadout();
        ShowPosition();
        ShowCover();
        SyncQueueSelection();
        UpdateTicking();
    }

    private void OnUnloaded(object sender, RoutedEventArgs e)
    {
        loaded = false;
        Store.PropertyChanged -= OnStoreChanged;
        session.VisibleChanged -= UpdateTicking;
        session.Paint.LiveChanged -= OnLiveChanged;
        UpdateTicking();
    }

    private void OnLiveChanged(Windows.UI.Color color, bool animate) => playGlow?.Recolor(color, animate);

    private void OnStoreChanged(object? sender, PropertyChangedEventArgs e)
    {
        switch (e.PropertyName)
        {
            case nameof(PlayerStore.Readout):
                ShowReadout();
                break;
            case nameof(PlayerStore.Playing):
                UpdateTicking();
                ShowPosition();
                break;
            case nameof(PlayerStore.Position) or nameof(PlayerStore.Duration) or nameof(PlayerStore.Shown):
                ShowPosition();
                break;
            case nameof(PlayerStore.Cover):
                ShowCover();
                break;
            case nameof(PlayerStore.Index):
                SyncQueueSelection();
                break;
            case nameof(PlayerStore.Strings):
                ShowReadout();
                break;
        }
    }

    // MARK: Every frame, while something moves

    /// <summary>Draws per frame only while the page is up, the window can be seen, and music plays or the meters are still falling.</summary>
    private void UpdateTicking()
    {
        bool want = loaded && session.Visible && (Store.Playing || !session.Meters.Ballistics.AtRest);
        if (want == ticking)
        {
            return;
        }
        ticking = want;
        if (want)
        {
            CompositionTarget.Rendering += OnFrame;
        }
        else
        {
            CompositionTarget.Rendering -= OnFrame;
        }
    }

    private void OnFrame(object? sender, object e)
    {
        bool more = session.Meters.Frame(clock.ElapsedMilliseconds, Store.Playing);
        Meters.Draw(session.Meters.Ballistics);
        if (Store.Playing)
        {
            ShowPosition();
        }
        if (!more)
        {
            UpdateTicking();
        }
    }

    // MARK: Where the track is

    /// <summary>The seek bar and the time played: the position now (it runs on between polls), unless the thumb is held.</summary>
    private void ShowPosition()
    {
        double duration = Store.Duration;
        double at = Store.Shown is null ? 0 : Store.PositionNow();
        if (!scrubbing)
        {
            settingSeek = true;
            Seek.Maximum = Math.Max(duration, 1);
            Seek.Value = Math.Min(at, Seek.Maximum);
            settingSeek = false;
            SetElapsed(Store.Shown is null ? null : at);
        }
    }

    private void SetElapsed(double? seconds)
    {
        string text = seconds is double s ? Format.Clock(s) : "–:––";
        if (Elapsed.Text != text)
        {
            Elapsed.Text = text;
        }
    }

    private void OnSeekValueChanged(object sender, RangeBaseValueChangedEventArgs e)
    {
        if (settingSeek)
        {
            return;
        }
        if (scrubbing)
        {
            // Held: the time follows the thumb; the track moves when it is let go.
            SetElapsed(e.NewValue);
            return;
        }
        // The keyboard (or a click on the bar): there at once.
        Store.SeekCommand.Execute(e.NewValue);
    }

    private void EndScrub()
    {
        if (!scrubbing)
        {
            return;
        }
        scrubbing = false;
        Store.SeekCommand.Execute(Seek.Value);
    }

    /// <summary>The seek bar's thumb tip: the time it points at.</summary>
    private sealed partial class ClockText : Microsoft.UI.Xaml.Data.IValueConverter
    {
        public object Convert(object value, Type targetType, object parameter, string language) =>
            value is double seconds ? Format.Clock(seconds) : "";

        public object ConvertBack(object value, Type targetType, object parameter, string language) =>
            throw new NotSupportedException();
    }

    // MARK: The cover

    /// <summary>
    /// The track's artwork, decoded at the size it is shown, faded in over the empty cover
    /// (the image's own opacity transition); a new album's fades in as the last one goes.
    /// </summary>
    private async void ShowCover()
    {
        string? url = Store.Cover;
        if (url == coverShown)
        {
            return;
        }
        coverShown = url;
        int mine = ++coverLoads;
        CoverImage.Opacity = 0;
        if (url is null)
        {
            EmptyCoverGlyph.Visibility = Visibility.Visible;
            return;
        }
        try
        {
            byte[] bytes = await Task.Run(() => CoverBytes(url));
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
            var image = new BitmapImage { DecodePixelWidth = (int)Math.Ceiling(Math.Max(CoverHost.Width, 300) * scale), DecodePixelType = DecodePixelType.Physical };
            await image.SetSourceAsync(stream);
            if (mine != coverLoads)
            {
                return;
            }
            CoverImage.Source = image;
            CoverImage.Opacity = 1;
            EmptyCoverGlyph.Visibility = Visibility.Collapsed;
        }
        catch (Exception)
        {
            // Unreadable artwork: the empty cover stays.
            EmptyCoverGlyph.Visibility = Visibility.Visible;
        }
    }

    /// <summary>A <c>data:</c> URL's bytes, or a <c>file:</c> URL's file.</summary>
    internal static byte[] CoverBytes(string url)
    {
        if (url.StartsWith("data:", StringComparison.OrdinalIgnoreCase))
        {
            int comma = url.IndexOf(',', StringComparison.Ordinal);
            return Convert.FromBase64String(url[(comma + 1)..]);
        }
        return File.ReadAllBytes(new Uri(url).LocalPath);
    }

    // MARK: The signal card

    /// <summary>The card from <see cref="PlayerStore.Readout"/>: the lamp, the numbers, the file, the chain and the sentence.</summary>
    private void ShowReadout()
    {
        var r = Store.Readout;
        var s = Store.Strings;
        Lamp.Text = r.Lamp;
        Place.Text = r.Place ?? "";
        lampGlow?.Recolor(Palette.Of(r.Tone), true);
        LampDot.Opacity = r.Tone == Tone.Off ? 0.5 : 1;

        bool dim = r.Rate is null && r.Dsd is null;
        AtDacLine.Text = s.T("signal.atDac");
        AtDacLine.Visibility = r.AtDac ? Visibility.Visible : Visibility.Collapsed;
        var figure = (Brush)Application.Current.Resources[dim ? "SegmentOffBrush" : "PorcelainBrush"];
        RateFigure.Foreground = figure;
        BitsFigure.Foreground = figure;
        if (r.Dsd is { } dsd)
        {
            RateFigure.Text = dsd;
            RateUnit.Text = "DoP";
            RateUnit.Margin = new Thickness(5, 0, 0, 0);
            BitsFigure.Visibility = Visibility.Collapsed;
            BitsUnit.Visibility = Visibility.Collapsed;
        }
        else
        {
            RateFigure.Text = r.Rate ?? "– –";
            RateUnit.Text = s.T("unit.khz");
            RateUnit.Margin = new Thickness(5, 0, 16, 0);
            BitsFigure.Text = r.Bits ?? "– –";
            BitsUnit.Text = s.T("unit.bit");
            BitsFigure.Visibility = Visibility.Visible;
            BitsUnit.Visibility = Visibility.Visible;
        }
        FileLine.Text = r.Source;

        Chain.Visibility = r.Chain is null ? Visibility.Collapsed : Visibility.Visible;
        if (r.Chain is { Count: 4 } chain)
        {
            TextBlock[] names = [Node0, Node1, Node2, Node3];
            TextBlock[] details = [Detail0, Detail1, Detail2, Detail3];
            for (int i = 0; i < 4; i++)
            {
                names[i].Text = chain[i].Name;
                details[i].Text = chain[i].Detail;
            }
            // Each link says its own: brass where the signal passes untouched, violet where it is altered.
            for (int i = 0; i < links.Length; i++)
            {
                links[i].Fill = Ui.SignalBrush(r.Links[i] is not null);
            }
            // A new track, or the signal changed: the links light up again, one after another
            // from the file's end (Display.svelte's light-up).
            string key = $"{Store.Now?.Rev}|{r.Rates}|{r.Tone}";
            if (key != sweepKey)
            {
                bool first = sweepKey is null;
                sweepKey = key;
                if (!first)
                {
                    SweepLinks();
                }
            }
        }
        Verdict.Text = r.Verdict;
        Verdict.Foreground = (Brush)Application.Current.Resources[r.Tone == Tone.Off ? "MistBrush" : "ToneBrush"];
    }

    /// <summary>Each link draws itself from its leading end, 60 ms after the one before: Composition, off the UI thread.</summary>
    private void SweepLinks()
    {
        if (!Motion.Enabled)
        {
            return;
        }
        for (int i = 0; i < links.Length; i++)
        {
            var visual = ElementCompositionPreview.GetElementVisual(links[i]);
            var compositor = visual.Compositor;
            // (From the file's end: the leading edge, which a right-to-left page mirrors with it.)
            visual.CenterPoint = new Vector3(0, 1, 0);
            var draw = compositor.CreateVector3KeyFrameAnimation();
            draw.InsertKeyFrame(0, new Vector3(0, 1, 1));
            draw.InsertKeyFrame(1, Vector3.One, compositor.CreateCubicBezierEasingFunction(new Vector2(0.1f, 0.9f), new Vector2(0.2f, 1f)));
            draw.Duration = TimeSpan.FromMilliseconds(300);
            draw.DelayTime = TimeSpan.FromMilliseconds(60 * i);
            draw.DelayBehavior = AnimationDelayBehavior.SetInitialValueBeforeDelay;
            visual.StartAnimation("Scale", draw);
        }
    }

    // MARK: The queue

    /// <summary>The playing entry is the list's chosen row.</summary>
    private void SyncQueueSelection()
    {
        syncingQueue = true;
        int index = Store.Index;
        QueueList.SelectedIndex = index >= 0 && index < Store.QueueRows.Count ? index : -1;
        syncingQueue = false;
        playAsked = -1;
    }

    /// <summary>A click (or Enter) on a row plays it; on the track waiting to resume, from where it was left.</summary>
    private void OnQueueItemClick(object sender, ItemClickEventArgs e)
    {
        if (e.ClickedItem is not QueueRow row)
        {
            return;
        }
        if (row.Position == Store.Index && Store.Now is null && Store.Shown is not null)
        {
            Store.TogglePauseCommand.Execute(null);
            return;
        }
        PlayRow(row.Position);
    }

    /// <summary>
    /// Choosing a row (Space on it, a click) plays it; taking the choice away (Ctrl+click) puts it
    /// back on the row playing: the chosen row is always the one that plays.
    /// </summary>
    private void OnQueueSelectionChanged(object sender, SelectionChangedEventArgs e)
    {
        if (syncingQueue)
        {
            return;
        }
        int chosen = QueueList.SelectedIndex;
        if (chosen < 0)
        {
            DispatcherQueue.TryEnqueue(SyncQueueSelection);
            return;
        }
        PlayRow(chosen);
    }

    private void PlayRow(int index)
    {
        if (index == Store.Index || index == playAsked)
        {
            return;
        }
        playAsked = index;
        Store.PlayIndexCommand.Execute(index);
    }

    private static QueueRow? RowOf(object sender) => (sender as FrameworkElement)?.Tag as QueueRow;

    private void OnRowUp(object sender, RoutedEventArgs e)
    {
        if (RowOf(sender) is { } row)
        {
            MoveRow(row, -1);
        }
    }

    private void OnRowDown(object sender, RoutedEventArgs e)
    {
        if (RowOf(sender) is { } row)
        {
            MoveRow(row, +1);
        }
    }

    private void OnRowRemove(object sender, RoutedEventArgs e)
    {
        if (RowOf(sender) is { } row)
        {
            RemoveRow(row);
        }
    }

    /// <summary>The row out of the queue; the one playing stops. (The list's choice then goes by what plays, also where that is the same entry number as before.)</summary>
    private void RemoveRow(QueueRow row)
    {
        Store.Remove(row.Position);
        SyncQueueSelection();
    }

    /// <summary>The row one place up or down; false at the queue's end.</summary>
    private bool MoveRow(QueueRow row, int by)
    {
        if (by < 0 ? !row.CanUp : !row.CanDown)
        {
            return false;
        }
        // (Before the row it goes above: one down is before the second after it.)
        Store.Move(new[] { row.Position }, by < 0 ? row.Position - 1 : row.Position + 2);
        return true;
    }

    /// <summary>On the row with the focus (which is not the chosen one, the row playing): Delete takes it out, Alt+↑/↓ moves it. The focus stays with it, or at its place.</summary>
    private void OnQueueKey(object sender, KeyRoutedEventArgs e)
    {
        if (e.OriginalSource is not ListViewItem item || QueueList.ItemFromContainer(item) is not QueueRow row)
        {
            return;
        }
        bool alt = InputKeyboardSource.GetKeyStateForCurrentThread(VirtualKey.Menu).HasFlag(CoreVirtualKeyStates.Down);
        switch (e.Key)
        {
            case VirtualKey.Delete:
                e.Handled = true;
                RemoveRow(row);
                FocusRow(Math.Min(row.Position, Store.QueueRows.Count - 1));
                break;
            case VirtualKey.Up or VirtualKey.Down when alt:
                e.Handled = true;
                int by = e.Key == VirtualKey.Up ? -1 : 1;
                if (MoveRow(row, by))
                {
                    FocusRow(row.Position + by);
                }
                break;
        }
    }

    /// <summary>The focus to the row at <paramref name="index"/>, once the list has made it (its choice stays the row playing).</summary>
    private void FocusRow(int index)
    {
        if (index >= 0)
        {
            DispatcherQueue.TryEnqueue(() => (QueueList.ContainerFromIndex(index) as Control)?.Focus(FocusState.Keyboard));
        }
    }

    // MARK: Music in

    // (The empty page's keys and the more key's menu: the system's pickers, then the queue.)

    private void OnAddFiles(object sender, RoutedEventArgs e) => _ = Opening.AddFilesAsync(session);

    private void OnAddFolder(object sender, RoutedEventArgs e) => _ = Opening.AddFoldersAsync(session);

    // MARK: Layout

    /// <summary>
    /// The record's width (38.4 % of the page, 280 to 480: the mock's 430 in its 1120) and the
    /// cover's side: the column's width, unless the seek bar and the keys under it would not fit.
    /// </summary>
    private void OnDeckSizeChanged(object sender, SizeChangedEventArgs e)
    {
        double width = e.NewSize.Width - Deck.Padding.Left - Deck.Padding.Right;
        double height = e.NewSize.Height - Deck.Padding.Top - Deck.Padding.Bottom;
        double record = Math.Clamp(Math.Round(e.NewSize.Width * 0.384), 280, 480);
        // The proof keeps a usable width before the record takes it.
        record = Math.Max(260, Math.Min(record, width - Deck.ColumnSpacing - 400));
        double under = SeekRow.Margin.Top + SeekRow.ActualHeight + TransportRow.Margin.Top + TransportRow.ActualHeight;
        if (under < 100)
        {
            under = 28 + 32 + 26 + 60;
        }
        double side = Math.Max(160, Math.Min(record, height - under));
        RecordColumn.Width = new GridLength(record);
        CoverHost.Width = side;
        CoverHost.Height = side;
    }

    private void OnProofScrollerSizeChanged(object sender, SizeChangedEventArgs e) => FitProof();

    private void OnProofPartSizeChanged(object sender, SizeChangedEventArgs e) => FitProof();

    /// <summary>The proof fills the column's height, the queue taking what is left; short of room for it, the column scrolls.</summary>
    private void FitProof()
    {
        double needed = WhatPlays.ActualHeight + Instrument.ActualHeight + Instrument.Margin.Top + QueuePart.Margin.Top + QueueMinHeight;
        Proof.Height = Math.Max(ProofScroller.ViewportHeight, needed);
    }

    /// <summary>The meters beside the numbers, or under them where the card is narrow.</summary>
    private void OnDisplaySizeChanged(object sender, SizeChangedEventArgs e)
    {
        bool below = e.NewSize.Width < MetersBesideMin;
        if (below == metersBelow)
        {
            return;
        }
        metersBelow = below;
        Grid.SetRow(Meters, below ? 2 : 0);
        Grid.SetRowSpan(Meters, below ? 1 : 2);
        Grid.SetColumn(Meters, below ? 0 : 1);
        Grid.SetColumnSpan(Meters, below ? 2 : 1);
        Meters.Margin = new Thickness(0, below ? 10 : 0, 0, 0);
    }

    // MARK: Into the library

    /// <summary>The cover: back to where the queue was started (its album when that was elsewhere).</summary>
    private void OnCoverClick(object sender, RoutedEventArgs e) => session.GoToSource();

    /// <summary>The "…" menu's "Open album": the album playing, on its page in the Library.</summary>
    private void OnOpenAlbum(object sender, RoutedEventArgs e)
    {
        if (Store.Shown is { } shown)
        {
            session.Goto(new LibraryGoto(false, shown.Path, null, shown.Album));
        }
    }

    /// <summary>"Open artist": their albums, in the Library's Artists.</summary>
    private void OnOpenArtist(object sender, RoutedEventArgs e)
    {
        if (Store.Shown is { } shown)
        {
            session.Goto(new LibraryGoto(true, shown.Path, shown.Artist, null));
        }
    }
}
