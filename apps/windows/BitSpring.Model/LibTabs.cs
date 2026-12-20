namespace BitSpring.Model;

// The library's tabs as the listener sets them (Settings, Library tabs; Android's LibTabs.kt): in
// their order, each shown or hidden. Kept as "lib.tabs", a list of the sections' ids in that order,
// a hidden one written "-id": ["albums", "folders", "-artists", ...]. Part of ui-settings.json, so
// a settings backup carries it between the apps.

/// <summary>One of the library's tabs: its section, and whether the section bar shows it.</summary>
public sealed record LibTab(LibView View, bool Shown);

/// <summary>The rules of the library's tabs: plain functions, for the stores and the tests.</summary>
public static class LibTabs
{
    private const string Hidden = "-";

    private static readonly IReadOnlyList<LibView> Views = Enum.GetValues<LibView>();

    /// <summary>Every tab shown, in the app's own order.</summary>
    public static IReadOnlyList<LibTab> Standard { get; } = [.. Views.Select(v => new LibTab(v, true))];

    /// <summary>
    /// The tabs a stored list makes: every section once, in the stored order (ids not known are left
    /// out, a section stored twice counts where it is first), the sections it doesn't name after it,
    /// shown (a section added in a later version). At least one shows: a list hiding all shows the first.
    /// </summary>
    public static IReadOnlyList<LibTab> Of(IReadOnlyList<string> stored)
    {
        var tabs = new List<LibTab>();
        foreach (string id in stored)
        {
            if (ViewOf(id) is { } view && tabs.All(t => t.View != view))
            {
                tabs.Add(new LibTab(view, !id.StartsWith(Hidden, StringComparison.Ordinal)));
            }
        }
        tabs.AddRange(Standard.Where(s => tabs.All(t => t.View != s.View)).ToList());
        if (!tabs.Any(t => t.Shown))
        {
            tabs[0] = tabs[0] with { Shown = true };
        }
        return tabs;
    }

    /// <summary>
    /// <paramref name="tabs"/> as they are stored (see <see cref="Of"/>). The ids in
    /// <paramref name="before"/> (the list stored until now) that aren't sections of this app stay at
    /// their places: another platform's, or a later version's, which read the same list.
    /// </summary>
    public static IReadOnlyList<string> Stored(IReadOnlyList<LibTab> tabs, IReadOnlyList<string> before)
    {
        List<string> list = [.. tabs.Select(t => t.Shown ? t.View.Name() : Hidden + t.View.Name())];
        for (int i = 0; i < before.Count; i++)
        {
            if (ViewOf(before[i]) is null)
            {
                list.Insert(Math.Min(i, list.Count), before[i]);
            }
        }
        return list;
    }

    /// <summary>
    /// The sections the bar shows, in order: those shown, and <paramref name="current"/> where it
    /// stands among them when it is hidden (the library went there from elsewhere: an album's artist,
    /// "Show in folders", the player's "go to"). It goes from the bar once another tab is picked.
    /// </summary>
    public static IReadOnlyList<LibView> Row(IReadOnlyList<LibTab> tabs, LibView current) =>
        [.. tabs.Where(t => t.Shown || t.View == current).Select(t => t.View)];

    /// <summary><paramref name="tabs"/> with <paramref name="view"/> shown or hidden; the last one shown stays.</summary>
    public static IReadOnlyList<LibTab> WithShown(IReadOnlyList<LibTab> tabs, LibView view, bool shown) =>
        !shown && tabs.Count(t => t.Shown) <= 1 ? tabs : [.. tabs.Select(t => t.View == view ? t with { Shown = shown } : t)];

    /// <summary><paramref name="tabs"/> with <paramref name="view"/> moved <paramref name="by"/> places (-1: up), as far as the list goes.</summary>
    public static IReadOnlyList<LibTab> Moved(IReadOnlyList<LibTab> tabs, LibView view, int by)
    {
        var list = tabs.ToList();
        int from = list.FindIndex(t => t.View == view);
        if (from < 0)
        {
            return tabs;
        }
        var tab = list[from];
        list.RemoveAt(from);
        list.Insert(Math.Clamp(from + by, 0, list.Count), tab);
        return list;
    }

    /// <summary>
    /// The section the library is on: <paramref name="hiddenOpen"/>, a section whose tab is hidden
    /// that it went to this run (from an album or the player), else <paramref name="picked"/>, the tab
    /// last picked while it is shown, else the first tab shown. Only a shown tab is kept between runs:
    /// the next one opens on the bar.
    /// </summary>
    public static LibView Open(IReadOnlyList<LibTab> tabs, LibView? picked, LibView? hiddenOpen) =>
        hiddenOpen ?? (picked is { } p && IsShown(tabs, p) ? p : tabs.First(t => t.Shown).View);

    public static bool IsShown(IReadOnlyList<LibTab> tabs, LibView view) => tabs.Any(t => t.View == view && t.Shown);

    /// <summary>The section an id names ("folders", hidden "-folders"); null: none of this app's.</summary>
    public static LibView? ViewOf(string id)
    {
        string name = id.StartsWith(Hidden, StringComparison.Ordinal) ? id[Hidden.Length..] : id;
        return Views.Where(v => v.Name() == name).Select(v => (LibView?)v).FirstOrDefault();
    }
}
