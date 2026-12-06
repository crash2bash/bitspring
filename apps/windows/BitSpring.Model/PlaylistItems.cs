using System.Collections.ObjectModel;
using CommunityToolkit.Mvvm.ComponentModel;

namespace BitSpring.Model;

// What the playlists' screens bind to: a row of the list, a line of the playlist open, the
// picker's rows, the smart editor's draft. Made by the PlaylistStore in the UI language.

/// <summary>A playlist in the list: "Silent evening", "6 tracks, 31 min", the covers of its first albums, "2 unavailable".</summary>
public sealed partial class PlaylistListItem(PlaylistSummary summary, string facts) : ObservableObject
{
    public PlaylistSummary Summary { get; } = summary;

    public string Id => Summary.Id;

    public string Name => Summary.Name;

    public bool IsSmart => Summary.Smart;

    /// <summary>"6 tracks, 31 min" (a smart one: "Smart playlist, 12 tracks, 58 min"; one from a service: "TIDAL, 9 tracks, 39 min").</summary>
    [ObservableProperty]
    public partial string Facts { get; internal set; } = facts;

    /// <summary>"2 unavailable", or null when everything can play.</summary>
    [ObservableProperty]
    public partial string? Unavailable { get; internal set; }

    /// <summary>The library albums of its first lines (up to four, each once): the cover mosaic.</summary>
    [ObservableProperty]
    public partial IReadOnlyList<string> Covers { get; internal set; } = [];
}

/// <summary>A line of the playlist open, as the table shows it.</summary>
public sealed partial class PlaylistEntryItem(DetailEntry entry, int index, string number, string time, string? chip) : ObservableObject
{
    public DetailEntry Entry { get; } = entry;

    /// <summary>Its place in the playlist, from 0.</summary>
    public int Index { get; } = index;

    public string Number { get; } = number;

    public string Title => Entry.Title;

    public string Artist => Entry.Artist ?? "";

    public string Album => Entry.Album ?? "";

    /// <summary>"4:11", empty when the length isn't known.</summary>
    public string Time { get; } = time;

    public bool Available => Entry.Available;

    /// <summary>"not found" for a line that can't play (or the service's name for a track of a service this build hasn't), else null.</summary>
    public string? Chip { get; } = chip;

    /// <summary>The line for a screen reader: "Nocturne in Blue, Clara Voss, not found".</summary>
    public string ScreenName { get; init; } = "";

    public bool HasChip => !string.IsNullOrEmpty(Chip);

    /// <summary>This line would be drawn the same from these (so it is kept, not made again).</summary>
    public bool Says(DetailEntry entry, int index, string number, string time, string? chip, string screenName) =>
        Entry == entry && Index == index && Number == number && Time == time && Chip == chip && ScreenName == screenName;

    public string? Uri => Entry.Uri;

    /// <summary>A file the heart can go on.</summary>
    public bool Markable => Entry.Available && MarksStore.Markable(Entry.Uri);

    [ObservableProperty]
    public partial bool IsCurrent { get; internal set; }

    [ObservableProperty]
    public partial bool IsFavorite { get; internal set; }

    /// <summary>It can move up, or down, a place (a plain playlist's).</summary>
    [ObservableProperty]
    public partial bool CanUp { get; internal set; }

    [ObservableProperty]
    public partial bool CanDown { get; internal set; }
}

/// <summary>A playlist in the picker: its name, how many tracks, and the tick when it holds the one track being added.</summary>
public sealed record PickRow(PlaylistSummary Summary, string Count, bool Holds)
{
    public string Name => Summary.Name;
}

/// <summary>What an import found, worded: "“Road trip”: found 22 of 24 tracks.", and the lines not found.</summary>
public sealed record ImportReport(string Line, string? MissingTitle, IReadOnlyList<string> Missing, string? Hint);

/// <summary>What the picker is to add: one track (its ticks say which playlists hold it, and a tick takes it out again), an album, the queue.</summary>
public sealed record PlaylistPick(IReadOnlyList<PlaylistEntry> Entries, string Title, string? Subtitle = null)
{
    /// <summary>The one track's file (or stream), when one track is added.</summary>
    public string? Single => Entries.Count == 1 ? Entries[0].Uri : null;
}

/// <summary>A rule of the smart editor, with an identity of its own (a row and the field typed in stay together when another rule goes).</summary>
public sealed partial class SmartRow(SmartRule rule) : ObservableObject
{
    public SmartRule Rule { get; private set; } = rule;

    public string Field => Rule.Field;

    public string Op => Rule.Op;

    public string Value => Rule.Value;

    public SmartKind Kind => Smart.KindOf(Rule.Field);

    /// <summary>Another field: a condition that field takes and a value that fits (SmartEditor.svelte's).</summary>
    public void SetField(string field) => Set(Smart.WithField(Rule, field));

    public void SetOp(string op) => Set(Rule with { Op = op });

    public void SetValue(string value) => Set(Rule with { Value = value });

    private void Set(SmartRule next)
    {
        if (next == Rule)
        {
            return;
        }
        Rule = next;
        OnPropertyChanged(nameof(Rule));
        OnPropertyChanged(nameof(Field));
        OnPropertyChanged(nameof(Op));
        OnPropertyChanged(nameof(Value));
        OnPropertyChanged(nameof(Kind));
    }
}

/// <summary>A smart playlist being set up (SmartEditor.svelte's state). Saved as it stands when its Save is pressed: it is the draft of one playlist (<see cref="Id"/>), whatever is open by then.</summary>
public sealed partial class SmartDraft : ObservableObject
{
    public SmartDraft(string? id, string name, SmartRules? rules)
    {
        Id = id;
        Name = name;
        MatchAll = rules?.MatchAll ?? true;
        foreach (var r in rules?.Rules ?? [Smart.NewRule])
        {
            Rows.Add(new SmartRow(r));
        }
        Sort = rules?.Sort ?? "album";
        Limited = rules?.Limit is not null;
        Limit = (rules?.Limit ?? 100).ToString(System.Globalization.CultureInfo.InvariantCulture);
    }

    /// <summary>The playlist's id; null: a new one.</summary>
    public string? Id { get; }

    [ObservableProperty]
    public partial string Name { get; set; }

    [ObservableProperty]
    public partial bool MatchAll { get; set; }

    public ObservableCollection<SmartRow> Rows { get; } = [];

    [ObservableProperty]
    public partial string Sort { get; set; }

    [ObservableProperty]
    public partial bool Limited { get; set; }

    /// <summary>The limit as typed.</summary>
    [ObservableProperty]
    public partial string Limit { get; set; }

    public void Add() => Rows.Add(new SmartRow(Smart.NewRule));

    public void Remove(SmartRow row) => Rows.Remove(row);

    /// <summary>The rules to save.</summary>
    public SmartRules Rules => Smart.ToSave(MatchAll, Rows.Select(r => r.Rule), Sort, Limited,
        double.TryParse(Limit.Trim(), System.Globalization.NumberStyles.Float, System.Globalization.CultureInfo.InvariantCulture, out double n) ? n : null);
}
