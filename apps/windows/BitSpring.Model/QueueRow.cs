using CommunityToolkit.Mvvm.ComponentModel;

namespace BitSpring.Model;

/// <summary>
/// One row of the queue as the Now Playing screen lists it: "2  II. Adagio  7:18". The store
/// replaces a row when what it says changes, and only moves <see cref="IsCurrent"/> (and
/// <see cref="CanDown"/>) when the playing entry (the queue's end) does, so a list bound to <see cref="PlayerStore.QueueRows"/> keeps its rows (and
/// its scroll position) as the track moves on.
/// </summary>
public sealed partial class QueueRow(int position, string number, string path, string title, string? duration) : ObservableObject
{
    /// <summary>The entry's place in the queue, from 0: what <see cref="PlayerStore.PlayIndexCommand"/> takes.</summary>
    public int Position { get; } = position;

    /// <summary>"2": the place from 1, in the UI language's digits.</summary>
    public string Number { get; } = number;

    public string Path { get; } = path;

    /// <summary>The track's title (its tags', once seen), else its file's name.</summary>
    public string Title { get; } = title;

    /// <summary>"7:18", or null while the track's length isn't known.</summary>
    public string? Duration { get; } = duration;

    /// <summary>The entry playing (or loaded, paused): drawn in the signal's colour.</summary>
    [ObservableProperty]
    public partial bool IsCurrent { get; internal set; }

    /// <summary>There is an entry above it: it can be moved up.</summary>
    public bool CanUp => Position > 0;

    /// <summary>There is an entry below it: it can be moved down.</summary>
    [ObservableProperty]
    public partial bool CanDown { get; internal set; }

    internal bool Says(QueueRow other) =>
        Position == other.Position && Number == other.Number && Path == other.Path && Title == other.Title && Duration == other.Duration;
}
