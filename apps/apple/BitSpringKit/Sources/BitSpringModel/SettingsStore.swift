import BitSpringCore
import Foundation
import Observation

/// What Settings and the notices know besides playback (which ``PlayerStore`` keeps): the phone
/// remote (remote.svelte.ts), the crash report of an earlier run (CrashNotice.svelte), updates
/// (updates.svelte.ts) and the online lyrics switch (lyricsPrefs.svelte.ts). Settings kept under
/// the web UI's keys.
@MainActor
@Observable
public final class SettingsStore {
    public let options: EnhancerOptions

    // MARK: The phone remote (computers only: a phone is the remote)

    /// On or off, and where a phone finds it; nil until the core has said (or on a phone).
    public private(set) var remote: RemoteStatus?
    /// Switched on a moment ago, in Settings: the code is shown large there, to scan now.
    public var remoteFresh = false

    // MARK: Crash reports

    /// The reports of earlier runs, kept on this device (nil: none, or dealt with).
    public private(set) var crashReport: String?

    // MARK: Updates

    /// What the core says about updates. Every native Apple build answers `enabled: false`
    /// (the App Store does the updating): nothing about updates shows then.
    public private(set) var updates: UpdateCheck?

    @ObservationIgnored private let api: PlayerApi
    @ObservationIgnored private let settings: UiSettings

    public init(api: PlayerApi, settings: UiSettings, platform: Platform = .current, serves: Bool = LocalServing.allowed) {
        self.api = api
        self.settings = settings
        self.options = EnhancerOptions(platform: platform, serves: serves)
    }

    /// What the page asks once, at its start: the remote, a crash report, the updates.
    @discardableResult
    public func load() -> Task<Void, Never> {
        Task {
            async let remote: Void = loadRemote()
            async let crash = try? api.crashReport()
            async let updates = try? api.updateCheck()
            crashReport = (await crash) ?? nil
            self.updates = await updates
            await remote
        }
    }

    // MARK: Lyrics

    /// Lyrics a track doesn't carry may be asked of LRCLIB (`lyricsOnline`): off until switched on.
    public var lyricsOnline: Bool {
        get { settings.bool("lyricsOnline", false) }
        set { settings.put("lyricsOnline", newValue) }
    }

    // MARK: The remote

    public func loadRemote() async {
        guard options.hasRemote else { return }
        // (No answer: the remote stays hidden.)
        if let status = try? await api.remoteStatus() { remote = status }
    }

    /// On or off; switched on, its code shows large in Settings.
    @discardableResult
    public func setRemote(_ on: Bool) -> Task<Void, Never> {
        Task {
            guard let status = try? await api.remoteEnable(on) else { return }
            remote = status
            remoteFresh = on && status.url != nil
        }
    }

    /// A new address: phones that have the old one lose access.
    @discardableResult
    public func newRemoteAddress() -> Task<Void, Never> {
        Task {
            if let status = try? await api.remoteNewAddress() { remote = status }
        }
    }

    /// The remote's address while it is on and reachable: what the header's phone button shows.
    public var remoteAddress: (url: String, qr: QrCode?)? {
        guard let r = remote, r.enabled, let url = r.url else { return nil }
        return (url, r.qr.flatMap { QrCode(svg: $0) })
    }

    // MARK: Crash reports

    /// The user has dealt with the reports (sent them or not): forget them.
    public func dismissCrash() {
        crashReport = nil
        let api = api
        Task { try? await api.crashDismiss() }
    }

    /// Updates are offered by this build (never on Apple's: see ``updates``).
    public var updatesEnabled: Bool { updates?.enabled == true }
}
