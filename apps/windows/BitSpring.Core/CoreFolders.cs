using System.Runtime.InteropServices;

namespace BitSpring.Core;

/// <summary>Whose folders the core gets: the two Windows apps there are, or the native app's own while it is being built.</summary>
public enum AppBuild
{
    /// <summary>
    /// The native app in development: identifier <c>app.bitspring.dev</c>, folders of its own
    /// under the same known folders. It never writes into a Tauri app's data, which the Tauri
    /// app installed on the same machine reads (and an older Tauri build may not read what a
    /// newer core wrote). Every local build's (BitSpringChannel Dev, Directory.Build.props): the
    /// website's and the Store's builds are made for a release only (apps/windows/release).
    /// </summary>
    Development,

    /// <summary>The website's installer: unpackaged, identifier <c>dev.local.hifi</c>.</summary>
    Website,

    /// <summary>The Microsoft Store's MSIX: identifier <c>app.bitspring.player</c>.</summary>
    Store,
}

/// <summary>
/// Where the core keeps its files: the five folders Tauri gave the command layer
/// (<c>app.path()</c> in apps/desktop/src-tauri/src). The released app's must be the very folders
/// the Tauri app used, or users lose their library, playlists and settings when the native app
/// replaces it (crates/windows/README.md, Folders, has how Tauri found them); a development
/// build keeps to folders of its own (<see cref="AppBuild.Development"/>).
/// </summary>
/// <param name="Data">Settings, the library index, playlists, favourites, crash reports (Tauri's <c>app_data_dir</c>).</param>
/// <param name="Cache">Covers and other copies that can be made again (<c>app_cache_dir</c>).</param>
/// <param name="LocalData">Data that stays on this machine (<c>app_local_data_dir</c>): on Windows the same folder as <paramref name="Cache"/>.</param>
/// <param name="Documents">The user's documents (<c>document_dir</c>), or null when Windows has none.</param>
/// <param name="Downloads">Where exported playlists and presets go (<c>download_dir</c>), or null when Windows has none.</param>
public sealed record CoreFolders(string Data, string Cache, string LocalData, string? Documents, string? Downloads)
{
    /// <summary>The website app's identifier (the Tauri app's tauri.conf.json).</summary>
    public const string WebsiteIdentifier = "dev.local.hifi";

    /// <summary>The Store app's identifier (tauri.msstore.conf.json).</summary>
    public const string StoreIdentifier = "app.bitspring.player";

    /// <summary>The native app's own while in development: no Tauri app has it.</summary>
    public const string DevelopmentIdentifier = "app.bitspring.dev";

    /// <summary>The identifier that names <paramref name="build"/>'s folders (the Tauri app's, for its two builds).</summary>
    public static string IdentifierOf(AppBuild build) => build switch
    {
        AppBuild.Development => DevelopmentIdentifier,
        AppBuild.Website => WebsiteIdentifier,
        AppBuild.Store => StoreIdentifier,
        _ => throw new ArgumentOutOfRangeException(nameof(build)),
    };

    /// <summary>
    /// The folders of <paramref name="build"/> on this machine, for this user: for the website
    /// and the Store, those the Tauri app had. Every build passes the plain paths: the Store's
    /// MSIX, packaged and with the Tauri app's package identity, finds its files where Windows
    /// redirected them, as the Tauri app did.
    /// </summary>
    public static CoreFolders Standard(AppBuild build)
    {
        // GetFolderPath asks SHGetKnownFolderPath for the same known folders, with the same
        // flags (none) as Rust's `dirs` did for Tauri. It answers "" for a folder Windows lacks.
        static string? Known(Environment.SpecialFolder folder) =>
            Environment.GetFolderPath(folder) is { Length: > 0 } path ? path : null;
        return From(
            IdentifierOf(build),
            roamingAppData: Known(Environment.SpecialFolder.ApplicationData) ?? throw new InvalidOperationException("Windows has no AppData\\Roaming folder for this user"),
            localAppData: Known(Environment.SpecialFolder.LocalApplicationData) ?? throw new InvalidOperationException("Windows has no AppData\\Local folder for this user"),
            documents: Known(Environment.SpecialFolder.MyDocuments),
            downloads: KnownFolder.Downloads());
    }

    /// <summary>
    /// The folders for <paramref name="identifier"/> under the given known folders, joined as
    /// Tauri joined them: <c>data_dir</c> under the roaming AppData, <c>cache_dir</c> and
    /// <c>local_data_dir</c> both under the local one; documents and downloads as they are.
    /// </summary>
    public static CoreFolders From(string identifier, string roamingAppData, string localAppData, string? documents, string? downloads)
    {
        string local = Path.Join(localAppData, identifier);
        return new CoreFolders(Path.Join(roamingAppData, identifier), local, local, documents, downloads);
    }
}

/// <summary>The known folder .NET has no <see cref="Environment.SpecialFolder"/> for.</summary>
internal static partial class KnownFolder
{
    private static readonly Guid FolderIdDownloads = new("374DE290-123F-4565-9164-39C4925E467B");

    /// <summary>
    /// FOLDERID_Downloads as Rust's <c>dirs</c> asked for it: <c>SHGetKnownFolderPath</c> with
    /// no flags; null when it fails, as <c>dirs</c> answered None.
    /// </summary>
    public static string? Downloads()
    {
        int hr = SHGetKnownFolderPath(FolderIdDownloads, 0, 0, out nint path);
        try
        {
            return hr == 0 ? Marshal.PtrToStringUni(path) : null;
        }
        finally
        {
            // The shell allocates the path even on some failures; freeing NULL does nothing.
            Marshal.FreeCoTaskMem(path);
        }
    }

    [LibraryImport("shell32.dll")]
    private static partial int SHGetKnownFolderPath(in Guid folderId, uint flags, nint token, out nint path);
}
