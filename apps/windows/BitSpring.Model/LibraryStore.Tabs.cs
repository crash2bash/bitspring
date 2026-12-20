using CommunityToolkit.Mvvm.ComponentModel;

namespace BitSpring.Model;

// The library's tabs (LibTabs.cs): which sections the bar shows and in what order, set in the
// settings (Library tabs), and the section the library is on among them.
public sealed partial class LibraryStore
{
    /// <summary>The tab last picked (<c>lib.view</c>): where the library opens next time, while it is shown.</summary>
    private LibView? picked;
    /// <summary>The section gone to from elsewhere though its tab is hidden; null: the library is on a tab of the bar's own.</summary>
    private LibView? hiddenOpen;
    /// <summary>The section follows a change of the tabs: no tab was picked.</summary>
    private bool following;

    /// <summary>Every section in the listener's order, each shown or hidden (<c>lib.tabs</c>).</summary>
    [ObservableProperty]
    [NotifyPropertyChangedFor(nameof(TabsChanged))]
    public partial IReadOnlyList<LibTab> Tabs { get; private set; } = LibTabs.Standard;

    /// <summary>The sections the bar shows: the tabs shown, and a hidden one while the library is on it.</summary>
    [ObservableProperty]
    public partial IReadOnlyList<LibView> RowTabs { get; private set; } = [];

    /// <summary>The tabs aren't the app's own any more: they can be put back.</summary>
    public bool TabsChanged => !Tabs.SequenceEqual(LibTabs.Standard);

    /// <summary>The tabs and the section as they were left.</summary>
    private void LoadTabs()
    {
        Tabs = LibTabs.Of(settings.StringList("lib.tabs"));
        string last = settings.String("lib.view", "");
        picked = last.StartsWith('-') ? null : LibTabs.ViewOf(last);
        following = true;
        View = LibTabs.Open(Tabs, picked, null);
        following = false;
        ShowRowTabs();
    }

    /// <summary>A section picked, or gone to from elsewhere: one whose tab is hidden is there while it is open, and not where the library opens next time.</summary>
    private void FollowView(LibView view)
    {
        if (!following)
        {
            if (LibTabs.IsShown(Tabs, view))
            {
                hiddenOpen = null;
                picked = view;
                settings.Put("lib.view", view.Name());
            }
            else
            {
                hiddenOpen = view;
            }
        }
        ShowRowTabs();
    }

    /// <summary>A section's tab shown or hidden (the last one shown stays).</summary>
    public void SetTabShown(LibView view, bool shown) => SetTabs(LibTabs.WithShown(Tabs, view, shown));

    /// <summary>A section's tab moved <paramref name="by"/> places (-1: up).</summary>
    public void MoveTab(LibView view, int by) => SetTabs(LibTabs.Moved(Tabs, view, by));

    /// <summary>Every tab shown, in the app's own order.</summary>
    public void ResetTabs()
    {
        // (Another platform's sections come back with their own defaults: nothing of the list stays.)
        settings.Put("lib.tabs", LibTabs.Stored(LibTabs.Standard, []));
        ApplyTabs(LibTabs.Standard);
    }

    private void SetTabs(IReadOnlyList<LibTab> tabs)
    {
        if (tabs.SequenceEqual(Tabs))
        {
            return;
        }
        settings.Put("lib.tabs", LibTabs.Stored(tabs, settings.StringList("lib.tabs")));
        ApplyTabs(tabs);
    }

    private void ApplyTabs(IReadOnlyList<LibTab> tabs)
    {
        Tabs = tabs;
        following = true;
        View = LibTabs.Open(tabs, picked, hiddenOpen);
        following = false;
        ShowRowTabs();
    }

    private void ShowRowTabs()
    {
        var row = LibTabs.Row(Tabs, View);
        if (!row.SequenceEqual(RowTabs))
        {
            RowTabs = row;
        }
    }
}
