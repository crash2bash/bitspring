import BitSpringCore
import BitSpringModel
import CoreGraphics
import Foundation
import Observation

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

/// The sheets the header opens.
public enum AppSheet: String, Identifiable, Hashable, Sendable {
    case output, enhancers, settings

    public var id: String { rawValue }
}

/// What the app is, for as long as it runs: the core behind it, the UI settings, the player,
/// the translations, and where the screens are (the tab, an open sheet). Held above every
/// layout, so a window that changes size (the iPhone Duo folding, a Mac window dragged) keeps
/// the tab, the sheet and the player as they were.
@MainActor
@Observable
public final class AppModel {
    public let settings: UiSettings
    public let store: PlayerStore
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

    /// The iPhone's document picker is up ("Add files").
    public var importing = false

    /// The playing track's artwork, and the backdrop picture made from it.
    public private(set) var cover: CGImage?
    public private(set) var ambient: CGImage?
    @ObservationIgnored private var coverKey: String?

    @ObservationIgnored private var stringsCache: [String: Strings] = [:]

    public init(backend: any Backend, settings: UiSettings, dictionaries: Dictionaries, version: String, demo: DemoScene? = nil, platform: Platform = .current, systemTags: [String] = Locale.preferredLanguages) {
        self.settings = settings
        self.store = PlayerStore(api: PlayerApi(backend: backend), settings: settings, platform: platform)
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
        AppModel(
            backend: FakeBackend(scene: scene, platform: platform),
            settings: UiSettings(values: settings),
            dictionaries: Dictionaries.locate(),
            version: version,
            demo: scene,
            platform: platform
        )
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

    /// Start the player: its first state, and from then on the core's events. The task ends
    /// when the outputs and their processing are in: from then on a track can be played.
    @discardableResult
    public func start() -> Task<Void, Never> {
        store.load()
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
