import BitSpringCore
import BitSpringModel
import CoreGraphics
import Foundation
import Observation
import SwiftUI

/// The app's sections, the Tauri app's and Android's. `rawValue` is the web UI's `screen` value,
/// kept under `screen` in ui-settings.json.
public enum AppTab: String, CaseIterable, Hashable, Sendable {
    case player, library, eq, queue

    var labelKey: String { "tab.\(rawValue)" }

    var symbol: String {
        switch self {
        case .player: "play.circle"
        case .library: "square.grid.2x2"
        case .eq: "slider.vertical.3"
        case .queue: "music.note.list"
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

    /// The headphones the hint was taken up for ("Choose"): the Equalizer tab opens the
    /// headphone picker with them typed in, and lets go of this.
    var eqPick: String?

    /// The iPhone's document picker is up ("Add files"), for the queue or the library.
    public var importing = false
    public var importTarget = ImportTarget.queue

    /// The library has room for its lists and an album beside them (decided from the space the
    /// Library tab is given, see ``LibraryLayout``): an album opens beside the lists, not over them.
    var libraryWide = false

    /// The playing track's artwork, and the backdrop picture made from it.
    public private(set) var cover: CGImage?
    public private(set) var ambient: CGImage?
    @ObservationIgnored private var coverKey: String?

    @ObservationIgnored private var stringsCache: [String: Strings] = [:]

    public init(backend: any Backend, settings: UiSettings, dictionaries: Dictionaries, version: String, demo: DemoScene? = nil, platform: Platform = .current, systemTags: [String] = Locale.preferredLanguages) {
        self.settings = settings
        let api = PlayerApi(backend: backend)
        let store = PlayerStore(api: api, settings: settings, platform: platform)
        self.store = store
        let locale = UiLocale.resolve(settings.string("language", UiLocale.auto), systemTags: systemTags)
        library = LibraryStore(api: api, settings: settings, player: store, strings: Strings(locale: locale, dictionaries: dictionaries))
        eq = EqStore(api: api, player: store)
        settingsStore = SettingsStore(api: api, settings: settings, platform: platform)
        covers = CoverCache(api: api)
        self.dictionaries = dictionaries
        self.platform = platform
        self.demo = demo
        self.version = version
        self.systemTags = systemTags
        self.tab = AppTab(rawValue: settings.string("screen", AppTab.player.rawValue)) ?? .player
        if let fake = backend as? FakeBackend {
            store.adoptQueue(fake.sampleQueue, at: fake.startIndex)
        }
    }

    /// The app on the stand-in core, in `scene`, with settings in memory only (`-demo`, previews).
    public static func demo(_ scene: DemoScene, settings: [String: JSONValue] = [:], version: String = "0.0.0", platform: Platform = .current) -> AppModel {
        let model = AppModel(
            backend: FakeBackend(scene: scene, platform: platform),
            // The scene's processing, under what the caller gave.
            settings: UiSettings(values: settings.merging(scene.uiSettings(platform: platform)) { given, _ in given }),
            dictionaries: Dictionaries.locate(),
            version: version,
            demo: scene,
            platform: platform
        )
        // The remote as just switched on in Settings: its code shown large there.
        if scene == .remote { model.settingsStore.remoteFresh = true }
        model.prepareEqScene(scene)
        return model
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
        settingsStore.load()
        return store.load()
    }

    /// Show the playing track's album or artist in the library (the web UI's `goToLibrary`).
    public func goToLibrary(_ kind: LibraryGoto.Kind) {
        guard let now = store.now, !store.testing else { return }
        library.show(LibraryGoto(kind: kind, path: now.path, artist: now.artist, album: now.album))
        tab = .library
    }

    /// The library's navigation: the pages pushed over its lists, and (where there is no room
    /// beside them) the album open, last.
    var libraryPath: Binding<[LibraryRoute]> {
        Binding(
            get: { [self] in
                library.browse + (libraryWide ? [] : library.openAlbum.map { [LibraryRoute.album($0)] } ?? [])
            },
            set: { [self] routes in
                var rest = routes
                if !libraryWide {
                    if case .album(let id)? = rest.last {
                        library.openAlbum = id
                        rest.removeLast()
                    } else {
                        library.openAlbum = nil
                    }
                }
                library.browse = rest.filter { if case .album = $0 { false } else { true } }
            }
        )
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
        let made = await Task.detached(priority: .userInitiated) { () -> SendableImages in
            let image = CoverArt.image(from: cover)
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
