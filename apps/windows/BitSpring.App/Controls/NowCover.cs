using BitSpring.Model;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Input;

namespace BitSpring.App.Controls;

/// <summary>
/// The playing track's cover, the bar at the foot's and Now Playing's (design/mock/win-folders.html,
/// #tracks): a click leads back to where the queue was started (<see cref="Session.GoToSource"/>);
/// a right-click (or the menu key) offers "Open the album", "Open the artist" (when there is one),
/// "Open the folder" (only for a library track: the Folders section is the library's) and "Add
/// to playlist", as the Mac's GoToLibrary menu.
/// </summary>
public static class NowCover
{
    /// <summary>Makes <paramref name="cover"/> such a cover: its menu worded with <paramref name="openAlbum"/> and <paramref name="openArtist"/> (their keys where it is).</summary>
    public static void Attach(UIElement cover, string openAlbum, string openArtist) =>
        cover.ContextRequested += (sender, args) =>
        {
            if (sender is FrameworkElement at && Menu(at, openAlbum, openArtist) is { } menu)
            {
                var options = new FlyoutShowOptions();
                if (args.TryGetPosition(at, out var point))
                {
                    options.Position = point;
                }
                menu.ShowAt(at, options);
                args.Handled = true;
            }
        };

    /// <summary>The menu for the track on show, by <paramref name="at"/>; null with nothing on show (or while the channel check plays).</summary>
    public static MenuFlyout? Menu(FrameworkElement at, string openAlbum, string openArtist)
    {
        var session = Session.Current;
        var store = session.Store;
        if (store.Shown is not { } shown || store.Testing)
        {
            return null;
        }
        var s = store.Strings;
        var menu = new MenuFlyout();
        void Add(string words, string glyph, Action act)
        {
            var item = new MenuFlyoutItem { Text = words, Icon = new FontIcon { Glyph = glyph } };
            item.Click += (_, _) => act();
            menu.Items.Add(item);
        }
        Add(s.T(openAlbum), "\uE93C", () => session.GotoNow());
        if (shown.Artist is { Length: > 0 })
        {
            Add(s.T(openArtist), "\uE77B", () => session.GotoNow(artist: true));
        }
        if (session.NowInLibrary)
        {
            Add(s.T("mini.openFolder"), "\uE8B7", () => session.GotoNow(folder: true));
        }
        Add(s.T("pl.add"), "\uE90B", () =>
            PlaylistPickerFlyout.Show(at, session.Playlists.EntriesOfPaths((string[])[shown.Path]), shown.Title, store.Artist, inWindow: session.Options.Snapshot is not null));
        return menu;
    }
}
