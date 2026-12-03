// Qobuz and TIDAL on the stand-in core: the store does what Streaming.svelte does (the status,
// the sections, search, an album, favourites, playlists, import, the sign-in's three endings,
// an expired session, a network failure), the playlists find their missing entries on a
// service, an iPhone has none of it, and the sign-in page's rule is native.rs's.

import BitSpringCore
import Foundation
import Testing

@testable import BitSpringModel

@MainActor
private func makeStreaming(_ scene: DemoScene, platform: Platform = .mac, settings: UiSettings = UiSettings(values: [:])) async -> (StreamingStore, PlayerStore, FakeBackend, PlayerApi) {
    let backend = FakeBackend(scene: scene, platform: platform)
    backend.quick = true
    let api = PlayerApi(backend: backend)
    let player = PlayerStore(api: api, settings: settings, platform: platform)
    await player.load().value
    let store = StreamingStore(api: api, settings: settings, player: player)
    store.load()
    await store.refresh()
    // (The event subscription is up before anything asks for a sign-in.)
    try? await Task.sleep(for: .milliseconds(50))
    return (store, player, backend, api)
}

@MainActor
private func until(_ what: () -> Bool) async {
    for _ in 0..<300 where !what() { try? await Task.sleep(for: .milliseconds(20)) }
}

/// The core may finish a catalogue command after the view has switched sections.
private actor DelayedStreamAlbum: Backend {
    let backend = FakeBackend(scene: .streamSearch, platform: .mac)
    private var pending: CheckedContinuation<Void, Never>?

    nonisolated var events: AsyncStream<CoreEvent> { backend.events }
    var waiting: Bool { pending != nil }

    func invoke(_ command: String, argsJSON: String) async throws -> Data {
        if command == "streaming_album" {
            await withCheckedContinuation { pending = $0 }
        }
        return try await backend.invoke(command, argsJSON: argsJSON)
    }

    func finish() {
        defer { pending = nil }
        pending?.resume()
    }
}

@MainActor
@Suite struct StreamingStoreTests {
    @Test func signedOutOnTheMac() async {
        let (store, _, _, _) = await makeStreaming(.streaming)
        #expect(store.available)
        #expect(store.status?.accounts.map(\.service) == ["qobuz", "tidal"])
        #expect(!store.signedIn && store.signedInServices.isEmpty)
        #expect(store.service == "qobuz" && store.tab == .search)
        #expect(store.results == nil && store.favorites == nil)
    }

    @Test func anIPhoneHasNoServices() async {
        let (store, _, _, api) = await makeStreaming(.streamSearch, platform: .iPhone)
        #expect(store.status != nil && !store.available)
        await #expect(throws: CoreError.self) { _ = try await api.streamingLogin("qobuz") }
        do {
            _ = try await api.streamingSearch("qobuz", "x")
        } catch {
            #expect(engineError(error).code == "streamingOff")
        }
    }

    @Test func searchAndAnAlbumPlayAsTheQueueNamesThem() async throws {
        let (store, player, backend, _) = await makeStreaming(.streamSearch)
        #expect(store.signedIn && store.account?.user == FakeStreaming.user)
        store.query = "  Nordlys "
        await store.search().value
        let results = try #require(store.results)
        #expect(results.albums.map(\.title) == ["Nordlys"])
        #expect(results.tracks.count == 6)
        await store.openAlbum(results.albums[0]).value
        guard case .album(let album, let tracks)? = store.open else { Issue.record("no album"); return }
        #expect(album.hiRes && album.bits == 24 && album.rate == 96000)
        #expect(tracks.map(\.trackNumber) == [1, 2, 3, 4, 5, 6])
        await store.play(tracks, from: 1).value
        #expect(player.queue == tracks.map(\.uri))
        #expect(player.label(of: tracks[3].uri) == tracks[3].title)
        #expect(player.now?.path == tracks[1].uri && player.now?.title == "Kveld")
        #expect(player.now?.signal.sourceRate == 96000)
        #expect(backend.playFileCalls == 1)
        await store.enqueue([tracks[0]]).value
        #expect(player.queue.count == 7)
        store.back()
        #expect(store.open == nil)
        // As the web UI's library: a service's track carries no heart of ours.
        #expect(!markable(tracks[0].uri))
        #expect(tracks[0].asLibTrack.format == "FLAC" && tracks[0].entry.isrc == tracks[0].isrc)
    }

    @Test func switchingSectionsClearsASlowAlbumRequest() async throws {
        let backend = DelayedStreamAlbum()
        let settings = UiSettings(values: [:])
        let api = PlayerApi(backend: backend)
        let player = PlayerStore(api: api, settings: settings, platform: .mac)
        let store = StreamingStore(api: api, settings: settings, player: player)
        await store.load().value
        store.query = "Nordlys"
        await store.search().value
        let album = try #require(store.results?.albums.first)
        let request = store.openAlbum(album)

        for _ in 0..<200 {
            if await backend.waiting { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        guard await backend.waiting else {
            request.cancel()
            Issue.record("The album request did not reach the backend")
            return
        }
        store.pickTab(.favorites)
        await store.loadTab().value
        await backend.finish()
        await request.value

        #expect(store.open == nil)
        #expect(store.favorites?.isEmpty == false)
        #expect(!store.loading)
    }

    @Test func playingSkipsUnavailableTracksAndKeepsTheSelectedStart() async throws {
        let (store, player, _, _) = await makeStreaming(.streamSearch)
        store.query = "Nordlys"
        await store.search().value
        let album = try #require(store.results?.albums.first)
        await store.openAlbum(album).value
        var tracks = try #require(store.open?.tracks)
        tracks[0].streamable = false
        tracks[2].streamable = false
        await store.play(tracks, from: 3).value
        #expect(player.queue == tracks.filter(\.streamable).map(\.uri))
        #expect(player.now?.path == tracks[3].uri)
    }

    @Test func sectionsAndServicesAreKept() async {
        let settings = UiSettings(values: [:])
        let (store, _, _, _) = await makeStreaming(.streamTidal, settings: settings)
        #expect(store.service == "qobuz")
        store.pickTab(.favorites)
        await store.loadTab().value
        #expect(store.favorites?.count == 3)
        #expect(settings.string("stream.tab", "") == "favorites")
        store.pickService("tidal")
        #expect(settings.string("stream.service", "") == "tidal")
        // What was shown was Qobuz's: gone, and TIDAL's favourites asked for.
        await until { store.favorites != nil }
        #expect(store.favorites?.map(\.title) == ["Ocean Rooms"])
        store.pickTab(.playlists)
        await store.loadTab().value
        #expect(store.lists?.map(\.name) == ["Focus"])
        #expect(store.signedInServices == ["qobuz", "tidal"])
        store.pickService("deezer")
        #expect(store.service == "tidal")
    }

    @Test func aPlaylistIsSavedAmongTheAppsOwn() async throws {
        let (store, player, backend, api) = await makeStreaming(.streamPlaylists)
        store.pickTab(.playlists)
        await store.loadTab().value
        let p = try #require(store.lists?.first)
        await store.openPlaylist(p).value
        guard case .playlist(let shown, let tracks)? = store.open else { Issue.record("no playlist"); return }
        #expect(shown.name == "Sunday Morning" && shown.owner == "Listener" && tracks.count == 5)
        await store.importPlaylist(shown).value
        #expect(store.note?.name == "Sunday Morning" && store.note?.total == 5)
        let playlists = PlaylistStore(api: api, player: player)
        await playlists.refresh()
        let mine = try #require(playlists.lists.first { $0.name == "Sunday Morning" })
        #expect(mine.count == 5)
        playlists.openId = mine.id
        await playlists.detailSettled()
        // A service's entries play where the build has the services.
        #expect(playlists.detail?.entries.allSatisfy(\.available) == true)
        await playlists.play(from: 2).value
        #expect(player.now?.path == tracks[2].uri)
        _ = backend
    }

    @Test func anExpiredSessionAndAFailedNetworkSaySo() async {
        let (expired, _, _, _) = await makeStreaming(.streamExpired)
        expired.pickTab(.favorites)
        await expired.loadTab().value
        #expect(expired.error?.code == "signInExpired" && expired.error?.service == "Qobuz")
        #expect(english.errorText(expired.error!) == "the Qobuz sign-in has expired; sign in again")

        let (offline, _, _, _) = await makeStreaming(.streamOffline)
        #expect(offline.service == "qobuz")
        offline.pickService("tidal")
        offline.query = "Ocean"
        await offline.search().value
        #expect(offline.error?.code == "serviceUnreachable" && offline.results == nil)
        #expect(english.errorText(offline.error!).hasPrefix("couldn't reach TIDAL: "))
    }

    @Test func playingASignedOutServicesTrackIsRefused() async {
        let (store, player, _, _) = await makeStreaming(.streaming)
        await store.play([STrack(uri: "qobuz:track:19512581", title: "Aurora Road")]).value
        #expect(player.error?.cause.code == "signInNeeded")
    }

    // MARK: Signing in

    @Test func aSignInThePageCompletes() async throws {
        let (store, _, _, _) = await makeStreaming(.signIn)
        let task = store.signIn()
        #expect(store.signingIn)
        await until { store.login != nil }
        let page = try #require(store.login)
        #expect(page.url.hasPrefix("data:text/html") && page.redirect == FakeStreaming.redirect)
        var rule = SignInRule(page)
        let n1 = rule.navigation(to: page.url)
        #expect(n1.send == nil && n1.allow)
        let (send, allow) = rule.navigation(to: page.redirect + "?code=demo")
        #expect(!allow)
        store.loginRedirected(try #require(send))
        await task.value
        #expect(store.signedIn && store.login == nil && !store.signingIn && store.error == nil)
        let c6 = rule.closed()
        #expect(!c6)
    }

    @Test func aSignInPageClosedIsNoError() async {
        let (store, _, _, _) = await makeStreaming(.signInClosed)
        let task = store.signIn()
        await until { store.login != nil }
        store.loginClosed()
        await task.value
        #expect(!store.signedIn && store.login == nil && store.error == nil && !store.signingIn)
    }

    @Test func aSignInTheServiceFinishesByItself() async {
        let (store, _, _, _) = await makeStreaming(.signInSelf)
        let task = store.signIn()
        await until { store.login != nil }
        #expect(store.login != nil)
        // (Nothing from the page: the stand-in's loopback answers after three seconds.)
        await task.value
        #expect(store.signedIn && store.login == nil)
    }

    @Test func signingOutAndTheQuality() async {
        let (store, _, _, _) = await makeStreaming(.streamSearch)
        await store.setQuality("cd").value
        #expect(store.status?.quality == "cd")
        await store.setQuality("lossless-ish").value
        #expect(store.status?.quality == "cd")
        await store.signOut().value
        #expect(!store.signedIn && store.results == nil)
    }

    // MARK: Find missing

    @Test func aPlaylistFindsItsMissingEntriesOnAService() async throws {
        let backend = FakeBackend(scene: .streamFind, platform: .mac)
        backend.quick = true
        let api = PlayerApi(backend: backend)
        let player = PlayerStore(api: api, settings: UiSettings(values: [:]), platform: .mac)
        let playlists = PlaylistStore(api: api, player: player)
        await playlists.refresh()
        playlists.openId = "pl1"
        await playlists.detailSettled()
        #expect(playlists.detail?.missing == 1)
        await playlists.findMissing(on: "qobuz").value
        #expect(playlists.foundOn == FoundOnService(service: "qobuz", found: 1, missing: 1))
        await playlists.detailSettled()
        let found = try #require(playlists.detail?.entries.first { $0.title == "Moved Away" })
        #expect(serviceOf(found.uri) == "qobuz" && found.available && found.isrc != nil)
        #expect(playlists.detail?.missing == 0)
        // Nothing left to find: said so.
        await playlists.findMissing(on: "qobuz").value
        #expect(playlists.foundOn == FoundOnService(service: "qobuz", found: 0, missing: 0))
        // TIDAL isn't signed in: the core's refusal.
        await playlists.findMissing(on: "tidal").value
        #expect(playlists.error?.code == "signInNeeded")
    }
}

@Suite struct SignInRuleTests {
    private let page = LoginPage(url: "https://www.qobuz.com/signin?redirect_url=x", redirect: "http://localhost:54321/a1b2c3")

    @Test func theRedirectIsAPrefixAsNativeRsCompares() {
        let r = page.redirect
        #expect(SignInRule.isRedirect(r, r))
        #expect(SignInRule.isRedirect(r + "?code_autorisation=abc", r))
        #expect(SignInRule.isRedirect(r + "x", r))
        #expect(!SignInRule.isRedirect("http://localhost:54321/A1B2C3?code=1", r))
        #expect(!SignInRule.isRedirect("http://localhost:54321/", r))
        #expect(!SignInRule.isRedirect("https://www.qobuz.com/signin", r))
        #expect(!SignInRule.isRedirect(nil, r))
        #expect(!SignInRule.isRedirect("anything", ""))
        #expect(SignInRule.isRedirect("https://tidal.com/android/login/auth?code=1", "https://tidal.com/android/login/auth"))
    }

    @Test func theServicesPagesLoadTheRedirectIsCancelledAndSentOnce() {
        var rule = SignInRule(page)
        let n2 = rule.navigation(to: page.url)
        #expect(n2.send == nil && n2.allow)
        let n3 = rule.navigation(to: "https://www.qobuz.com/account/login")
        #expect(n3.send == nil && n3.allow)
        let first = rule.navigation(to: page.redirect + "?code_autorisation=abc")
        #expect(first.send == page.redirect + "?code_autorisation=abc" && !first.allow)
        // Seen again as a load: cancelled, not sent twice.
        let n4 = rule.navigation(to: page.redirect + "?code_autorisation=abc")
        #expect(n4.send == nil && !n4.allow)
        // Closed after it: no null.
        let c7 = rule.closed()
        #expect(!c7)
    }

    @Test func closingSendsNullOnce() {
        var rule = SignInRule(page)
        let c8 = rule.closed()
        #expect(c8)
        let c9 = rule.closed()
        #expect(!c9)
        // (A redirect after the close is nobody's now.)
        let n5 = rule.navigation(to: page.redirect)
        #expect(n5.send == nil && !n5.allow)
    }
}
