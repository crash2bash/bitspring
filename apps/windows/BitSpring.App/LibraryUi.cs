using BitSpring.Model;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Media;

namespace BitSpring.App;

/// <summary>The library's functions for its XAML (as <see cref="Ui"/> is the player's): compiled bindings, no converters.</summary>
public static class LibraryUi
{
    private static Brush Resource(string key) => (Brush)Application.Current.Resources[key];

    /// <summary>A tile's quality mark: mist, quieter for a lossy format.</summary>
    public static Brush BadgeBrush(bool lossy) => Resource(lossy ? "MistDimBrush" : "MistBrush");

    /// <summary>The heart in a row: porcelain when on, quiet when off (brass is the signal's only).</summary>
    public static Brush HeartBrush(bool on) => Resource(on ? "PorcelainBrush" : "MistDimBrush");

    /// <summary>The heart at a tile's foot: porcelain for a favourite album, mist for one with favourite tracks only.</summary>
    public static Brush TileHeartBrush(bool on) => Resource(on ? "PorcelainBrush" : "MistBrush");

    public static string HeartLabel(Strings s, bool on) => s.T(on ? "fav.remove" : "fav.add");

    public static string AlbumHeartLabel(Strings s, bool on) => s.T(on ? "fav.removeAlbum" : "fav.addAlbum");

    /// <summary>A row playing has the card's fill (the queue's look).</summary>
    public static Brush RowFill(bool current) => current ? Resource("CardFillBrush") : new SolidColorBrush(Microsoft.UI.Colors.Transparent);

    /// <summary>The track list's column heads: the order's arrow beside the one sorted by.</summary>
    public static string SortArrow(TrackSort sort, bool ascending, string column) =>
        sort.Name() != column ? "" : ascending ? "\uE70E" : "\uE70D";

    public static Visibility SortArrowShown(TrackSort sort, string column) => Ui.Shown(sort.Name() == column);

    /// <summary>"Play “I. Allegro”"</summary>
    public static string PlayTrackLabel(Strings s, string title) => s.T("track.play", ("title", title));

    /// <summary>"Remove the folder C:\Music"</summary>
    public static string RemoveFolderLabel(Strings s, string path) => s.T("lib.removeFolder", ("path", path));

    public static string IncludeFolderLabel(Strings s, string path) => s.T("lib.includeFolder", ("path", path));

    public static string SkipThisLabel(Strings s, string name) => s.T("lib.skipThis", ("path", name));

    public static string OpenFolderLabel(Strings s, string name) => s.T("lib.openFolder", ("name", name));

    public static Visibility WhenText(string? text) => Ui.ShownIf(text);

    /// <summary>The search's words: "Search in folders" in Folders (it looks below the folder open), else "Search".</summary>
    public static string SearchHint(Strings s, LibView view) => s.T(view == LibView.Folders ? "lib.searchFolders" : "lib.search");

    /// <summary>The mark on the current track's cover in a row: the play sign while it plays, the pause sign while it waits.</summary>
    public static string CoverMark(bool paused) => paused ? Ui.PauseGlyph : Ui.PlayGlyph;

    /// <summary>The Folders section's files have an Album column while a search finds them anywhere below.</summary>
    public static GridLength AlbumColumn(bool shown) => shown ? new GridLength(2, GridUnitType.Star) : new GridLength(0);

    /// <summary>Something is there (a folder shown: its Play all and Shuffle).</summary>
    public static bool Has(object? thing) => thing is not null;

    /// <summary>The folders dialog: its list while no walk is on, the walk's while it is.</summary>
    public static Visibility WhenNull(object? thing) => Ui.Shown(thing is null);

    public static Visibility WhenSet(object? thing) => Ui.Shown(thing is not null);

    /// <summary>A list that has something in it; one that is there and empty (a null list is neither).</summary>
    public static Visibility WhenAny(System.Collections.IEnumerable? list) => Ui.Shown(list is not null && list.GetEnumerator().MoveNext());

    public static Visibility WhenNone(System.Collections.IEnumerable? list) => Ui.Shown(list is not null && !list.GetEnumerator().MoveNext());

    /// <summary>The album page's facts, spaced from the format that ends the line.</summary>
    public static string FactsBefore(string facts) => string.IsNullOrEmpty(facts) ? "" : facts + (char)0x2003; // (an em space)

    /// <summary>The album page's format line: brighter on a hi-res album.</summary>
    public static Brush FormatBrush(bool hiRes) => Resource(hiRes ? "PorcelainBrush" : "MistBrush");

    /// <summary>The folders dialog's rule between rows: none above the first (the list's own edge is there).</summary>
    public static Thickness RuleAbove(string path) =>
        new(0, Session.Current.Library.FolderList is [var first, ..] && first.Path == path ? 0 : 1, 0, 0);

    // MARK: Words in the lists' templates

    // (A template binds to its item alone: these read the library's language. The items are
    // made anew in another language, which binds their templates again.)

    private static Strings Words => Session.Current.Library.Strings;

    /// <summary>A word of the library's language, for a template.</summary>
    public static string Word(string key) => Words.T(key);

    public static string HeartName(bool on) => HeartLabel(Words, on);

    public static string PlayTrackName(string title) => PlayTrackLabel(Words, title);

    public static string OpenFolderName(string name) => OpenFolderLabel(Words, name);

    public static string RemoveFolderName(string path) => RemoveFolderLabel(Words, path);

    public static string IncludeFolderName(string path) => IncludeFolderLabel(Words, path);

    public static string SkipThisName(string name) => SkipThisLabel(Words, name);
}

/// <summary>A step of a path bar (BreadcrumbBar): its words, and the folder it goes to (null: the start).</summary>
public sealed record Crumb(string Label, string? Path)
{
    public override string ToString() => Label;
}
