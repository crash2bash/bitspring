import BitSpringCore
import Foundation
import Observation

/// The Streaming section's sections (Streaming.svelte's `Tab`), kept under `stream.tab`.
public enum StreamTab: String, CaseIterable, Sendable {
    case search, favorites, playlists

    /// Its name (`stream.*`).
    public var labelKey: String { "stream.\(rawValue)" }
}

/// A page over the lists: a service's album or playlist with its tracks.
public enum StreamPage: Sendable, Hashable {
    case album(SAlbum, [STrack])
    case playlist(SPlaylist, [STrack])

    public var tracks: [STrack] {
        switch self {
        case .album(_, let t), .playlist(_, let t): t
        }
    }
}

/// Qobuz and TIDAL (Streaming.svelte and +page.svelte's part of it; Android's StreamingState):
/// whether the build has them and who is signed in, the service and section picked (kept under
/// `stream.service` and `stream.tab`, as the web UI keeps them), the search and its results,
/// the favourite albums, the playlists, an album or a playlist open, the sign-in with its page,
/// the stream quality, importing a playlist into the app's own, and what the last command said.
///
/// The screens show any of it only once the core has said the build has the services
/// (``available``): the Mac build from the website. Every other build's core answers that it
/// hasn't (stream_off.rs), and the section never appears.
@MainActor
@Observable
public final class StreamingStore {
    /// Nil until the core has answered.
    public private(set) var status: StreamingStatus?
    public private(set) var service: String
    public private(set) var tab: StreamTab
    public var query = ""
    public private(set) var results: StreamSearch?
    public private(set) var favorites: [SAlbum]?
    public private(set) var lists: [SPlaylist]?
    /// The album or playlist open over the lists.
    public var open: StreamPage?
    public private(set) var loading = false
    public var error: EngineError?
    /// What an import made ("is now in Library → Playlists"), until hidden.
    public var note: Imported?
    /// A sign-in waits for its page.
    public private(set) var signingIn = false
    /// The sign-in page to show (the core waits for its answer): a window of the app's own.
    public private(set) var login: LoginPage?

    /// The build has the services.
    public var available: Bool { status?.available == true }
    public var account: StreamingAccount? { status?.accounts.first { $0.service == service } }
    public var signedIn: Bool { account?.signedIn == true }
    /// The services signed in to, in the switch's order ("Find missing on …").
    public var signedInServices: [String] {
        streamingServices.filter { s in status?.accounts.contains { $0.service == s && $0.signedIn } == true }
    }
    public func isSignedIn(_ s: String) -> Bool { status?.accounts.contains { $0.service == s && $0.signedIn } == true }

    public let player: PlayerStore
    @ObservationIgnored private let api: PlayerApi
    @ObservationIgnored private let settings: UiSettings
    /// What the lists were loaded for: another service or account, and they are the old one's.
    @ObservationIgnored private var shownFor = ""
    @ObservationIgnored private var events: Task<Void, Never>?

    public init(api: PlayerApi, settings: UiSettings, player: PlayerStore) {
        self.api = api
        self.settings = settings
        self.player = player
        service = settings.choice("stream.service", streamingServices, "qobuz")
        tab = StreamTab(rawValue: settings.string("stream.tab", "search")) ?? .search
    }

    /// The core's sign-in pages from now on, and the status. Once, at the start.
    public func load() {
        if events == nil {
            events = Task { [weak self, api] in
                for await event in api.events where event.name == "streaming-login" {
                    guard let page = try? JSONDecoder().decode(LoginPage.self, from: Data(event.payloadJSON.utf8)) else { continue }
                    self?.showLogin(page)
                }
            }
        }
        Task { await refresh() }
    }

    private func showLogin(_ page: LoginPage) {
        login = page
    }

    /// The status again (after a sign-in, a sign-out, a change of quality).
    public func refresh() async {
        // (No answer: as a build without the services, the section stays away.)
        status = (try? await api.streamingStatus()) ?? StreamingStatus(available: false)
        follow()
    }

    /// Another service or sign-in: what was shown goes, and the section loads for the new one.
    private func follow() {
        let key = "\(service)|\(signedIn)"
        guard key != shownFor else { return }
        shownFor = key
        results = nil
        favorites = nil
        lists = nil
        open = nil
        error = nil
        if signedIn { loadTab() }
    }

    public func pickService(_ next: String) {
        guard streamingServices.contains(next), next != service else { return }
        service = next
        settings.put("stream.service", next)
        follow()
    }

    public func pickTab(_ next: StreamTab) {
        tab = next
        settings.put("stream.tab", next.rawValue)
        open = nil
        loadTab()
    }

    @discardableResult
    private func run<T: Sendable>(_ f: @escaping @Sendable (PlayerApi) async throws -> T) async -> T? {
        loading = true
        error = nil
        defer { loading = false }
        do {
            return try await f(api)
        } catch {
            self.error = engineError(error)
            return nil
        }
    }

    /// The section's list, if it isn't in yet.
    @discardableResult
    public func loadTab() -> Task<Void, Never> {
        let svc = service
        return Task {
            if tab == .favorites, favorites == nil, let got = await run({ try await $0.streamingFavorites(svc) }), svc == service { favorites = got }
            if tab == .playlists, lists == nil, let got = await run({ try await $0.streamingPlaylists(svc) }), svc == service { lists = got }
        }
    }

    @discardableResult
    public func search() -> Task<Void, Never> {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return Task {} }
        open = nil
        let svc = service
        return Task {
            if let got = await run({ try await $0.streamingSearch(svc, q) }), svc == service { results = got }
        }
    }

    @discardableResult
    public func openAlbum(_ a: SAlbum) -> Task<Void, Never> {
        let svc = service
        return Task {
            if let page = await run({ try await $0.streamingAlbum(svc, a.id) }), svc == service { open = .album(page.album, page.tracks) }
        }
    }

    @discardableResult
    public func openPlaylist(_ p: SPlaylist) -> Task<Void, Never> {
        let svc = service
        return Task {
            guard let page = await run({ try await $0.streamingPlaylist(svc, p.id) }), svc == service else { return }
            var shown = p
            if !page.playlist.name.isEmpty { shown.name = page.playlist.name }
            shown.cover = page.playlist.cover ?? p.cover
            shown.owner = page.playlist.owner ?? p.owner
            shown.trackCount = page.tracks.count
            open = .playlist(shown, page.tracks)
        }
    }

    public func back() {
        open = nil
    }

    // The queue knows a service's tracks by their uri: their names go to the labels first
    // (labels.svelte.ts's `remember`).
    private func remember(_ list: [STrack]) {
        player.remember(labels: Dictionary(list.map { ($0.uri, $0.title) }) { _, new in new })
    }

    @discardableResult
    public func play(_ list: [STrack], from i: Int = 0) -> Task<Void, Never> {
        guard !list.isEmpty else { return Task {} }
        remember(list)
        return player.playPaths(list.map(\.uri), start: i)
    }

    @discardableResult
    public func shuffle(_ list: [STrack]) -> Task<Void, Never> {
        guard !list.isEmpty else { return Task {} }
        remember(list)
        return player.playShuffled(list.map(\.uri))
    }

    @discardableResult
    public func enqueue(_ list: [STrack]) -> Task<Void, Never> {
        guard !list.isEmpty else { return Task {} }
        remember(list)
        return player.enqueue(list.map(\.uri))
    }

    // MARK: Signing in and out

    /// The service's sign-in page opens (the `streaming-login` event); this waits until the page
    /// answers, is closed, or the service finishes by itself. A closed page is no error. The page
    /// goes when the core has answered, however it ended.
    @discardableResult
    public func signIn() -> Task<Void, Never> {
        guard !signingIn else { return Task {} }
        signingIn = true
        error = nil
        let svc = service
        return Task {
            do {
                _ = try await api.streamingLogin(svc)
            } catch {
                let e = engineError(error)
                if e.code != "signInCancelled" { self.error = e }
            }
            signingIn = false
            login = nil
            await refresh()
        }
    }

    /// The sign-in page went to the address the sign-in waits for.
    public func loginRedirected(_ url: String) {
        Task { try? await api.streamingLoginResult(url) }
    }

    /// The sign-in page was closed by the listener: the sign-in is cancelled.
    public func loginClosed() {
        login = nil
        Task { try? await api.streamingLoginResult(nil) }
    }

    @discardableResult
    public func signOut() -> Task<Void, Never> {
        let svc = service
        return Task {
            try? await api.streamingLogout(svc)
            await refresh()
        }
    }

    @discardableResult
    public func setQuality(_ q: String) -> Task<Void, Never> {
        Task {
            try? await api.streamingSetQuality(q)
            await refresh()
        }
    }

    /// A copy of the service's playlist in the app's own playlists.
    @discardableResult
    public func importPlaylist(_ p: SPlaylist, then done: (@MainActor () -> Void)? = nil) -> Task<Void, Never> {
        let svc = service
        return Task {
            if let made = await run({ try await $0.streamingImportPlaylist(svc, p.id) }) {
                note = made
                done?()
            }
        }
    }
}
