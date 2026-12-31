import BitSpringCore
import BitSpringModel
import BitSpringUI
import Foundation
import os
#if os(macOS)
import AppKit
#endif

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
///   code of UiLocale.all), `-libview <albums|artists|tracks|genres|folders>`, `-libfolder
///   <path>` (the folder open in Folders), `-search <text>`,
///   `-ratings YES` (Settings › Star ratings on).
/// - `-sheet <output|enhancers|settings|sleep>`: a sheet open at the start (also on the real core);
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
/// - `-restoreAfter <pid>` (the Mac, passed by the app itself when it starts again to restore
///   a settings backup): the backup is put in place once that process has quit.
/// Debug builds, for checks on the real core (they log what they did as "BitSpring check:"):
/// - `-checkAlbum <title>`: that album's page open and its quality checked (the command only:
///   nothing is played); `-report <track title>` then opens that track's report.
/// - `-ripAlbum <title>`: that album's rip check, if the web UI would offer it (one lookup).
/// - `-abx <processing|filters>`: the blind test of what plays, as the processing sheet starts
///   it (`-abx files -abxA <path> -abxB <path>`: two files, nothing playing first;
///   `-abxVia enhancers`: from the processing sheet, by its key's own action); `-abxForce YES` lets the keys work on two identical sides (digital silence);
///   `-abxTrials <n>`, `-abxAnswers <n>` (answered A, B, A, …), then `-abxEnd <close|tab|stay>`
///   after `-abxEndAfter <seconds>` (default 2): closed, the tab switched (the test stays), or
///   left open; the player's state is logged before the test, after it and at the end.
/// - `-importWebSettingsFrom <folder>`: at a first start (no ui-settings.json yet), the web UI's
///   settings taken over from that WebKit store, as a release build takes them from the Tauri
///   app's (see ``importWebSettings(into:)``).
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

    /// The web UI's settings from the Tauri app's web view, once: at the first start, while
    /// there is no `ui-settings.json` (see ``WebSettingsImport``). A release build looks where
    /// the Tauri app with the same identifier kept them; a debug build (its own identifier, no
    /// Tauri app before it) has nothing to import and does nothing, unless it is given a store to
    /// import with `-importWebSettingsFrom <folder>` (a WebKit `WebsiteData` folder, or its
    /// `Default`), for checks.
    static func importWebSettings(into file: URL) {
        #if DEBUG
        guard let from = UserDefaults.standard.string(forKey: "importWebSettingsFrom") else { return }
        let folders = [URL(filePath: from, directoryHint: .isDirectory)]
        #else
        let folders = WebSettingsImport.websiteDataFolders(home: CoreFolders.homeFolder(), identifier: foldersIdentifier)
        #endif
        switch WebSettingsImport.runOnce(settings: file, folders: folders) {
        case .notNeeded:
            break
        case .nothing:
            NSLog("BitSpring: no settings of the web UI to take over (looked in %@)", folders.map(\.path).joined(separator: ", "))
        case .imported(let keys, let dropped, let from):
            NSLog("BitSpring: the web UI's settings taken over from %@: %@%@", from, keys.joined(separator: " "), dropped.isEmpty ? "" : "; left out: " + dropped.joined(separator: " "))
        case .failed(let why):
            NSLog("BitSpring: the web UI's settings could not be taken over, starting with the defaults: %@", why)
        }
    }

    /// The backup the user chose to restore (``SettingsBackup/stage(dataDir:text:)``), put in
    /// place. On the Mac the app that staged it started this one and is quitting: its last
    /// writes (the settings, the place in the queue) land first, and the restore after them, not
    /// under them. It is waited for by its pid (`-restoreAfter <pid>`, which it passes), and by
    /// any other copy of this app still running, in case the argument didn't come through.
    ///
    /// Still running after 20 s (a slow quit, or another copy the user has open): this start
    /// ends here, the backup left staged and the other copy brought forward. It would write its
    /// own settings and library over the restored ones, and two cores must not share one data
    /// folder; the next start, once the other copy has quit, puts the backup in place.
    static func restoreBackup(into data: URL) {
        guard FileManager.default.fileExists(atPath: data.appending(path: SettingsBackup.staged).path) else { return }
        #if os(macOS)
        let me = getpid()
        let after = pid_t(UserDefaults.standard.integer(forKey: "restoreAfter"))
        let start = Date()
        func running() -> Bool {
            // (A sandboxed app may not signal another: "not permitted" says it is still there.)
            if after > 0 && after != me && (kill(after, 0) == 0 || errno == EPERM) { return true }
            guard let id = Bundle.main.bundleIdentifier else { return false }
            return NSRunningApplication.runningApplications(withBundleIdentifier: id).contains { $0.processIdentifier != me && !$0.isTerminated }
        }
        while running(), Date().timeIntervalSince(start) < 20 {
            usleep(100_000)
        }
        if running() {
            NSLog("BitSpring: another copy is still running: the settings backup waits for the next start")
            if let id = Bundle.main.bundleIdentifier {
                NSRunningApplication.runningApplications(withBundleIdentifier: id).first { $0.processIdentifier != me }?.activate()
            }
            exit(0)
        }
        #endif
        do {
            if try SettingsBackup.applyStaged(dataDir: data, folders: .current) {
                NSLog("BitSpring: settings restored from a backup")
            }
        } catch {
            NSLog("BitSpring: settings backup not restored: %@", String(describing: error))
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
            if let folder = defaults.string(forKey: "libfolder") { settings["lib.folder"] = .string(folder) }
            if let sort = defaults.string(forKey: "libsort") { settings["lib.albumSort"] = .string(sort) }
            if defaults.object(forKey: "ratings") != nil { settings["ratings"] = .bool(defaults.bool(forKey: "ratings")) }
            if let layout = defaults.string(forKey: "layout") { settings["macLayout"] = .string(layout) }
            let model = AppModel.demo(scene, settings: settings, version: version)
            if let sheet = defaults.string(forKey: "sheet") { model.sheet = AppSheet(rawValue: sheet) }
            model.sheetScroll = defaults.string(forKey: "scrollTo")
            if let search = defaults.string(forKey: "search") { model.library.query = search }
            openAlbum(model)
            openPlaylist(model)
            openTagEditor(model)
            model.start()
            #if DEBUG
            DebugChecks.run(model, loaded: Task {})
            #endif
            return .ready(model, nil)
        }
        let folders = CoreFolders.standard(bundleIdentifier: foldersIdentifier)
        // A settings backup being restored (Settings › Backup): in place before the core and
        // the screens read anything (and before the web UI's settings are looked for: a
        // restored ui-settings.json is the app's own).
        restoreBackup(into: folders.data)
        let settingsFile = folders.data.appending(path: UiSettings.fileName)
        importWebSettings(into: settingsFile)
        do {
            // On the main actor, as Tauri's setup ran: the system's media controls hook up there.
            let backend = try RustBackend.start(folders: folders, version: version)
            let settings = UiSettings(file: settingsFile)
            // Where listening stopped, beside the settings: the next start comes back to it.
            let resume = ResumeStore(dir: folders.data)
            let model = AppModel(backend: backend, settings: settings, dictionaries: Dictionaries.locate(), version: version, resume: resume)
            model.dataFolder = folders.data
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
            #if DEBUG
            DebugChecks.run(model, loaded: loaded)
            #endif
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

#if DEBUG
/// The debug launch arguments' checks (see ``AppStart``): driven through the stores, as a
/// listener's taps would, with what happened written to the log.
@MainActor
enum DebugChecks {
    static func log(_ text: String) {
        NSLog("BitSpring check: %@", text)
    }

    /// The player in a line: what plays, where, paused or not; whether a test has it.
    static func player(_ model: AppModel) -> String {
        let s = model.store
        let name = s.now.map { URL(filePath: $0.path).lastPathComponent } ?? "nothing"
        return "now=\(name) index=\(s.index) active=\(s.status.active) paused=\(s.status.paused) position=\(String(format: "%.1f", s.position())) inTest=\(s.inBlindTest) tab=\(model.tab.rawValue)"
    }

    static func test(_ model: AppModel) -> String {
        let v = model.abx.view
        let result = v.result.map { "result=\($0.correct)/\($0.total) p=\($0.p)" } ?? "result=none"
        return "open=\(model.abx.request != nil) prepared=\(v.prepared != nil) identical=\(v.prepared?.identical ?? false) ready=\(v.ready) done=\(v.done)/\(v.total) listening=\(v.listening.rawValue) paused=\(v.paused) error=\(v.error?.code ?? "none") \(result)"
    }

    static func run(_ model: AppModel, loaded: Task<Void, Never>) {
        let d = UserDefaults.standard
        if let title = d.string(forKey: "checkAlbum") {
            Task { await checkAlbum(model, title: title, report: d.string(forKey: "report")) }
        }
        if let title = d.string(forKey: "ripAlbum") {
            Task { await ripAlbum(model, title: title) }
        }
        if let kind = d.string(forKey: "abx").flatMap(AbxRequest.Kind.init(rawValue:)) {
            Task { await blindTest(model, kind: kind, loaded: loaded) }
        }
        if let title = d.string(forKey: "libraryReturn") {
            Task { await libraryReturn(model, title: title) }
        }
        let every = d.double(forKey: "cycleTabs")
        if every > 0 {
            Task { await cycleTabs(model, every: every) }
        }
    }

    /// The header's tabs taken in turn, one every `every` seconds, for as long as the app runs:
    /// a tab change to profile in Instruments over and over (each change is a "tab" point in
    /// Points of Interest, named after the tab it goes to). The tabs are the ones on screen at
    /// each step (the Mac's header gains Streaming once the service answers; the iPhone's bar
    /// has Queue instead), and each step goes to the one after the tab showing, so every point
    /// is a change.
    private static func cycleTabs(_ model: AppModel, every: Double) async {
        let signposter = OSSignposter(subsystem: "dev.local.hifi.native", category: .pointsOfInterest)
        try? await Task.sleep(for: .seconds(3))
        while true {
            #if os(macOS)
            let tabs: [AppTab] = model.streaming.available ? [.player, .library, .streaming, .eq] : [.player, .library, .eq]
            #else
            let tabs: [AppTab] = [.player, .library, .eq, .queue]
            #endif
            let tab = tabs[((tabs.firstIndex(of: model.tab) ?? -1) + 1) % tabs.count]
            signposter.emitEvent("tab", "\(tab.rawValue, privacy: .public)")
            model.tab = tab
            try? await Task.sleep(for: .seconds(every))
        }
    }

    /// The album grid's place, through another section and back, then an album's page opened
    /// over it and closed: the grid is to show the same albums at each step (the log says which
    /// album it has at its top; `-snapshot` shows it on the Mac).
    private static func libraryReturn(_ model: AppModel, title: String) async {
        let library = model.library
        for _ in 0..<400 where !library.shelf.contains(where: { $0.title == title }) {
            try? await Task.sleep(for: .milliseconds(100))
        }
        guard let album = library.shelf.first(where: { $0.title == title }) else { return log("libraryReturn: no album \(title)") }
        let key = ListPlace.of(LibView.albums)
        func top() -> String { library.places[key].flatMap { id in library.album(id)?.title } ?? "the top" }
        model.tab = .library
        library.view = .artists
        try? await Task.sleep(for: .seconds(1))
        // Where the grid was left: built again, it opens there.
        library.places[key] = album.id
        library.view = .albums
        try? await Task.sleep(for: .seconds(4))
        log("libraryReturn: back in the albums, at \(top())")
        library.openAlbum = album.id
        try? await Task.sleep(for: .seconds(4))
        log("libraryReturn: \(title) open, the grid under it at \(top())")
        library.openAlbum = nil
        try? await Task.sleep(for: .seconds(4))
        log("libraryReturn: closed, the grid at \(top())")
    }

    private static func checkAlbum(_ model: AppModel, title: String, report: String?) async {
        for _ in 0..<400 {
            if model.library.albums.contains(where: { $0.title == title }) { break }
            try? await Task.sleep(for: .milliseconds(100))
        }
        guard let album = model.library.albums.first(where: { $0.title == title }) else { return log("no album \(title)") }
        model.tab = .library
        if model.library.view == .playlists { model.library.view = .albums }
        model.library.openAlbum = album.id
        await model.checks.loadCached(album)
        await model.checks.checkQuality(album).value
        for t in model.library.tracks(of: album) {
            let r = model.checks.quality[t.path]
            let d = model.library.dynamics[t.path]
            log("quality \(t.title): \(r?.verdict.kind ?? "none") cutoff=\(r?.cutoffHz.map { String($0) } ?? "-") wall=\(r?.wall ?? false) dr=\(d?.dr.map { String(format: "%.1f", $0) } ?? "-")")
        }
        if let e = model.checks.qualityError { log("quality error \(e.title): \(e.error.code) \(e.error.message ?? "")") }
        log("album dynamics: \(model.library.albumDynamics[album.id].map { "dr=\($0.dr ?? -1) lra=\($0.lra ?? -1)" } ?? "none")")
        if let name = report, let t = model.library.tracks(of: album).first(where: { $0.title == name }) {
            model.checks.shown = t
        }
    }

    /// The rip check of an album, as "Verify the rip" and its yes do it: only for an album the
    /// web UI would offer it for (one that looks like a CD rip); one lookup at most.
    private static func ripAlbum(_ model: AppModel, title: String) async {
        for _ in 0..<400 where !model.library.albums.contains(where: { $0.title == title }) {
            try? await Task.sleep(for: .milliseconds(100))
        }
        guard let album = model.library.albums.first(where: { $0.title == title }) else { return log("no album \(title)") }
        model.tab = .library
        model.library.openAlbum = album.id
        await model.checks.loadCached(album)
        let tracks = model.library.tracks(of: album)
        let offered = ripOffer(fit: ripFit(tracks), model.checks.rips[album.id])
        log("rip: fit=\(ripFit(tracks)) cached=\(model.checks.rips[album.id].map { "\($0.kind) \($0.status ?? $0.why ?? "")" } ?? "none") offered=\(offered)")
        guard offered else { return }
        model.checks.ripAsking = album.id
        try? await Task.sleep(for: .seconds(2))
        await model.checks.checkRip(album).value
        let r = model.checks.rips[album.id]
        log("rip: \(r.map { "\($0.kind) status=\($0.status ?? "-") why=\($0.why ?? "-") known=\($0.known)" } ?? "none") error=\(model.checks.ripError.map { "\($0.error.code) \($0.error.detail ?? $0.error.message ?? "")" } ?? "none")")
    }

    private static func blindTest(_ model: AppModel, kind: AbxRequest.Kind, loaded: Task<Void, Never>) async {
        let d = UserDefaults.standard
        await loaded.value
        // Two files (`-abxA`, `-abxB`): the quality report's test against another file, with
        // nothing playing first (two identical files of silence: the core plays nothing).
        if kind == .files, let a = d.string(forKey: "abxA"), let b = d.string(forKey: "abxB") {
            let name = { (p: String) in URL(filePath: p).lastPathComponent }
            model.abx.forceReady = d.bool(forKey: "abxForce")
            model.abx.start(AbxRequest(kind: .files, a: a, b: b, title: name(a), aName: name(a), bName: name(b)))
            for _ in 0..<600 where model.abx.view.prepared == nil && model.abx.view.error == nil {
                try? await Task.sleep(for: .milliseconds(100))
            }
            log("prepared: \(test(model)) | \(player(model))")
            return
        }
        for _ in 0..<300 {
            if model.store.now != nil && model.store.status.active { break }
            try? await Task.sleep(for: .milliseconds(100))
        }
        try? await Task.sleep(for: .seconds(2))
        guard let now = model.store.now else { return log("abx: nothing plays") }
        log("before: \(player(model))")
        model.abx.forceReady = d.bool(forKey: "abxForce")
        if d.string(forKey: "abxVia") == "enhancers" {
            // As the processing sheet's key does it: the sheet open, the key's own action.
            model.sheet = .enhancers
            try? await Task.sleep(for: .seconds(2))
            model.blindTest(kind)
            for _ in 0..<50 where model.abx.request == nil { try? await Task.sleep(for: .milliseconds(100)) }
            log("from the processing sheet: sheet=\(model.sheet?.rawValue ?? "none") \(test(model))")
        } else {
            model.abx.start(AbxRequest(kind: kind, a: now.path, title: now.title))
        }
        for _ in 0..<600 where model.abx.view.prepared == nil && model.abx.view.error == nil {
            try? await Task.sleep(for: .milliseconds(100))
        }
        log("prepared: \(test(model)) | \(player(model))")
        if d.integer(forKey: "abxTrials") > 0 {
            model.abx.setTrials(d.integer(forKey: "abxTrials"))
            try? await Task.sleep(for: .milliseconds(500))
        }
        for which in [AbxWhich.x, .b, .a] {
            model.abx.listen(which)
            try? await Task.sleep(for: .milliseconds(600))
        }
        for i in 0..<d.integer(forKey: "abxAnswers") {
            for _ in 0..<100 where model.abx.view.busy { try? await Task.sleep(for: .milliseconds(20)) }
            model.abx.answer(isA: i % 2 == 0)
            try? await Task.sleep(for: .milliseconds(150))
        }
        try? await Task.sleep(for: .milliseconds(500))
        log("answered: \(test(model)) | \(player(model))")
        let after = d.object(forKey: "abxEndAfter") == nil ? 2.0 : d.double(forKey: "abxEndAfter")
        try? await Task.sleep(for: .seconds(after))
        log("before the end: \(test(model)) | \(player(model))")
        switch d.string(forKey: "abxEnd") ?? "stay" {
        case "close":
            await model.abx.close().value
        case "tab":
            model.tab = model.tab == .library ? .eq : .library
            try? await Task.sleep(for: .seconds(1))
            log("tab switched: \(test(model)) | \(player(model))")
            await model.abx.close().value
        default:
            return
        }
        try? await Task.sleep(for: .seconds(2))
        log("after: \(test(model)) | \(player(model))")
    }
}
#endif
