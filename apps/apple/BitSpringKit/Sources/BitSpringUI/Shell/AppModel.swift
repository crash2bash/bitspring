import BitSpringCore
import BitSpringModel
import CoreGraphics
import Foundation
import Observation
import SwiftUI

/// The app's sections, the Tauri app's and Android's. `rawValue` is the web UI's `screen` value,
/// kept under `screen` in ui-settings.json.
public enum AppTab: String, CaseIterable, Hashable, Sendable {
    case player, library, eq, queue, streaming, network

    /// (The Network section is every build's, the iPhone's too: beside the Library.)
    static let phoneTabs: [AppTab] = [.player, .library, .network, .eq, .queue]

    var labelKey: String { "tab.\(rawValue)" }

    var symbol: String {
        switch self {
        case .player: "play.circle"
        case .library: "square.grid.2x2"
        case .eq: "slider.vertical.3"
        case .queue: "music.note.list"
        case .streaming: "antenna.radiowaves.left.and.right"
        case .network: "server.rack"
        }
    }
}

/// The sheets the header opens, and the library's folders.
public enum AppSheet: String, Identifiable, Hashable, Sendable {
    case output, enhancers, settings, folders

    public var id: String { rawValue }
}

/// Where files picked in the document picker go: the queue (Add files in the player and the
/// queue), or only the library (Add files in the library, iPhone).
public enum ImportTarget: Sendable {
    case queue, library
}

/// What the app is, for as long as it runs: the core behind it, the UI settings, the player,
/// the library, the translations, and where the screens are (the tab, an open sheet, the
/// library's pages). Held above every layout, so a window that changes size (the iPhone Duo
/// folding, a Mac window dragged) keeps the tab, the sheet, the album open and the search as
/// they were.
@MainActor
@Observable
public final class AppModel {
    public let settings: UiSettings
    public let store: PlayerStore
    public let library: LibraryStore
    /// The Equalizer tab's editor, the headphone picker and the paste sheet.
    public let eq: EqStore
    /// The playlists: the list, the one open, the rule editor, the picker that adds to one.
    public let playlists: PlaylistStore
    public let streaming: StreamingStore
    /// The media servers and shared folders on the network (every build's).
    public let network: NetworkStore
    /// The playing track's lyrics, and those found this run.
    public let lyrics: LyricsStore
    /// The tag editor open (a sheet), with what has been typed in it.
    public var tagEditor: TagEditor?
    /// The quality check's and the rip check's findings, and the report open.
    public let checks: AlbumChecks
    /// The blind test, while one is open.
    public let abx: AbxStore
    /// A blind test asked for from a sheet: started once that sheet has gone (one sheet at a
    /// time).
    var pendingAbx: AbxRequest?

    /// A blind test of the playing track (the processing sheet's two keys): asked for once the
    /// sheet has gone.
    public func blindTest(_ kind: AbxRequest.Kind) {
        guard let now = store.now, !store.testing else { return }
        pendingAbx = AbxRequest(kind: kind, a: now.path, title: now.title)
        sheet = nil
    }

    /// Start the blind test asked for from a sheet that has now closed.
    func startPendingAbx() {
        guard let request = pendingAbx else { return }
        pendingAbx = nil
        abx.start(request)
    }
    /// The phone remote, a crash report waiting, updates, the online lyrics switch.
    public let settingsStore: SettingsStore
    /// The library's artwork, decoded at the sizes shown.
    public let covers: CoverCache
    public let dictionaries: Dictionaries
    public let platform: Platform
    /// The core is the stand-in (`-demo`), in this scene.
    public let demo: DemoScene?
    /// The app's version, as Settings shows it.
    public let version: String

    /// The system's languages for this app, its own per-app language first.
    public var systemTags: [String]

    public var tab: AppTab {
        didSet { settings.put("screen", tab.rawValue) }
    }

    public var sheet: AppSheet?
    /// The part of the sheet to start at (a launch argument, for screenshots): the sheet opens
    /// full height, scrolled to it.
    public var sheetScroll: String?

    /// Where a picked impulse response is copied to and kept (the iPhone, whose picked files
    /// last only as long as the picker's copy): the core's own folder. Nil: used where it is
    /// (the Mac, the stand-in).
    public var irFolder: URL?

    /// The core's data folder (``CoreFolders/data``), where the settings a backup holds are kept
    /// (Settings › Backup, ``SettingsBackup``). Nil: no backup to make (the stand-in, which keeps
    /// its settings in memory).
    public var dataFolder: URL?

    /// The headphones the hint was taken up for ("Choose"): the Equalizer tab opens the
    /// headphone picker with them typed in, and lets go of this.
    var eqPick: String?

    /// The iPhone's document picker is up ("Add files"), for the queue or the library.
    public var importing = false
    public var importTarget = ImportTarget.queue

    /// The library has room for its lists and an album beside them (decided from the space the
    /// Library tab is given, see ``LibraryLayout``): an album opens beside the lists, not over them.
    var libraryWide = false

    /// The width a tab's screen is given: the header leaves out what a narrow one has no room
    /// for (the web UI's header follows the window's width the same way).
    var tabWidth: CGFloat = 0

    /// The playing track's artwork, and the backdrop picture made from it.
    public private(set) var cover: CGImage?
    public private(set) var ambient: CGImage?
    @ObservationIgnored private var coverKey: String?

    @ObservationIgnored private var stringsCache: [String: Strings] = [:]
    @ObservationIgnored private let api: PlayerApi

    public init(backend: any Backend, settings: UiSettings, dictionaries: Dictionaries, version: String, demo: DemoScene? = nil, platform: Platform = .current, systemTags: [String] = Locale.preferredLanguages, resume: ResumeStore? = nil) {
        self.settings = settings
        let api = PlayerApi(backend: backend)
        // (The demo keeps nothing: no bookmarks either.)
        let store = PlayerStore(api: api, settings: settings, platform: platform, resume: resume, access: FileAccess(resume != nil ? .system : .none))
        self.store = store
        let locale = UiLocale.resolve(settings.string("language", UiLocale.auto), systemTags: systemTags)
        library = LibraryStore(api: api, settings: settings, player: store, strings: Strings(locale: locale, dictionaries: dictionaries))
        eq = EqStore(api: api, player: store)
        playlists = PlaylistStore(api: api, player: store)
        streaming = StreamingStore(api: api, settings: settings, player: store)
        // (The iPhone looks for shared folders through Bonjour: the core's own search needs the
        // multicast entitlement there. So does the Mac App Store build: its sandbox, without
        // network.server, lets the core bind no UDP socket. Not on the stand-in, which has its
        // own.)
        let findShares: (@Sendable () async -> [FoundShare])? = (platform == .iPhone || !LocalServing.allowed) && !(backend is FakeBackend)
            ? { @Sendable in await ShareFinder.find() }
            : nil
        network = NetworkStore(api: api, settings: settings, player: store, findShares: findShares, coreSearch: LocalServing.allowed || backend is FakeBackend)
        lyrics = LyricsStore(api: api)
        checks = AlbumChecks(api: api, library: library)
        abx = AbxStore(api: api, player: store)
        self.api = api
        settingsStore = SettingsStore(api: api, settings: settings, platform: platform)
        covers = CoverCache(api: api)
        self.dictionaries = dictionaries
        self.platform = platform
        self.demo = demo
        self.version = version
        self.systemTags = systemTags
        let savedTab = AppTab(rawValue: settings.string("screen", AppTab.player.rawValue)) ?? .player
        self.tab = savedTab == .streaming && platform != .mac ? .library : savedTab
        if let fake = backend as? FakeBackend {
            store.adoptQueue(fake.sampleQueue, at: fake.startIndex)
        }
    }

    /// The app on the stand-in core, in `scene`, with settings in memory only (`-demo`, previews).
    public static func demo(_ scene: DemoScene, settings: [String: JSONValue] = [:], version: String = "0.0.0", platform: Platform = .current) -> AppModel {
        let options = demoOptions(scene, platform: platform)
        let backend = FakeBackend(scene: scene, platform: platform, options: options)
        var own = scene.uiSettings(platform: platform)
        if options.content == .design, let dsp = designProcessing(upsampling: scene == .processed) { own["dspByDevice"] = dsp }
        // (The phone's design shows its shelf in the order the mock has it: the newest first.)
        if options.content == .design && platform == .iPhone && own["lib.albumSort"] == nil { own["lib.albumSort"] = .string("added") }
        let model = AppModel(
            backend: backend,
            // The scene's processing, under what the caller gave.
            settings: UiSettings(values: settings.merging(own) { given, _ in given }),
            dictionaries: Dictionaries.locate(),
            version: version,
            demo: scene,
            platform: platform
        )
        // The remote as just switched on in Settings: its code shown large there.
        if scene == .remote { model.settingsStore.remoteFresh = true }
        model.prepareEqScene(scene)
        model.prepareLibraryScene(scene, library: backend.library)
        model.prepareCheckScene(scene, library: backend.library)
        return model
    }

    /// The Mac design's processing on the Q7: nothing (its Enhancers say "off": not even the
    /// clipping protection for lossy files), or upsampling to 176.4 kHz through the linear-phase
    /// filter of 64k taps.
    private static func designProcessing(upsampling: Bool) -> JSONValue? {
        var dsp = DspSettings()
        dsp.headroom = false
        if upsampling {
            dsp.upsampleKhz = 192
            dsp.upsampleFilter = "linear"
            dsp.upsampleTaps = 65536
        }
        guard let data = try? JSONEncoder().encode(["usb:fiio-q7": DspEntry(name: "FiiO Q7", settings: dsp)]) else { return nil }
        return try? JSONDecoder().decode(JSONValue.self, from: data)
    }

    /// How the demo starts beyond its scene. The player's scenes play the content of the design
    /// mocks (design/mock/mac-player.html, iphone-signal.html), so the screens compare with them
    /// (`-demoContent native|web|design` says otherwise: `web` is the web UI's mock backend's
    /// album). Debug launch arguments for those screenshots:
    /// `-demoTitle <text>` (the track's title), `-demoPaused YES`, `-demoAt <seconds>`,
    /// `-demoFrozen YES` (the position stands while playing).
    static func demoOptions(_ scene: DemoScene, platform: Platform) -> DemoOptions {
        let d = UserDefaults.standard
        let mock: [DemoScene] = [.bitPerfect, .processed, .none, .error, .idleError]
        // (Both platforms' player scenes: the iPhone's mocks show the same album on the same DAC.)
        var options = DemoOptions(content: mock.contains(scene) ? .design : .native)
        if let content = d.string(forKey: "demoContent").flatMap(DemoContent.init(rawValue:)) { options.content = content }
        #if DEBUG
        options.title = d.string(forKey: "demoTitle")
        options.paused = d.bool(forKey: "demoPaused")
        options.position = d.object(forKey: "demoAt") == nil ? nil : d.double(forKey: "demoAt")
        options.frozen = d.bool(forKey: "demoFrozen")
        #endif
        return options
    }

    /// The UI language: the one picked in Settings (`language`), else the system's for this app.
    public var locale: UiLocale {
        UiLocale.resolve(settings.string("language", UiLocale.auto), systemTags: systemTags)
    }

    public var strings: Strings {
        let locale = locale
        if let done = stringsCache[locale.code] { return done }
        let made = Strings(locale: locale, dictionaries: dictionaries)
        stringsCache[locale.code] = made
        return made
    }

    /// Start the player and the library: their first state, and from then on the core's
    /// events. The task ends when the outputs and their processing are in: from then on a track
    /// can be played.
    @discardableResult
    public func start() -> Task<Void, Never> {
        library.load()
        playlists.load()
        settingsStore.load()
        if platform == .mac {
            let streamLoaded = streaming.load()
            Task {
                await streamLoaded.value
                if tab == .streaming && !streaming.available { tab = .library }
                if streaming.available, let demo { await prepareStreamingScene(demo) }
            }
        }
        if let demo, DemoScene.networkScenes.contains(demo) { Task { await prepareNetworkScene(demo) } }
        return store.load()
    }

    /// Show the playing track's album, artist or folder in the library (the web UI's
    /// `goToLibrary`; the folder: Android's).
    public func goToLibrary(_ kind: LibraryGoto.Kind) {
        guard let now = store.now, !store.testing else { return }
        library.show(LibraryGoto(kind: kind, path: now.path, artist: now.artist, album: now.album))
        tab = .library
    }

    /// The playing track's cover tapped (clicked on the Mac): back to where the queue was
    /// started, while the track still belongs to it (``coverPlace(_:trackPath:)``): its folder,
    /// the track list, its playlist; else its album.
    public func goToSource() {
        guard let now = store.now, !store.testing else { return }
        switch coverPlace(store.playedFrom, trackPath: now.path) {
        case .album:
            goToLibrary(.album)
        case .folder:
            goToLibrary(.folder)
        case .tracks:
            library.openAlbum = nil
            library.view = .tracks
            library.browse = []
            tab = .library
        case .playlist(let id):
            library.openAlbum = nil
            library.view = .playlists
            library.browse = []
            playlists.openId = id
            tab = .library
        }
    }

    /// The playing track is one of the library's: its folder can be shown.
    var nowInLibrary: Bool {
        store.now.map { library.track($0.path) != nil } ?? false
    }

    private func prepareStreamingScene(_ scene: DemoScene) async {
        switch scene {
        case .streamSearch, .streamAlbum, .streamTidal, .streamOffline:
            streaming.query = scene == .streamTidal || scene == .streamOffline ? "Ocean" : "Nordlys"
            await streaming.search().value
            if scene == .streamAlbum, let album = streaming.results?.albums.first {
                await streaming.openAlbum(album).value
            }
        case .streamPlaylist, .streamImport:
            await streaming.loadTab().value
            if let playlist = streaming.lists?.first {
                await streaming.openPlaylist(playlist).value
                if scene == .streamImport { await streaming.importPlaylist(playlist).value }
            }
        case .streamFind:
            playlists.openId = "pl1"
            await playlists.refresh()
            await playlists.findMissing(on: "qobuz").value
        case .signIn, .signInClosed, .signInSelf:
            streaming.signIn()
        default:
            break
        }
    }

    /// The Network scenes: the servers found, an album of the media server open, or the sign-in
    /// a computer asked for.
    private func prepareNetworkScene(_ scene: DemoScene) async {
        await network.open().value
        switch scene {
        case .netFolder:
            guard let server = network.servers.first(where: { !$0.isShare && $0.online }) else { return }
            network.open(server)
            for (depth, title) in ["Music", "Albums", "Nordlys"].enumerated() {
                for _ in 0..<100 where network.entries(depth: depth) == nil { try? await Task.sleep(for: .milliseconds(30)) }
                guard let folder = network.entries?.first(where: { $0.isFolder && $0.title == title }) else { return }
                network.open(folder: folder)
            }
        case .netLogin:
            if let studio = network.servers.first(where: { $0.isShare && !$0.saved }) { network.open(studio) }
        default:
            break
        }
    }

    /// The Streaming tab tapped again scrolls back to the top after closing any detail page.
    var streamingHome = 0

    /// The Network tab tapped again: back to its servers, then up to the top of their list.
    var networkHome = 0

    /// The Library's tab tapped again with nothing open over or beside its lists: they scroll
    /// up to their top.
    var libraryHome = 0

    /// A tap on the tab already open (the web UI's `tabAgain`): the Library goes back to its
    /// start, one step at a time: out of the pages pushed over its lists (an artist's, the album
    /// where there is no room beside them), then out of the album open beside them, then up to
    /// its top. The other tabs have no start of their own (the web UI's neither).
    func tabAgain(_ again: AppTab) {
        if again == .streaming {
            if streaming.open != nil { streaming.back() } else { streamingHome += 1 }
            return
        }
        if again == .network {
            if network.place != nil { network.close() } else { networkHome += 1 }
            return
        }
        guard again == .library else { return }
        if !libraryPath.wrappedValue.isEmpty {
            libraryPath.wrappedValue = []
        } else if libraryWide, library.view != .playlists, library.openAlbum != nil {
            library.openAlbum = nil
        } else if libraryWide, library.view == .playlists, playlists.openId != nil {
            playlists.openId = nil
        } else if library.view == .folders, library.folder != nil, library.shownFolder.map({ $0 !== library.folderTree?.start }) ?? false {
            // (Back where the section starts, as on Android.)
            library.foldersHome()
        } else {
            libraryHome += 1
        }
    }

    /// The library's navigation: the pages pushed over its lists, and (where there is no room
    /// beside them) the album or the playlist open, last.
    var libraryPath: Binding<[LibraryRoute]> {
        Binding(
            get: { [self] in
                library.browse + (libraryWide ? [] : openRoute.map { [$0] } ?? [])
            },
            set: { [self] routes in
                var rest = routes
                if !libraryWide {
                    switch rest.last {
                    case .album(let id)?:
                        library.openAlbum = id
                        rest.removeLast()
                    case .playlist(let id)?:
                        playlists.openId = id
                        rest.removeLast()
                    default:
                        if library.view == .playlists { playlists.openId = nil } else { library.openAlbum = nil }
                    }
                }
                library.browse = rest.filter {
                    switch $0 {
                    case .album, .playlist: false
                    default: true
                    }
                }
            }
        )
    }

    /// The Network section's pages (the iPhone's): the server's top and each folder walked into,
    /// pushed over the list of servers; going back pops them.
    var networkPath: Binding<[NetRoute]> {
        Binding(
            get: { [self] in
                guard let place = network.place else { return [] }
                return place.steps.indices.map { NetRoute(server: place.server.id, depth: $0) }
            },
            set: { [self] routes in
                guard let place = network.place else { return }
                if routes.isEmpty {
                    network.close()
                } else if routes.count < place.steps.count {
                    network.go(to: routes.count - 1)
                }
            }
        )
    }

    /// What the library has open beside its lists (or over them): in the playlists' section the
    /// playlist, elsewhere the album.
    var openRoute: LibraryRoute? {
        if library.view == .playlists { return playlists.openId.map(LibraryRoute.playlist) }
        return library.openAlbum.map(LibraryRoute.album)
    }

    // MARK: Playlists

    /// A queue entry as a playlist line: its name as the queue shows it (the core fills in the
    /// rest from the library), +page.svelte's `queueEntries`.
    func queueEntry(_ path: String) -> PlaylistEntry {
        PlaylistEntry(uri: path, title: store.label(of: path))
    }

    /// The whole queue into a playlist (the picker: an existing one, or a new one).
    func saveQueue() {
        let entries = store.queue.map(queueEntry)
        playlists.pick(entries, title: strings.t("pl.saveQueue"), subtitle: strings.tn("lib.nTracks", Double(entries.count)))
    }

    /// The playlists', lyrics' and tag editor's scenes: what is open at the start.
    private func prepareLibraryScene(_ scene: DemoScene, library all: FakeLibrary) {
        let late = all.albums.first { $0.title == "Late Night Sessions" }
        let tracksOf = { (a: Album) in a.tracks.map { all.tracks[$0] } }
        switch scene {
        case .playlists:
            playlists.openId = "pl1"
        case .smartEdit:
            playlists.openId = "pl2"
            playlists.smartEdit = SmartDraft(id: "pl2", name: "Hi-res jazz", rules: SmartRules(
                matchAll: true,
                rules: [SmartRule(field: "genre", op: "contains", value: "jazz"), SmartRule(field: "hiRes", op: "isTrue"), SmartRule(field: "year", op: "greater", value: "2010")],
                sort: "added", limit: 50
            ))
        case .pick:
            if let late {
                library.openAlbum = late.id
                let t = tracksOf(late)[2]
                playlists.pick([PlaylistEntry(track: t)], title: t.title, subtitle: t.artist)
            }
        case .tags:
            if let late {
                library.openAlbum = late.id
                editTags(tracksOf(late))
            }
        case .tagsOne:
            if let late {
                library.openAlbum = late.id
                editTags([tracksOf(late)[0]])
            }
        default:
            break
        }
    }

    /// The quality, rip and blind test scenes: the album open, a report shown, a check or a
    /// test started (and a test answered through).
    private func prepareCheckScene(_ scene: DemoScene, library all: FakeLibrary) {
        func open(_ title: String) -> Album? {
            guard let a = all.albums.first(where: { $0.title == title || $0.artist == title }) else { return nil }
            library.openAlbum = a.id
            return a
        }
        func show(_ title: String, track n: Int) {
            guard let a = open(title) else { return }
            let t = all.tracks[a.tracks[n]]
            // Once the library is in: the album's tracks are what the reports are looked up by.
            whenLoaded {
                Task {
                    await self.checks.loadCached(a)
                    self.checks.shown = t
                }
            }
        }
        switch scene {
        case .quality: _ = open("Polar Night Suite")
        case .qualityGenuine: show("Small Hours", track: 3)
        case .qualityUpsampled: show("Polar Night Suite", track: 0)
        case .qualityLossy: show("Late Night Sessions", track: 1)
        case .qualityUnclear: show("Зимние песни", track: 0)
        case .checking:
            if let a = open("Small Hours") { whenLoaded { self.checks.checkQuality(a) } }
        case .rip: _ = open("Late Night Sessions")
        case .ripVerified: _ = open("ليالي القاهرة")
        case .ripUnknown: _ = open("The Long Corridors")
        case .ripAsk:
            checks.ripAsking = open("The Long Corridors")?.id
        case .ripping, .ripOffline:
            if let a = open("The Long Corridors") { whenLoaded { self.checks.checkRip(a) } }
        case .abx, .abxFilters, .abxResult, .abxPreparing, .abxSame, .abxFiles:
            // (The track the scene plays: the player hasn't asked the stand-in for it yet.)
            guard store.queue.indices.contains(store.index) else { return }
            let path = store.queue[store.index]
            let title = all.tracks.first { $0.path == path }?.title ?? store.label(of: path)
            let request: AbxRequest = switch scene {
            case .abxFilters: AbxRequest(kind: .filters, a: path, title: title)
            case .abxFiles:
                AbxRequest(kind: .files, a: path, b: "/Users/listener/Music/CD rips/02 II. Adagio.flac", title: title, aName: "02 II. Adagio.flac (FLAC 24/96)", bName: "02 II. Adagio.flac")
            default: AbxRequest(kind: .processing, a: path, title: title)
            }
            abx.start(request)
            let answers = scene == .abxResult ? 16 : scene == .abxFilters ? 4 : 0
            let listen: AbxWhich = scene == .abxFilters ? .x : .a
            Task {
                for _ in 0..<100 where !abx.view.ready { try? await Task.sleep(for: .milliseconds(50)) }
                if listen != .a { abx.listen(listen) }
                for i in 0..<answers {
                    for _ in 0..<40 where abx.view.busy { try? await Task.sleep(for: .milliseconds(25)) }
                    abx.answer(isA: i % 3 != 1)
                }
            }
        default:
            break
        }
    }

    /// `act` once the library's lists are in.
    private func whenLoaded(_ act: @escaping @MainActor () -> Void) {
        Task {
            for _ in 0..<200 where library.albums.isEmpty { try? await Task.sleep(for: .milliseconds(50)) }
            act()
        }
    }

    // MARK: Tags

    /// The tag editor for `tracks` (an album's, or one track): what it writes, the library then
    /// shows (following an open album to its new id), the player too, and lyrics are looked up
    /// again.
    public func editTags(_ tracks: [LibTrack]) {
        guard !tracks.isEmpty else { return }
        tagEditor = TagEditor(tracks: tracks, api: api) { [weak self] edits in
            guard let self else { return }
            if let first = edits.first?.0, library.openAlbum != nil { library.followPath = first }
            store.followTags(edits)
            lyrics.forget(edits.map(\.0))
            library.turn()
        }
    }

    /// Show `cover` (the playing track's): decoded, and its backdrop made, off the main actor.
    func showCover(_ cover: String?) async {
        guard cover != coverKey else { return }
        coverKey = cover
        guard let cover else {
            self.cover = nil
            ambient = nil
            return
        }
        let remote = URL(string: cover).flatMap { $0.scheme?.lowercased() == "https" ? $0 : nil }
        let serviceCover: CGImage?
        if let remote {
            serviceCover = await covers.loadRemote(remote, pixels: 1024)
        } else {
            serviceCover = nil
        }
        let made = await Task.detached(priority: .userInitiated) { () -> SendableImages in
            let image = remote == nil ? CoverArt.image(from: cover) : serviceCover
            return SendableImages(cover: image, ambient: image.flatMap(Ambient.picture))
        }.value
        // (Another track may have come meanwhile: its own call shows its own.)
        guard coverKey == cover else { return }
        self.cover = made.cover
        ambient = made.ambient
    }
}

/// Two images handed from the decoding task to the main actor (CGImage is immutable).
private struct SendableImages: @unchecked Sendable {
    let cover: CGImage?
    let ambient: CGImage?
}

/// A page of the Network section (the iPhone's stack): the step at `depth` of the way into
/// `server`.
struct NetRoute: Hashable {
    let server: String
    let depth: Int
}
