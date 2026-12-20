using BitSpring.Model;
using Microsoft.Windows.Storage.Pickers;

namespace BitSpring.App;

/// <summary>
/// Music into the queue until the library comes (stage 4): the system's file and folder
/// pickers, over the main window, then the store's <see cref="PlayerStore.AddPathsAsync"/>, as a
/// drop on the window (the web page's <c>pickFiles</c>). The Windows App SDK's own pickers: they
/// take the window's id, so an unpackaged app needs no <c>InitializeWithWindow</c>, and they
/// answer with paths.
/// </summary>
internal static class Opening
{
    /// <summary>Audio files, and archives of them (the core takes the music inside), as many as are picked (the web page's "Add files").</summary>
    public static async Task AddFilesAsync(Session session)
    {
        var picker = new FileOpenPicker(session.Window)
        {
            SuggestedStartLocation = PickerLocationId.MusicLibrary,
            ViewMode = PickerViewMode.List,
        };
        picker.FileTypeChoices.Add(session.Store.Strings.T("dialog.audio"), [.. Format.AudioExtensions.Concat(Format.ArchiveExtensions).Select(e => "." + e)]);
        var picked = await picker.PickMultipleFilesAsync();
        if (picked is { Count: > 0 })
        {
            await session.Store.AddPathsAsync(picked.Select(f => f.Path).ToArray());
        }
    }

    /// <summary>Folders (an album, a few): their audio files, walked in order.</summary>
    public static async Task AddFoldersAsync(Session session)
    {
        var picked = await PickFoldersAsync(session);
        if (picked.Count > 0)
        {
            await session.Store.AddPathsAsync(picked);
        }
    }

    /// <summary>Music folders for the library (its "Choose folder", the folders dialog's "Add folder"): the core scans them.</summary>
    public static async Task AddLibraryFoldersAsync(Session session)
    {
        var picked = await PickFoldersAsync(session);
        if (picked.Count > 0)
        {
            await session.Library.AddFoldersAsync(picked);
        }
    }

    private static async Task<IReadOnlyList<string>> PickFoldersAsync(Session session)
    {
        var picker = new FolderPicker(session.Window)
        {
            SuggestedStartLocation = PickerLocationId.MusicLibrary,
            ViewMode = PickerViewMode.List,
        };
        var picked = await picker.PickMultipleFoldersAsync();
        return picked is { Count: > 0 } ? picked.Select(f => f.Path).ToArray() : [];
    }
}
