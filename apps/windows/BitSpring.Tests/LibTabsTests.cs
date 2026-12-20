using System.Text.Json.Nodes;
using BitSpring.Model;
using static BitSpring.Model.LibView;

namespace BitSpring.Tests;

// The library's tabs as the listener sets them (Settings, Library tabs; Android's LibTabsTest.kt),
// then the library following them over the stand-in core.

public sealed class LibTabsTests
{
    private static readonly IReadOnlyList<LibView> All = Enum.GetValues<LibView>();

    private static IEnumerable<LibView> Shown(IReadOnlyList<LibTab> tabs) => tabs.Where(t => t.Shown).Select(t => t.View);

    [Fact]
    public void NothingSetIsEveryTabInTheAppsOrder()
    {
        var tabs = LibTabs.Of([]);
        Assert.Equal(All, Shown(tabs));
        Assert.Equal(["albums", "artists", "tracks", "genres", "folders", "playlists"], LibTabs.Stored(tabs, []));
    }

    [Fact]
    public void TheStoredOrderAndHiddenTabsComeBack()
    {
        string[] stored = ["folders", "albums", "-artists", "tracks", "-genres", "playlists"];
        var tabs = LibTabs.Of(stored);
        Assert.Equal([Folders, Albums, Artists, Tracks, Genres, Playlists], tabs.Select(t => t.View));
        Assert.Equal([Folders, Albums, Tracks, Playlists], Shown(tabs));
        Assert.Equal(stored, LibTabs.Stored(tabs, stored));
    }

    [Fact]
    public void AListFromAnotherVersionStillGivesEveryTabOnce()
    {
        // An id not known is left out, a repeat counts where it is first, a section not named joins at the end.
        var tabs = LibTabs.Of(["folders", "radio", "-folders", "albums"]);
        Assert.Equal([Folders, Albums, Artists, Tracks, Genres, Playlists], tabs.Select(t => t.View));
        Assert.Equal(tabs.Select(t => t.View), Shown(tabs));
        // All hidden: the first shows.
        Assert.Equal([Genres], Shown(LibTabs.Of(["-genres", .. All.Select(v => "-" + v.Name())])));
    }

    [Fact]
    public void AnotherPlatformsTabStaysInTheListStored()
    {
        string[] before = ["folders", "-radio", "albums"];
        var tabs = LibTabs.WithShown(LibTabs.Of(before), Albums, false);
        Assert.Equal(["folders", "-radio", "-albums", "artists", "tracks", "genres", "playlists"], LibTabs.Stored(tabs, before));
    }

    [Fact]
    public void TheLastTabShownStays()
    {
        var tabs = LibTabs.Of([.. All.Where(v => v != Albums).Select(v => "-" + v.Name())]);
        Assert.Equal([Albums], Shown(tabs));
        tabs = LibTabs.WithShown(tabs, Albums, false);
        Assert.Equal([Albums], Shown(tabs));
        tabs = LibTabs.WithShown(tabs, Folders, true);
        tabs = LibTabs.WithShown(tabs, Albums, false);
        Assert.Equal([Folders], Shown(tabs));
    }

    [Fact]
    public void ATabMovesWithinTheList()
    {
        var tabs = LibTabs.Of([]);
        Assert.Equal([Albums, Tracks, Artists, Genres, Folders, Playlists], LibTabs.Moved(tabs, Tracks, -1).Select(t => t.View));
        Assert.Equal([Artists, Albums, Tracks, Genres, Folders, Playlists], LibTabs.Moved(tabs, Albums, 1).Select(t => t.View));
        // At either end it stays.
        Assert.Equal(tabs, LibTabs.Moved(tabs, Albums, -1));
        Assert.Equal(tabs, LibTabs.Moved(tabs, Playlists, 1));
    }

    [Fact]
    public void AHiddenSectionOpenShowsItsTabWhereItStands()
    {
        var tabs = LibTabs.Of(["albums", "-artists", "folders", "-tracks", "genres", "playlists"]);
        Assert.Equal([Albums, Folders, Genres, Playlists], LibTabs.Row(tabs, Folders));
        // An album's artist opened from the Albums tab: Artists is there, in its place, while it is open.
        Assert.Equal([Albums, Artists, Folders, Genres, Playlists], LibTabs.Row(tabs, Artists));
    }

    [Fact]
    public void TheLibraryOpensOnATabOfTheBar()
    {
        var tabs = LibTabs.Of(["folders", "-albums"]);
        // Nothing picked yet: the first tab shown.
        Assert.Equal(Folders, LibTabs.Open(tabs, null, null));
        Assert.Equal(Genres, LibTabs.Open(tabs, Genres, null));
        // The tab picked last, hidden since: the first shown again; picked again once it shows.
        Assert.Equal(Folders, LibTabs.Open(tabs, Albums, null));
        Assert.Equal(Albums, LibTabs.Open(LibTabs.WithShown(tabs, Albums, true), Albums, null));
        // A hidden section reached this run stays open whatever is changed meanwhile.
        Assert.Equal(Albums, LibTabs.Open(LibTabs.Moved(tabs, Genres, -1), Genres, Albums));
    }
}

public sealed class LibraryTabsTests
{
    private static LibraryStore Library(UiSettings settings)
    {
        var api = new PlayerApi(new FakeBackend(FakeScene.BitPerfect, new ManualTime()));
        return new LibraryStore(api, new PlayerStore(api, settings, Texts.English, InlineDispatcher.Instance), settings, InlineDispatcher.Instance);
    }

    private static UiSettings Kept(params string[] tabs) => new(new JsonObject { ["lib.tabs"] = new JsonArray([.. tabs.Select(t => JsonValue.Create(t))]) });

    [Fact]
    public void TheTabsSetAreKeptAndReset()
    {
        var settings = new UiSettings(new JsonObject());
        var lib = Library(settings);
        Assert.Equal(Enum.GetValues<LibView>(), lib.RowTabs);
        Assert.False(lib.TabsChanged);
        lib.MoveTab(Folders, -4);
        lib.SetTabShown(Genres, false);
        Assert.Equal([Folders, Albums, Artists, Tracks, Playlists], lib.RowTabs);
        Assert.True(lib.TabsChanged);
        Assert.Equal(["folders", "albums", "artists", "tracks", "-genres", "playlists"], settings.StringList("lib.tabs"));
        // The next start reads them back.
        Assert.Equal(lib.RowTabs, Library(settings).RowTabs);
        lib.ResetTabs();
        Assert.False(lib.TabsChanged);
        Assert.Equal(Enum.GetValues<LibView>(), lib.RowTabs);
        Assert.False(Library(settings).TabsChanged);
    }

    [Fact]
    public void ASectionHiddenGoneToFromElsewhereHasItsTabWhileItIsOpen()
    {
        var settings = Kept("albums", "-artists", "tracks", "genres", "folders", "playlists");
        var lib = Library(settings);
        lib.View = Tracks;
        Assert.Equal("tracks", settings.String("lib.view", ""));
        lib.View = Artists;
        Assert.Contains(Artists, lib.RowTabs);
        // Not where the library opens next time.
        Assert.Equal("tracks", settings.String("lib.view", ""));
        Assert.Equal(Tracks, Library(settings).View);
        lib.View = Albums;
        Assert.DoesNotContain(Artists, lib.RowTabs);
        Assert.Equal("albums", settings.String("lib.view", ""));
    }

    [Fact]
    public void TheTabOpenHiddenGivesWayToTheFirstShown()
    {
        var settings = new UiSettings(new JsonObject());
        var lib = Library(settings);
        lib.View = Genres;
        lib.SetTabShown(Genres, false);
        Assert.Equal(Albums, lib.View);
        Assert.DoesNotContain(Genres, lib.RowTabs);
        // Shown again: the tab last picked.
        lib.SetTabShown(Genres, true);
        Assert.Equal(Genres, lib.View);
        // The last one shown can't be hidden.
        foreach (var view in Enum.GetValues<LibView>())
        {
            lib.SetTabShown(view, false);
        }
        Assert.Equal([Playlists], lib.RowTabs);
        Assert.Equal(Playlists, lib.View);
    }

    [Fact]
    public void AnotherPlatformsTabIsNotLost()
    {
        var settings = Kept("radio", "folders", "albums");
        var lib = Library(settings);
        Assert.Equal(Folders, lib.View);
        lib.SetTabShown(Albums, false);
        Assert.Equal(["radio", "folders", "-albums", "artists", "tracks", "genres", "playlists"], settings.StringList("lib.tabs"));
    }
}
