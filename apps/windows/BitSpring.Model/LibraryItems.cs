using CommunityToolkit.Mvvm.ComponentModel;

namespace BitSpring.Model;

// What the library's lists bind to: one item per album, track, group and folder, its words made
// once (in the UI language), and the little that changes as music plays or marks are made
// (which tile or row plays, the hearts, a DR measured meanwhile) as properties of its own. The
// store makes the album and track items once per library and language and hands the same ones
// to every list, so a search or a change of order never makes them again, and the row playing
// moves by two property changes, not a new list.

/// <summary>An album tile: "Strings in Winter", "Halvorsen Quartet", "2021", "24/192".</summary>
public sealed partial class AlbumItem(Album album, string artist, string badge) : ObservableObject
{
    public Album Album { get; } = album;

    public string Id => Album.Id;

    public string Title => Album.Title;

    /// <summary>The artist as shown (the untagged one in the UI language).</summary>
    public string Artist { get; } = artist;

    public string Year => Album.Year ?? "";

    /// <summary>"24/96", "16/44.1", or the format's name ("MP3").</summary>
    public string Badge { get; } = badge;

    /// <summary>A lossy format: its badge is quieter.</summary>
    public bool Lossy => Album.Lossy;

    /// <summary>The album the track on show is from: its tile says "Playing", its title in the signal's colour.</summary>
    [ObservableProperty]
    public partial bool IsPlaying { get; internal set; }

    /// <summary>The album itself carries the listener's heart: the tile's is filled.</summary>
    [ObservableProperty]
    public partial bool IsFavorite { get; private set; }

    /// <summary>How many of its tracks do, beside the heart ("" for none).</summary>
    [ObservableProperty]
    public partial string FavTracks { get; private set; } = "";

    /// <summary>The tile has a heart: "Favourite album. Favourite tracks: 3" ("" for none).</summary>
    [ObservableProperty]
    [NotifyPropertyChangedFor(nameof(HasHeart))]
    public partial string HeartTip { get; private set; } = "";

    public bool HasHeart => HeartTip.Length > 0;

    /// <summary>The listener's hearts on it, as its tile shows them (AlbumTile.svelte's): on the album, on <paramref name="tracks"/> of its tracks.</summary>
    internal void SetHearts(bool album, int tracks, Strings s)
    {
        IsFavorite = album;
        FavTracks = tracks > 0 ? s.Num(tracks) : "";
        HeartTip = s.Sentences(album ? s.T("fav.album") + (tracks > 0 ? "." : "") : null, tracks > 0 ? s.T("fav.tracksIn", ("n", s.Num(tracks))) : null);
    }
}

/// <summary>A track row (the album page's, the Tracks section's, a folder's): its words, the heart, whether it plays.</summary>
public sealed partial class TrackItem(LibTrack track, string number, string artist, string format, string badge, string time) : ObservableObject
{
    public LibTrack Track { get; } = track;

    public string Path => Track.Path;

    /// <summary>"1": the track's number on its album, in the UI language's digits; empty when untagged.</summary>
    public string Number { get; } = number;

    public string Title => Track.Title;

    /// <summary>Whose it is, as shown: the album artist, else the track's.</summary>
    public string Artist { get; } = artist;

    public string AlbumTitle => Track.Album ?? "";

    /// <summary>The album whose cover the Tracks section's row shows ("" for a track without one: the empty cover).</summary>
    public string AlbumId => Track.AlbumId;

    public string Year => Track.Year ?? "";

    /// <summary>"FLAC 24/96" (the track list's Format column).</summary>
    public string Format { get; } = format;

    /// <summary>"24/192", "MP3" (the album page's, under its album's format line).</summary>
    public string Badge { get; } = badge;

    /// <summary>"4:11"</summary>
    public string Time { get; } = time;

    /// <summary>A file the heart can go on.</summary>
    public bool Markable => MarksStore.Markable(Path);

    /// <summary>The DR figure where the core has measured it, else empty.</summary>
    [ObservableProperty]
    public partial string Dr { get; internal set; } = "";

    /// <summary>The track on show (playing, paused, or waiting to resume).</summary>
    [ObservableProperty]
    public partial bool IsCurrent { get; internal set; }

    /// <summary>The track on show doesn't play now (paused, waiting): its cover's mark is the pause sign, not the play sign.</summary>
    [ObservableProperty]
    public partial bool Paused { get; internal set; }

    [ObservableProperty]
    public partial bool IsFavorite { get; internal set; }

    /// <summary>The quality check's verdict (the album page's badge), null: not checked.</summary>
    [ObservableProperty]
    [NotifyPropertyChangedFor(nameof(QualityTone))]
    public partial QualityReport? Quality { get; internal set; }

    /// <summary>"Upsampled", "Looks genuine": the badge's words (a tick shows for genuine).</summary>
    [ObservableProperty]
    public partial string QualityLabel { get; internal set; } = "";

    /// <summary>How the badge looks; None: no badge.</summary>
    public BadgeTone QualityTone => Quality is { } r ? Model.Quality.ToneOf(r.Verdict.Kind) : BadgeTone.None;

    /// <summary>The rip check found this track's audio unlike other people's rips of the disc (the album page's badge).</summary>
    [ObservableProperty]
    public partial bool RipDiffers { get; internal set; }

    /// <summary>The listener's stars (0: none), shown where the ratings are on.</summary>
    [ObservableProperty]
    public partial int Rating { get; internal set; }
}

/// <summary>An entry of the Artists or Genres index: "All artists" (<see cref="Name"/> null) or a group, with how many albums.</summary>
public sealed record GroupItem(string? Name, string Label, string Count, IReadOnlyList<AlbumItem> Albums);

/// <summary>A folder in the Folders section: its name, what it holds, the album whose cover stands for it.</summary>
public sealed partial class FolderItem(FolderNode node, string label, string facts) : ObservableObject
{
    public FolderNode Node { get; } = node;

    public string Path => Node.Path;

    public string Label { get; } = label;

    /// <summary>"3 folders, 72 tracks", "12 tracks, 24/96".</summary>
    public string Facts { get; } = facts;

    /// <summary>The album whose cover the row shows: a folder of files only (a folder of folders shows the folder sign).</summary>
    public string? CoverAlbum => Node.Tracks.Count > 0 ? Node.CoverAlbum : null;

    /// <summary>A CD image right in it is cut by its CUE sheet: the row says "CUE".</summary>
    public bool Cue => Node.Cue;

    /// <summary>The track on show is in here, or somewhere below.</summary>
    [ObservableProperty]
    public partial bool IsPlaying { get; internal set; }
}
