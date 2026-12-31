using System.ComponentModel;
using CommunityToolkit.Mvvm.ComponentModel;

namespace BitSpring.Model;

/// <summary>
/// The Settings page (Settings.svelte): playback (fades, folders played through, playing when
/// headphones are connected, crossfade and its length), the language and star ratings, lyrics
/// from the internet and the phone remote, the settings' backup (SettingsStore.Backup.cs), and
/// the version. What the core takes goes to it through the player; the rest is kept in the UI settings under the web
/// page's keys (<c>language</c>, <c>ratings</c>, <c>lyricsOnline</c>). A language picked shows at
/// once: the store's <see cref="PlayerStore.Strings"/> change.
/// </summary>
public sealed partial class SettingsStore : ObservableObject
{
    /// <summary>The crossfade lengths offered, in seconds (the core takes anything else to the nearest of them).</summary>
    public static readonly IReadOnlyList<double> CrossfadeLengths = [2, 4, 6, 8, 12];

    /// <summary>The length the switch brings back when none was picked before.</summary>
    public const double DefaultCrossfade = 6;

    private readonly PlayerStore player;
    private readonly PlayerApi api;
    private readonly UiSettings settings;
    private readonly Dictionaries dictionaries;
    private readonly IReadOnlyList<string> systemTags;
    /// <summary>The length last picked: what the switch brings back.</summary>
    private double crossfadeLength;

    /// <summary>
    /// The settings of <paramref name="player"/>, kept in <paramref name="settings"/>; the
    /// languages read from <paramref name="dictionaries"/>, "System" being the first of
    /// <paramref name="systemTags"/> we have; <paramref name="version"/> as the About card says it.
    /// </summary>
    public SettingsStore(PlayerStore player, PlayerApi api, UiSettings settings, Dictionaries dictionaries, IReadOnlyList<string> systemTags, string version)
    {
        this.player = player;
        this.api = api;
        this.settings = settings;
        this.dictionaries = dictionaries;
        this.systemTags = systemTags;
        Version = version;
        crossfadeLength = CrossfadeLengths.Contains(player.Crossfade) ? player.Crossfade : DefaultCrossfade;
        Ratings = settings.Bool("ratings", false);
        LyricsOnline = settings.Bool("lyricsOnline", false);
        player.PropertyChanged += OnPlayerChanged;
        Refresh();
    }

    public string Version { get; }

    [ObservableProperty]
    public partial bool Fades { get; private set; }

    /// <summary>A queue started in the Folders section goes on into the next folder.</summary>
    [ObservableProperty]
    public partial bool FolderPlayOn { get; private set; }

    /// <summary>Paused music plays on at headphones or a DAC plugged in.</summary>
    [ObservableProperty]
    public partial bool PlayOnPlug { get; private set; }

    [ObservableProperty]
    public partial bool Crossfade { get; private set; }

    [ObservableProperty]
    public partial IReadOnlyList<string> CrossfadeChoices { get; private set; } = [];

    [ObservableProperty]
    public partial int CrossfadeIndex { get; private set; }

    /// <summary>"System (English)", then each language in its own words.</summary>
    [ObservableProperty]
    public partial IReadOnlyList<string> Languages { get; private set; } = [];

    [ObservableProperty]
    public partial int LanguageIndex { get; private set; }

    [ObservableProperty]
    public partial bool Ratings { get; private set; }

    [ObservableProperty]
    public partial bool LyricsOnline { get; private set; }

    /// <summary>The phone remote as the core says (null: not asked yet, or no answer).</summary>
    [ObservableProperty]
    [NotifyPropertyChangedFor(nameof(RemoteUrl))]
    public partial RemoteStatus? Remote { get; private set; }

    /// <summary>The remote's address ("" with none), for the bindings: a path through a null <see cref="Remote"/> isn't followed.</summary>
    public string RemoteUrl => Remote?.Url ?? "";

    [ObservableProperty]
    public partial bool RemoteOn { get; private set; }

    /// <summary>Why the remote didn't start, in words.</summary>
    [ObservableProperty]
    public partial string? RemoteError { get; private set; }

    /// <summary>The remote's card's words: what it does, then why it didn't start (if it didn't).</summary>
    [ObservableProperty]
    public partial string RemoteHelp { get; private set; } = "";

    /// <summary>The remote's code, read from the core's picture of it (null: none to show).</summary>
    [ObservableProperty]
    public partial QrCode? RemoteCode { get; private set; }

    /// <summary>"Version 0.27.6".</summary>
    [ObservableProperty]
    public partial string VersionLine { get; private set; } = "";

    /// <summary>The language preference: <see cref="UiLocale.Auto"/> or a code.</summary>
    public string Language => settings.String("language", UiLocale.Auto);

    /// <summary>The <c>language</c> values in the order of <see cref="Languages"/>.</summary>
    public static IReadOnlyList<string> LanguageCodes { get; } = [UiLocale.Auto, .. UiLocale.All.Select(l => l.Code)];

    private void OnPlayerChanged(object? sender, PropertyChangedEventArgs e)
    {
        if (e.PropertyName is nameof(PlayerStore.Strings) or nameof(PlayerStore.Fades) or nameof(PlayerStore.FolderPlayOn) or nameof(PlayerStore.PlayOnPlug) or nameof(PlayerStore.Crossfade))
        {
            Refresh();
        }
    }

    private void Refresh()
    {
        var s = player.Strings;
        Fades = player.Fades;
        FolderPlayOn = player.FolderPlayOn;
        PlayOnPlug = player.PlayOnPlug;
        Crossfade = player.Crossfade > 0;
        var lengths = CrossfadeLengths.Select(n => s.T("settings.crossfadeSecs", ("n", s.Num(n)))).ToList();
        if (!lengths.SequenceEqual(CrossfadeChoices))
        {
            CrossfadeChoices = lengths;
        }
        CrossfadeIndex = Math.Max(0, CrossfadeLengths.ToList().IndexOf(Crossfade ? Nearest(player.Crossfade) : crossfadeLength));
        string system = s.T("settings.system", ("name", UiLocale.Pick(systemTags).Name));
        List<string> languages = [system, .. UiLocale.All.Select(l => l.Name)];
        if (!languages.SequenceEqual(Languages))
        {
            Languages = languages;
        }
        LanguageIndex = Math.Max(0, LanguageCodes.ToList().IndexOf(Language));
        RemoteOn = Remote?.Enabled == true;
        RemoteError = Remote?.Error is { } error ? s.T("remote.failed", ("error", error)) : null;
        RemoteHelp = s.Sentences(s.T("remote.help"), RemoteError);
        RemoteCode = Remote is { Enabled: true } r ? QrCode.Read(r.Qr) : null;
        VersionLine = s.T("upd.version", ("version", Version));
        RefreshBackup(s);
    }

    private static double Nearest(double secs) => CrossfadeLengths.MinBy(n => Math.Abs(n - secs));

    // MARK: Playback

    public void SetFades(bool on)
    {
        if (on != player.Fades)
        {
            player.SetFades(on);
        }
    }

    public void SetFolderPlayOn(bool on)
    {
        if (on != player.FolderPlayOn)
        {
            player.SetFolderPlayOn(on);
        }
    }

    public void SetPlayOnPlug(bool on)
    {
        if (on != player.PlayOnPlug)
        {
            player.SetPlayOnPlug(on);
        }
    }

    /// <summary>Crossfade on (at the length last picked) or off.</summary>
    public void SetCrossfade(bool on)
    {
        if (on != Crossfade)
        {
            player.SetCrossfade(on ? crossfadeLength : 0);
        }
    }

    public void PickCrossfadeLength(int index)
    {
        if (index < 0 || index >= CrossfadeLengths.Count)
        {
            return;
        }
        crossfadeLength = CrossfadeLengths[index];
        if (Crossfade && player.Crossfade != crossfadeLength)
        {
            player.SetCrossfade(crossfadeLength);
        }
        Refresh();
    }

    // MARK: Appearance

    /// <summary>A language picked (the first: the system's): kept, and the whole window speaks it at once.</summary>
    public void PickLanguage(int index)
    {
        if (index < 0 || index >= LanguageCodes.Count || LanguageCodes[index] == Language)
        {
            return;
        }
        string code = LanguageCodes[index];
        settings.Put("language", code);
        player.Strings = new Strings(UiLocale.Resolve(code, systemTags), dictionaries);
        Refresh();
    }

    public void SetRatings(bool on)
    {
        Ratings = on;
        settings.Put("ratings", on);
    }

    // MARK: Network

    public void SetLyricsOnline(bool on)
    {
        LyricsOnline = on;
        settings.Put("lyricsOnline", on);
    }

    /// <summary>How the phone remote stands (the page asks when it opens).</summary>
    public async Task LoadRemoteAsync() => SetRemote(await Answer(api.RemoteStatusAsync()));

    /// <summary>The phone remote on (the core listens on the local network) or off.</summary>
    public async Task SetRemoteAsync(bool on)
    {
        if (on == RemoteOn && Remote is not null)
        {
            return;
        }
        SetRemote(await Answer(api.RemoteEnableAsync(on)));
    }

    /// <summary>A new address (asked about first by the page): phones that have the old one lose access.</summary>
    public async Task NewAddressAsync() => SetRemote(await Answer(api.RemoteNewAddressAsync()));

    private static async Task<RemoteStatus?> Answer(Task<RemoteStatus> call)
    {
        try
        {
            return await call;
        }
        catch (Exception)
        {
            return null;
        }
    }

    private void SetRemote(RemoteStatus? status)
    {
        Remote = status;
        Refresh();
    }
}
