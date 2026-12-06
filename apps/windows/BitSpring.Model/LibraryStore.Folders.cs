using CommunityToolkit.Mvvm.ComponentModel;

namespace BitSpring.Model;

/// <summary>A library folder in the folders dialog: its path, how many tracks (or "skipped"), the folders inside it left out.</summary>
public sealed record LibraryFolderRow(string Path, string Facts, bool Off, IReadOnlyList<SkippedFolder> Except);

/// <summary>A folder left out of a library folder: "except Podcasts".</summary>
public sealed record SkippedFolder(string Path, string Label);

/// <summary>A folder "Skip a folder" offers: its name, how many tracks, whether it can be walked into.</summary>
public sealed record SkipChoice(LibrarySubfolder Folder, string Facts);

// The music folders dialog (LibraryFolders.svelte): which folders are scanned, which folders inside
// them are skipped, and the walk through the folders that "Skip a folder" offers.
public sealed partial class LibraryStore
{
    /// <summary>What each library folder holds, by path (asked again when the folders or the revision change).</summary>
    private Dictionary<string, LibrarySubfolder> held = [];
    private string shape = "";
    private readonly List<LibrarySubfolder> trail = [];

    /// <summary>The library folders, as the dialog lists them.</summary>
    [ObservableProperty]
    public partial IReadOnlyList<LibraryFolderRow> FolderList { get; private set; } = [];

    /// <summary>"Skip a folder" is walking: the folders it offers here; null: the dialog shows the library folders.</summary>
    [ObservableProperty]
    public partial IReadOnlyList<SkipChoice>? SkipChoices { get; private set; }

    /// <summary>Where the walk is: the folder's name, or "Skip a folder…" at its start.</summary>
    [ObservableProperty]
    public partial string SkipTitle { get; private set; } = "";

    /// <summary>The folders' track counts, fetched again only when the folders or the library changed.</summary>
    private void StatusShape()
    {
        if (Status is not { } st)
        {
            return;
        }
        string now = string.Join("\n", [st.Revision.ToString(System.Globalization.CultureInfo.InvariantCulture), .. st.Folders, "", .. st.Skipped]);
        MakeFolderList();
        if (now == shape)
        {
            return;
        }
        shape = now;
        _ = LoadHeldAsync();
    }

    private async Task LoadHeldAsync()
    {
        try
        {
            var roots = await OnUi(api.LibrarySubfoldersAsync(null));
            held = roots.GroupBy(f => f.Path).ToDictionary(g => g.Key, g => g.First());
        }
        catch (Exception)
        {
            // No counts: the rows say less.
            return;
        }
        MakeFolderList();
    }

    private void MakeFolderList()
    {
        var s = Strings;
        if (Status is not { } st)
        {
            FolderList = [];
            return;
        }
        // The library folder a skipped one belongs to: the nearest one that holds it.
        string? HomeOf(string skipped) =>
            st.Folders.Where(f => f != skipped && FolderPlace.IsInside(skipped, f)).OrderByDescending(f => f.Length).FirstOrDefault();
        string Below(string skipped, string folder) => string.Join(" / ", FolderPlace.Parts(skipped[folder.Length..]));
        FolderList = [.. st.Folders.Select(path =>
        {
            bool off = st.Skipped.Contains(path);
            string facts = off ? s.T("lib.skippedState") : held.TryGetValue(path, out var info) ? s.Tn("lib.nTracks", info.Tracks) : "";
            List<SkippedFolder> except = off ? [] : [.. st.Skipped.Where(k => HomeOf(k) == path).Select(k => new SkippedFolder(k, s.Sentences(s.T("lib.except"), Below(k, path))))];
            return new LibraryFolderRow(path, facts, off, except);
        })];
    }

    /// <summary>Folders picked into the library, one after another: each starts a scan.</summary>
    public async Task AddFoldersAsync(IEnumerable<string> paths)
    {
        foreach (string path in paths)
        {
            await FolderCommandAsync(api.LibraryAddFolderAsync(path));
        }
    }

    public Task RemoveFolderAsync(string path) => FolderCommandAsync(api.LibraryRemoveFolderAsync(path));

    /// <summary>A skipped folder back into the library.</summary>
    public Task IncludeFolderAsync(string path) => FolderCommandAsync(api.LibraryUnskipFolderAsync(path));

    public Task RescanAsync() => FolderCommandAsync(api.LibraryRescanAsync());

    // MARK: Skip a folder

    /// <summary>"Skip a folder…": the walk starts at the library folders (with one, inside it).</summary>
    public async Task StartSkipAsync()
    {
        trail.Clear();
        FolderError = null;
        var st = Status;
        if (st is { Folders.Count: 1 } && held.TryGetValue(st.Folders[0], out var only) && only.HasSubfolders)
        {
            await EnterAsync(only);
            return;
        }
        await ChoicesAsync(null, Strings.T("lib.skipFolder"));
    }

    /// <summary>Into a folder offered, to skip one inside it.</summary>
    public async Task EnterAsync(LibrarySubfolder folder)
    {
        trail.Add(folder);
        await ChoicesAsync(folder.Path, folder.Name);
    }

    /// <summary>A level back; from the start, the walk ends.</summary>
    public async Task SkipBackAsync()
    {
        if (trail.Count == 0)
        {
            EndSkip();
            return;
        }
        trail.RemoveAt(trail.Count - 1);
        if (trail.Count == 0 && Status is { Folders.Count: 1 })
        {
            EndSkip();
            return;
        }
        await ChoicesAsync(trail.LastOrDefault()?.Path, trail.LastOrDefault()?.Name ?? Strings.T("lib.skipFolder"));
    }

    /// <summary>The walk ends, nothing skipped.</summary>
    public void EndSkip()
    {
        trail.Clear();
        SkipChoices = null;
    }

    /// <summary>The folder left out, with everything in it; the walk ends.</summary>
    public async Task SkipAsync(LibrarySubfolder folder)
    {
        EndSkip();
        await FolderCommandAsync(api.LibrarySkipFolderAsync(folder.Path));
    }

    private async Task ChoicesAsync(string? path, string title)
    {
        List<LibrarySubfolder> found;
        try
        {
            found = await OnUi(api.LibrarySubfoldersAsync(path));
        }
        catch (Exception e)
        {
            FolderError = Strings.ErrorText(PlayerApi.EngineErrorOf(e));
            return;
        }
        var s = Strings;
        SkipTitle = title;
        SkipChoices = [.. found.Select(f => new SkipChoice(f, s.Tn("lib.nTracks", f.Tracks)))];
    }
}
