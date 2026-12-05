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
    public private(set) var importing = false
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
    @ObservationIgnored private var shownFor: CatalogueAccount?
    @ObservationIgnored private var catalogueTask: Task<Void, Never>?
    @ObservationIgnored private var catalogueRequest = 0
    @ObservationIgnored private var loadingTab: StreamTab?
    @ObservationIgnored private var events: Task<Void, Never>?

    public init(api: PlayerApi, settings: UiSettings, player: PlayerStore) {
        self.api = api
        self.settings = settings
        self.player = player
        service = settings.choice("stream.service", streamingServices, "qobuz")
        tab = StreamTab(rawValue: settings.string("stream.tab", "search")) ?? .search
    }

    /// The core's sign-in pages from now on, and the status. Once, at the start.
    @discardableResult
    public func load() -> Task<Void, Never> {
        if events == nil {
            events = Task { [weak self, api] in
                for await event in api.events where event.name == "streaming-login" {
                    guard let page = try? JSONDecoder().decode(LoginPage.self, from: Data(event.payloadJSON.utf8)) else { continue }
                    self?.showLogin(page)
                }
            }
        }
        return Task { await refresh() }
    }

    private func showLogin(_ page: LoginPage) {
        guard signingIn else { return }
        login = page
    }

    /// The status again (after a sign-in, a sign-out, a change of quality).
    public func refresh() async {
        // (No answer: as a build without the services, the section stays away.)
        status = (try? await api.streamingStatus()) ?? StreamingStatus(available: false)
        follow()
    }

    private struct CatalogueAccount: Equatable {
        let service: String
        let signedIn: Bool
        let user: String?
    }

    /// Another service or account: remove its lists and invalidate any late responses.
    private func follow() {
        let key = CatalogueAccount(service: service, signedIn: signedIn, user: account?.user)
        guard key != shownFor else { return }
        shownFor = key
        cancelCatalogueRequest()
        results = nil
        favorites = nil
        lists = nil
        open = nil
        error = nil
        if signedIn { loadTab() }
    }

    public func pickService(_ next: String) {
        guard streamingServices.contains(next), next != service, !signingIn else { return }
        service = next
        settings.put("stream.service", next)
        follow()
    }

    public func pickTab(_ next: StreamTab) {
        cancelCatalogueRequest()
        tab = next
        settings.put("stream.tab", next.rawValue)
        open = nil
        error = nil
        loadTab()
    }

    private func cancelCatalogueRequest() {
        catalogueRequest += 1
        catalogueTask?.cancel()
        catalogueTask = nil
        loadingTab = nil
        loading = false
    }

    @discardableResult
    private func read<T: Sendable>(
        _ operation: @escaping @Sendable (PlayerApi) async throws -> T,
        apply: @escaping @MainActor (T) -> Void
    ) -> Task<Void, Never> {
        cancelCatalogueRequest()
        loading = true
        error = nil
        let request = catalogueRequest
        let task = Task {
            do {
                let result = try await operation(api)
                guard request == catalogueRequest else { return }
                apply(result)
            } catch {
                guard request == catalogueRequest else { return }
                self.error = engineError(error)
            }
            loading = false
            loadingTab = nil
            catalogueTask = nil
        }
        catalogueTask = task
        return task
    }

    /// Load the current section once, sharing a request already running for it.
    @discardableResult
    public func loadTab() -> Task<Void, Never> {
        guard signedIn else { return Task {} }
        if loadingTab == tab, let catalogueTask { return catalogueTask }
        let svc = service
        let task: Task<Void, Never>
        switch tab {
        case .favorites where favorites == nil:
            task = read({ try await $0.streamingFavorites(svc) }) { self.favorites = $0 }
        case .playlists where lists == nil:
            task = read({ try await $0.streamingPlaylists(svc) }) { self.lists = $0 }
        default:
            return Task {}
        }
        loadingTab = tab
        return task
    }

    @discardableResult
    public func search() -> Task<Void, Never> {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, signedIn else { return Task {} }
        open = nil
        results = nil
        let svc = service
        return read({ try await $0.streamingSearch(svc, q) }) { self.results = $0 }
    }

    @discardableResult
    public func openAlbum(_ album: SAlbum) -> Task<Void, Never> {
        guard signedIn else { return Task {} }
        let svc = service
        return read({ try await $0.streamingAlbum(svc, album.id) }) { page in
            self.open = .album(page.album, page.tracks)
        }
    }

    @discardableResult
    public func openPlaylist(_ playlist: SPlaylist) -> Task<Void, Never> {
        guard signedIn else { return Task {} }
        let svc = service
        return read({ try await $0.streamingPlaylist(svc, playlist.id) }) { page in
            var shown = playlist
            if !page.playlist.name.isEmpty { shown.name = page.playlist.name }
            shown.cover = page.playlist.cover ?? playlist.cover
            shown.owner = page.playlist.owner ?? playlist.owner
            shown.trackCount = page.tracks.count
            self.open = .playlist(shown, page.tracks)
        }
    }

    public func back() {
        cancelCatalogueRequest()
        open = nil
    }

    // The queue knows a service's tracks by their uri: their names go to the labels first
    // (labels.svelte.ts's `remember`).
    private func remember(_ list: [STrack]) {
        player.remember(labels: Dictionary(list.map { ($0.uri, $0.title) }) { _, new in new })
    }

    @discardableResult
    public func play(_ list: [STrack], from i: Int = 0) -> Task<Void, Never> {
        guard list.indices.contains(i), list[i].streamable else { return Task {} }
        let playable = list.filter(\.streamable)
        let start = list.prefix(i).filter(\.streamable).count
        remember(playable)
        return player.playPaths(playable.map(\.uri), start: start)
    }

    @discardableResult
    public func shuffle(_ list: [STrack]) -> Task<Void, Never> {
        let playable = list.filter(\.streamable)
        guard !playable.isEmpty else { return Task {} }
        remember(playable)
        return player.playShuffled(playable.map(\.uri))
    }

    @discardableResult
    public func enqueue(_ list: [STrack]) -> Task<Void, Never> {
        let playable = list.filter(\.streamable)
        guard !playable.isEmpty else { return Task {} }
        remember(playable)
        return player.enqueue(playable.map(\.uri))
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
                shownFor = nil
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
        guard !importing else { return Task {} }
        let svc = service
        importing = true
        error = nil
        return Task {
            defer { importing = false }
            do {
                note = try await api.streamingImportPlaylist(svc, p.id)
                done?()
            } catch {
                if service == svc { self.error = engineError(error) }
            }
        }
    }
}
