import Foundation

/// Where the core keeps its files: the five folders Tauri gave the command layer
/// (`app.path()` in apps/desktop/src-tauri/src). They must be the very folders the Tauri app
/// used, or users lose their library, playlists and settings when the native app replaces it.
public struct CoreFolders: Sendable, Hashable {
    /// Settings, the library index, playlists, favourites, crash reports (Tauri's `app_data_dir`).
    public var data: URL
    /// Covers and other copies that can be made again (`app_cache_dir`).
    public var cache: URL
    /// Data that stays on this device (`app_local_data_dir`): on Apple platforms the same folder
    /// as ``data``.
    public var localData: URL
    /// The user's documents (`document_dir`; iPhone: the folder Files shows, where the music
    /// copied to the phone lives).
    public var documents: URL?
    /// Where a Mac saves exported playlists (`download_dir`).
    public var downloads: URL?

    public init(data: URL, cache: URL, localData: URL, documents: URL?, downloads: URL?) {
        self.data = data
        self.cache = cache
        self.localData = localData
        self.documents = documents
        self.downloads = downloads
    }

    /// The identifier of the Mac app from the website (the Tauri app's tauri.conf.json): its
    /// folders are in the user's own Library.
    public static let websiteMacIdentifier = "dev.local.hifi"
    /// The identifier of the iPhone app and the Mac App Store app (tauri.ios.conf.json,
    /// tauri.appstore.conf.json): their folders are in the app's container.
    public static let storeIdentifier = "app.bitspring.player"

    /// The folders Tauri 2 gave the app with this bundle identifier, worked out as Tauri does it
    /// on macOS and iOS (its `src/path/desktop.rs` over the `dirs` crate; crates/apple/README.md
    /// has the table):
    ///
    /// - data, local data: `$HOME/Library/Application Support/<identifier>`
    /// - cache: `$HOME/Library/Caches/<identifier>`
    /// - documents: `$HOME/Documents`; downloads: `$HOME/Downloads`
    ///
    /// `$HOME` is the app's container in a sandboxed Mac app and on iPhone (the system sets it
    /// so), the user's home folder otherwise: the same answer Tauri got in the same app. Pass the
    /// identifier the *Tauri* app had, which a new app with another bundle id must still use to
    /// find the old data. `home` is for tests; leave it out.
    public static func standard(bundleIdentifier: String, home: URL? = nil) -> CoreFolders {
        let home = home ?? homeFolder()
        let library = home.appending(path: "Library", directoryHint: .isDirectory)
        let data = library
            .appending(path: "Application Support", directoryHint: .isDirectory)
            .appending(path: bundleIdentifier, directoryHint: .isDirectory)
        let cache = library
            .appending(path: "Caches", directoryHint: .isDirectory)
            .appending(path: bundleIdentifier, directoryHint: .isDirectory)
        return CoreFolders(
            data: data,
            cache: cache,
            localData: data,
            documents: home.appending(path: "Documents", directoryHint: .isDirectory),
            downloads: home.appending(path: "Downloads", directoryHint: .isDirectory)
        )
    }

    /// The home folder as Rust's `dirs` crate finds it: `$HOME` when set and not empty (always,
    /// in an app), else what the system says. (The app's container in a sandboxed Mac app and on
    /// the iPhone; WebKit keeps the web view's data below it too.)
    public static func homeFolder() -> URL {
        if let home = ProcessInfo.processInfo.environment["HOME"], !home.isEmpty {
            return URL(filePath: home, directoryHint: .isDirectory)
        }
        return URL(filePath: NSHomeDirectory(), directoryHint: .isDirectory)
    }
}
