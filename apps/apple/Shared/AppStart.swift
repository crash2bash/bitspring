import BitSpringCore
import BitSpringModel
import BitSpringUI
import Foundation

/// How the app starts, for both app targets: on the stand-in core when launched with
/// `-demo <scene>` (screenshots and checks: plays nothing, keeps its settings in memory), else
/// on the Rust core in this app's own folders.
///
/// Launch arguments (read from the argument domain, as any `-key value` is):
/// - `-demo <scene>`: bitperfect, processed, dsd, lossy, none, error, advance, empty (an empty
///   library), scanning (the library mid-scan), upsampled, dsdout, levelling, convolution, crash,
///   remote, headphones (processing at work, the notices, the remote), eq, eqprofile, eqbypass,
///   eqedit, eqpick, eqimport (the Equalizer tab), playlists, smartedit, pick, tags, tagsone (the
///   Library), lyrics, lyricsplain, lyricsnone, lyricsoffline (the Lyrics face): see `DemoScene`.
/// With `-demo` only, the screen to start on (nothing is saved):
/// - `-tab <player|library|eq|queue>`, `-face <cover|signal|lyrics>`, `-language <code>` (a
///   code of UiLocale.all), `-libview <albums|artists|tracks|genres>`, `-search <text>`.
/// - `-sheet <output|enhancers|settings>`: a sheet open at the start (also on the real core);
///   `-scrollTo <part>` opens it full height at that part (Enhancers: upsampling, dsd, eq,
///   crossfeed, level, lossy; Settings: playback, network, about); with no sheet, the Equalizer
///   tab at that part (bands, ir).
/// - `-album <title>`: that album's page open (also on the real core, once the library is in).
/// - `-playlist <name>`: that playlist open in the Library (also on the real core); `-rules YES`
///   with it opens a smart playlist's rule editor.
/// - `-tags <album title>`: the tag editor open for that album (also on the real core).
/// On the real core, for automated checks:
/// - `-open <path>` (repeatable): plays those files (or folders) at the start, the queue made
///   of them; with `-paused YES` the first is loaded and held at its start (nothing is heard).
/// - `-libraryFolder <path>`: that folder into the library (the Mac; once: a folder the library
///   has already is left as it is).
/// - `-output <name>`: the output to play on, by its name (or uid) as the list has it. On the
///   Mac `-open` needs it: with no such output, nothing plays (whatever output happens to be
///   picked may be someone's DAC).
/// `-AppleLanguages (ar)` sets the system language for the app, as for any app.
@MainActor
enum AppStart {
    /// The app's version ("0.26.1"), as the core and Settings show it.
    static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"
    }

    /// The folders' identifier: this build's bundle identifier. The debug builds' own
    /// (`dev.local.hifi.native`) keeps them away from the user's real library; a release build
    /// passes the Tauri app's (`app.bitspring.player` on the iPhone and the Mac App Store,
    /// `dev.local.hifi` from the website) to find the library it has now.
    static var foldersIdentifier: String {
        Bundle.main.bundleIdentifier ?? "dev.local.hifi.native"
    }

    enum Started {
        case ready(AppModel, RustBackend?)
        case failed(String)
    }

    /// Every value given after `name` on the command line (`-open a -open b`: a, b).
    static func arguments(named name: String) -> [String] {
        let all = CommandLine.arguments
        return all.indices.dropLast().filter { all[$0] == name }.map { all[$0 + 1] }
    }

    /// `-album <title>`: that album's page, once the library is in (found as "go to the album"
    /// finds a track's album by its name).
    static func openAlbum(_ model: AppModel) {
        guard let title = UserDefaults.standard.string(forKey: "album") else { return }
        model.library.show(LibraryGoto(kind: .album, path: "", artist: nil, album: title))
        model.tab = .library
    }

    /// `-playlist <name>`: that playlist open in the Library's playlists; with `-rules`, a smart
    /// one's rule editor open over it.
    static func openPlaylist(_ model: AppModel) {
        let defaults = UserDefaults.standard
        guard let name = defaults.string(forKey: "playlist") else { return }
        model.tab = .library
        model.library.view = .playlists
        Task {
            await model.playlists.refresh()
            guard let p = model.playlists.lists.first(where: { $0.name == name }) else { return }
            model.playlists.openId = p.id
            if defaults.bool(forKey: "rules") {
                // (The rules come with the playlist's page.)
                for _ in 0..<100 where model.playlists.detail?.id != p.id {
                    try? await Task.sleep(for: .milliseconds(50))
                }
                model.playlists.editSmart(defaultName: model.strings.t("sp.defaultName"))
            }
        }
    }

    /// `-tags <album title>`: the tag editor open for that album, once the library is in.
    static func openTagEditor(_ model: AppModel) {
        guard let title = UserDefaults.standard.string(forKey: "tags") else { return }
        Task {
            for _ in 0..<200 {
                if let album = model.library.albums.first(where: { $0.title == title }) {
                    model.editTags(model.library.tracks(of: album))
                    return
                }
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
    }

    static func start() -> Started {
        let defaults = UserDefaults.standard
        if let name = defaults.string(forKey: "demo") {
            let scene = DemoScene(rawValue: name.lowercased()) ?? .bitPerfect
            var settings: [String: JSONValue] = [:]
            if let tab = defaults.string(forKey: "tab") { settings["screen"] = .string(tab) }
            if let face = defaults.string(forKey: "face") {
                settings["npFace"] = .string(face == "signal" ? "signal" : "cover")
                settings["lyrics"] = .bool(face == "lyrics")
            }
            if let language = defaults.string(forKey: "language") { settings["language"] = .string(language) }
            if let view = defaults.string(forKey: "libview") { settings["lib.view"] = .string(view) }
            let model = AppModel.demo(scene, settings: settings, version: version)
            if let sheet = defaults.string(forKey: "sheet") { model.sheet = AppSheet(rawValue: sheet) }
            model.sheetScroll = defaults.string(forKey: "scrollTo")
            if let search = defaults.string(forKey: "search") { model.library.query = search }
            openAlbum(model)
            openPlaylist(model)
            openTagEditor(model)
            model.start()
            return .ready(model, nil)
        }
        let folders = CoreFolders.standard(bundleIdentifier: foldersIdentifier)
        do {
            // On the main actor, as Tauri's setup ran: the system's media controls hook up there.
            let backend = try RustBackend.start(folders: folders, version: version)
            let settings = UiSettings(file: folders.data.appending(path: UiSettings.fileName))
            let model = AppModel(backend: backend, settings: settings, dictionaries: Dictionaries.locate(), version: version)
            #if os(iOS)
            // A picked impulse response is the picker's copy, gone soon: kept in the core's folder.
            model.irFolder = folders.data.appending(path: "impulse-responses", directoryHint: .isDirectory)
            #endif
            // (A sheet to open at the start is not saved anywhere: harmless on the real core too.)
            if let sheet = defaults.string(forKey: "sheet") { model.sheet = AppSheet(rawValue: sheet) }
            model.sheetScroll = defaults.string(forKey: "scrollTo")
            let loaded = model.start()
            openAlbum(model)
            openPlaylist(model)
            openTagEditor(model)
            if let folder = defaults.string(forKey: "libraryFolder") {
                Task {
                    try? await model.library.refresh()
                    if model.library.status?.folders.contains(folder) != true { await model.library.addFolder(folder) }
                }
            }
            let opens = arguments(named: "-open")
            let output = defaults.string(forKey: "output")
            if !opens.isEmpty || output != nil {
                Task {
                    await loaded.value
                    if let output, !(await model.store.useOutput(named: output)) {
                        NSLog("BitSpring: -output %@: no such output; nothing opened", output)
                        return
                    }
                    #if os(macOS)
                    guard output != nil else {
                        NSLog("BitSpring: -open needs -output on the Mac; nothing opened")
                        return
                    }
                    #endif
                    if !opens.isEmpty { model.store.openPaths(opens, paused: defaults.bool(forKey: "paused")) }
                }
            }
            return .ready(model, backend)
        } catch {
            return .failed(String(describing: error))
        }
    }
}
