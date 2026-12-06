using System.Text.Json.Serialization;

namespace BitSpring.Model;

// The playlists as the `playlist*` commands answer them (api.ts's PlaylistEntry, PlaylistSummary,
// PlaylistDetail, Imported; playlists.rs), the smart playlists' rules (smart.rs) with
// SmartEditor.svelte's model of them, and the pure parts of Playlists.svelte's editing. The Apple
// app's Playlists.swift is the twin. Settable properties, as in Types.cs.

/// <summary>
/// A line of a playlist: a file path or a streaming id, with the tags it had when it was added
/// (a playlist still reads right when a file has moved or a service is signed out).
/// </summary>
public sealed record PlaylistEntry
{
    /// <summary>File path or streaming id (<c>qobuz:track:…</c>); null: not found when imported.</summary>
    public string? Uri { get; set; }
    public string Title { get; set; } = "";
    public string? Artist { get; set; }
    public string? Album { get; set; }
    /// <summary>Seconds.</summary>
    public double? Duration { get; set; }
    public string? Isrc { get; set; }

    /// <summary>A library track as a playlist line (api.ts's <c>entryFromTrack</c>).</summary>
    public static PlaylistEntry Of(LibTrack t) => new()
    {
        Uri = t.Path,
        Title = t.Title,
        Artist = t.Artist ?? t.AlbumArtist,
        Album = t.Album,
        Duration = t.Duration > 0 ? t.Duration : null,
    };
}

/// <summary>A playlist in the list (<c>playlists_list</c>): its size, length, when it changed.</summary>
public sealed record PlaylistSummary
{
    public required string Id { get; set; }
    public string Name { get; set; } = "";
    public int Count { get; set; }
    /// <summary>Seconds, of the entries whose length is known.</summary>
    public double Duration { get; set; }
    /// <summary>Unix seconds: the list comes newest first.</summary>
    public long Updated { get; set; }
    /// <summary>Its tracks come from rules over the library.</summary>
    public bool Smart { get; set; }
}

/// <summary>An entry as a playlist's page gets it: the entry, and whether it can play now (the file is there; a streaming track in a build with that service).</summary>
public sealed record DetailEntry
{
    public string? Uri { get; set; }
    public string Title { get; set; } = "";
    public string? Artist { get; set; }
    public string? Album { get; set; }
    public double? Duration { get; set; }
    public string? Isrc { get; set; }
    public bool Available { get; set; }

    public static DetailEntry Of(PlaylistEntry e, bool available) => new()
    {
        Uri = e.Uri,
        Title = e.Title,
        Artist = e.Artist,
        Album = e.Album,
        Duration = e.Duration,
        Isrc = e.Isrc,
        Available = available,
    };

    /// <summary>The entry as it is saved (Playlists.svelte's <c>strip</c>).</summary>
    [JsonIgnore]
    public PlaylistEntry Entry => new() { Uri = Uri, Title = Title, Artist = Artist, Album = Album, Duration = Duration, Isrc = Isrc };
}

/// <summary>A playlist's page (<c>playlist_get</c>): its entries, each found or not, and a smart one's rules.</summary>
public sealed record PlaylistDetail
{
    public required string Id { get; set; }
    public string Name { get; set; } = "";
    public IReadOnlyList<DetailEntry> Entries { get; set; } = [];
    public SmartRules? Smart { get; set; }

    /// <summary>How many can't play now.</summary>
    [JsonIgnore]
    public int Missing => Entries.Count(e => !e.Available);

    /// <summary>Seconds, of the entries whose length is known.</summary>
    [JsonIgnore]
    public double Duration => Entries.Sum(e => e.Duration ?? 0);

    [JsonIgnore]
    public bool AnyPlayable => Entries.Any(e => e.Available && e.Uri is not null);
}

/// <summary>What an import found: of <see cref="Total"/> lines, <see cref="Found"/> are there; <see cref="Missing"/> names the others ("Artist – Title", the first hundred).</summary>
public sealed record Imported
{
    public required string Id { get; set; }
    public string Name { get; set; } = "";
    public int Total { get; set; }
    public int Found { get; set; }
    public IReadOnlyList<string> Missing { get; set; } = [];
}

/// <summary>The formats a playlist is written in (<c>playlist_export</c>), in the web UI's order.</summary>
public enum PlaylistFormat
{
    M3u8,
    Xspf,
    Pls,
    Csv,
}

/// <summary>
/// One rule of a smart playlist: a field, a condition, what to compare with. Kept as the engine's
/// words (smart.rs, camelCase), so a field or condition this app doesn't know yet survives an edit.
/// </summary>
public sealed record SmartRule
{
    public string Field { get; set; } = "genre";
    public string Op { get; set; } = "contains";
    public string Value { get; set; } = "";
}

/// <summary>A smart playlist's rules (smart.rs's <c>SmartRules</c>): its tracks are picked from the library each time it opens.</summary>
public sealed record SmartRules
{
    /// <summary>Every rule must hold (else any one).</summary>
    public bool MatchAll { get; set; } = true;
    public IReadOnlyList<SmartRule> Rules { get; set; } = [];
    /// <summary>smart.rs's <c>Sort</c>, camelCase.</summary>
    public string Sort { get; set; } = "album";
    /// <summary>At most this many tracks.</summary>
    public int? Limit { get; set; }
}

/// <summary>An entry taken out, to be put back by "Undo" where it was (if the playlist is still <see cref="Id"/>).</summary>
public sealed record RemovedEntry(string Id, int At, PlaylistEntry Entry)
{
    /// <summary><paramref name="entries"/> with the entry back at its place (at the end, if the list got shorter meanwhile).</summary>
    public List<PlaylistEntry> PutBack(IReadOnlyList<PlaylistEntry> entries)
    {
        var output = entries.ToList();
        output.Insert(Math.Min(At, output.Count), Entry);
        return output;
    }
}

/// <summary>The pure parts of Playlists.svelte's editing.</summary>
public static class PlaylistEdits
{
    public static string Name(this PlaylistFormat format) => format switch
    {
        PlaylistFormat.Xspf => "xspf",
        PlaylistFormat.Pls => "pls",
        PlaylistFormat.Csv => "csv",
        _ => "m3u8",
    };

    /// <summary>
    /// Only what can play now, from entry <paramref name="from"/> on: the entries, and where in
    /// them <paramref name="from"/> landed (Playlists.svelte's <c>playable</c>; the queue skips nothing it is given).
    /// </summary>
    public static (List<DetailEntry> Entries, int Start) PlayableFrom(IReadOnlyList<DetailEntry> entries, int from = 0)
    {
        var ok = entries.Select((e, i) => (e, i)).Where(x => x.e.Available && x.e.Uri is not null).ToList();
        int start = ok.FindIndex(x => x.i >= from);
        return ([.. ok.Select(x => x.e)], Math.Max(0, start));
    }

    /// <summary>The entries with those at <paramref name="from"/> moved to before <paramref name="to"/> (an index of the list as it was).</summary>
    public static List<T> Moved<T>(IReadOnlyList<T> entries, IEnumerable<int> from, int to)
    {
        var picked = from.Where(i => i >= 0 && i < entries.Count).Distinct().Order().ToList();
        var output = entries.ToList();
        var moving = picked.Select(i => output[i]).ToList();
        foreach (int i in picked.OrderDescending())
        {
            output.RemoveAt(i);
        }
        int before = picked.Count(i => i < to);
        output.InsertRange(Math.Clamp(to - before, 0, output.Count), moving);
        return output;
    }

    /// <summary>A file name for a playlist (the core's way: <c>/\:*?"&lt;&gt;|</c> made <c>_</c>).</summary>
    public static string ExportName(string name, PlaylistFormat format) =>
        string.Concat(name.Select(c => "/\\:*?\"<>|".Contains(c) ? '_' : c)) + "." + format.Name();

    /// <summary>The playlist files the import takes (Playlists.svelte's open dialog).</summary>
    public static readonly IReadOnlyList<string> ImportExtensions = ["m3u", "m3u8", "pls", "xspf", "wpl", "zpl", "xml", "csv", "tsv", "txt"];
}

/// <summary>What a field's value is: it picks the field's conditions and its editor.</summary>
public enum SmartKind
{
    Text,
    Number,
    Days,
    Flag,
    Quality,
}

/// <summary>SmartEditor.svelte's model of the rules: which conditions each field takes, what a field starts with when picked, and what is kept when saved.</summary>
public static class Smart
{
    /// <summary>The fields in the editor's order.</summary>
    public static readonly IReadOnlyList<(string Field, SmartKind Kind)> Fields =
    [
        ("genre", SmartKind.Text),
        ("artist", SmartKind.Text),
        ("albumArtist", SmartKind.Text),
        ("album", SmartKind.Text),
        ("title", SmartKind.Text),
        ("year", SmartKind.Number),
        ("added", SmartKind.Days),
        ("favorite", SmartKind.Flag),
        ("albumFavorite", SmartKind.Flag),
        ("rating", SmartKind.Number),
        ("hiRes", SmartKind.Flag),
        ("lossless", SmartKind.Flag),
        ("format", SmartKind.Text),
        ("sampleRate", SmartKind.Number),
        ("bits", SmartKind.Number),
        ("duration", SmartKind.Number),
        ("quality", SmartKind.Quality),
        ("dr", SmartKind.Number),
        ("lra", SmartKind.Number),
    ];

    public static IReadOnlyList<string> Ops(SmartKind kind) => kind switch
    {
        SmartKind.Text => ["contains", "notContains", "is", "isNot", "startsWith"],
        SmartKind.Number => ["is", "greater", "less", "isNot"],
        SmartKind.Days => ["withinDays"],
        SmartKind.Flag => ["isTrue", "isFalse"],
        _ => ["is", "isNot"],
    };

    /// <summary>The quality check's words.</summary>
    public static readonly IReadOnlyList<string> Quality = ["genuine", "suspect", "unclear", "unchecked"];

    public static readonly IReadOnlyList<string> Sorts = ["album", "artist", "title", "year", "added", "duration", "favorited", "rating", "random"];

    /// <summary>A field the editor doesn't know (a newer app's) is taken as text: its value stays editable.</summary>
    public static SmartKind KindOf(string field)
    {
        foreach (var (f, k) in Fields)
        {
            if (f == field)
            {
                return k;
            }
        }
        return SmartKind.Text;
    }

    /// <summary>A new rule, and the one a new smart playlist starts with.</summary>
    public static SmartRule NewRule => new() { Field = "genre", Op = "contains", Value = "" };

    /// <summary>The stars are offered where the listener has them switched on, or already uses them here.</summary>
    public static IReadOnlyList<string> FieldsFor(bool ratings, IEnumerable<SmartRule> rules)
    {
        bool rated = ratings || rules.Any(r => r.Field == "rating");
        return [.. Fields.Select(f => f.Field).Where(f => f != "rating" || rated)];
    }

    public static IReadOnlyList<string> SortsFor(bool ratings, string sort) =>
        [.. Sorts.Where(s => s != "rating" || ratings || sort == "rating")];

    /// <summary><paramref name="rule"/> with its field changed to <paramref name="field"/>: a condition that field takes, and a value that fits.</summary>
    public static SmartRule WithField(SmartRule rule, string field)
    {
        var kind = KindOf(field);
        var allowed = Ops(kind);
        var r = new SmartRule { Field = field, Op = allowed.Contains(rule.Op) ? rule.Op : allowed[0], Value = rule.Value };
        switch (kind)
        {
            case SmartKind.Quality:
                r.Value = "suspect";
                break;
            case SmartKind.Days:
                if (r.Value.Length == 0 || !r.Value.All(char.IsAsciiDigit))
                {
                    r.Value = "30";
                }
                break;
            case SmartKind.Flag:
                r.Value = "";
                break;
            case SmartKind.Number when field == "rating":
                // "Rating" starts as "more than 3 stars": the list people come here for.
                if (!(r.Value.Length == 1 && "012345".Contains(r.Value[0])))
                {
                    r.Op = "greater";
                    r.Value = "3";
                }
                break;
        }
        return r;
    }

    /// <summary>The rules as saved: a rule with nothing to compare with is left out (a yes or no needs none); the limit at least one, whole.</summary>
    public static SmartRules ToSave(bool matchAll, IEnumerable<SmartRule> rules, string sort, bool limited, double? limit) => new()
    {
        MatchAll = matchAll,
        Rules = [.. rules.Where(r => KindOf(r.Field) == SmartKind.Flag || r.Value.Trim().Length > 0)],
        Sort = sort,
        Limit = limited ? Math.Max(1, (int)Math.Round(limit ?? 100, MidpointRounding.AwayFromZero)) : null,
    };
}
