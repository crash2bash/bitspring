// The Network section on the stand-in core: the servers and the search, a media server walked
// into and played (the queue named from the server's tags), a computer that wants a login (the
// form opens; a wrong one is said there; the right one opens it), a server forgotten, the paths
// that are no files, and the section's words in every language.

import BitSpringCore
import Foundation
import Testing

@testable import BitSpringModel

@MainActor
private func makeNetwork(findShares: (@Sendable () async -> [FoundShare])? = nil) async -> (NetworkStore, PlayerStore) {
    let backend = FakeBackend(scene: .network, platform: .mac)
    backend.quick = true
    let api = PlayerApi(backend: backend)
    let settings = UiSettings(values: [:])
    let player = PlayerStore(api: api, settings: settings, platform: .mac)
    await player.load().value
    return (NetworkStore(api: api, settings: settings, player: player, findShares: findShares), player)
}

@MainActor
private func walk(_ network: NetworkStore, into title: String) async throws {
    let folder = try #require(network.entries?.first { $0.isFolder && $0.title == title })
    await settle(network) { network.open(folder: folder) }
}

/// `act`, then the listing it asked for.
@MainActor
private func settle(_ network: NetworkStore, _ act: () -> Void) async {
    act()
    for _ in 0..<300 where network.loading { try? await Task.sleep(for: .milliseconds(10)) }
}

/// The stand-in core, with a file that turns up in every folder of a server once `add` is called.
private actor GrowingFolders: Backend {
    static let added = NetEntry(kind: "track", id: "smb://nas.local/Music/New Song.flac", title: "New Song")

    private let inner: FakeBackend
    private var grown = false

    init(_ inner: FakeBackend) { self.inner = inner }

    func add() { grown = true }

    func invoke(_ command: String, argsJSON: String) async throws -> Data {
        let answer = try await inner.invoke(command, argsJSON: argsJSON)
        guard grown, command == "network_browse" else { return answer }
        let entries = try JSONDecoder().decode([NetEntry].self, from: answer)
        return try JSONEncoder().encode(entries + [Self.added])
    }

    nonisolated var events: AsyncStream<CoreEvent> { inner.events }
}

@MainActor
@Suite struct NetworkStoreTests {
    @Test func listsAndSearches() async {
        let (network, _) = await makeNetwork()
        await network.open().value
        #expect(network.searched)
        #expect(!network.searching)
        let ids = network.servers.map(\.id)
        #expect(ids.contains("smb://nas.local"))
        #expect(ids.contains("smb://\(FakeNetwork.studioHost)"), "the search finds the studio computer")
        #expect(network.servers.contains { !$0.online })
    }

    @Test func bonjourFindsAreMergedByAddress() async {
        let (network, _) = await makeNetwork(findShares: {
            [FoundShare(host: "nas.local", name: "Music NAS (Bonjour)"), FoundShare(host: "10.0.0.9", name: "Office PC")]
        })
        await network.open().value
        #expect(network.servers.filter { $0.host?.lowercased() == "nas.local" }.count == 1, "a find the core knows isn't listed twice")
        let office = network.servers.first { $0.id == "smb://10.0.0.9" }
        #expect(office?.name == "Office PC")
        #expect(office?.saved == false)
    }

    @Test func walksIntoAnAlbumAndPlaysIt() async throws {
        let (network, player) = await makeNetwork()
        await network.open().value
        let server = try #require(network.servers.first { $0.id == FakeNetwork.mediaServer })
        await settle(network) { network.open(server) }
        try await walk(network, into: "Music")
        try await walk(network, into: "Albums")
        try await walk(network, into: "Nordlys")
        #expect(network.place?.steps.map(\.title) == ["MinimServer [Music NAS]", "Music", "Albums", "Nordlys"])
        let entries = try #require(network.entries)
        #expect(entries.count == 6)
        #expect(entries.allSatisfy { !$0.isFolder && isNetworkPath($0.id) && isRemotePath($0.id) })
        #expect(entries[0].hiRes)

        await network.play(entries, from: 2).value
        #expect(player.queue == entries.map(\.id))
        #expect(player.labels[entries[2].id] == "Polar Drift")
        #expect(player.details[entries[2].id]?.artist == "Kari Lunde Trio")

        // A step back keeps what was listed; a crumb goes straight back.
        network.back()
        #expect(network.place?.title == "Albums")
        #expect(network.entries != nil)
        network.go(to: 0)
        #expect(network.place?.atTop == true)
        network.close()
        #expect(network.place == nil)
    }

    @Test func aFolderListedAgainShowsAFileAddedSince() async throws {
        let fake = FakeBackend(scene: .network, platform: .mac)
        fake.quick = true
        let backend = GrowingFolders(fake)
        let api = PlayerApi(backend: backend)
        let settings = UiSettings(values: [:])
        let network = NetworkStore(api: api, settings: settings, player: PlayerStore(api: api, settings: settings, platform: .mac))
        await network.open().value
        let nas = try #require(network.servers.first { $0.id == "smb://nas.local" })
        await settle(network) { network.open(nas) }
        try await walk(network, into: "Music")
        let before = try #require(network.entries)

        // Opened again it is as listed before; reloaded, it is asked for.
        await backend.add()
        await settle(network) { network.back() }
        try await walk(network, into: "Music")
        #expect(network.entries == before)
        await network.reload().value
        #expect(network.entries == before + [GrowingFolders.added])
        #expect(network.place?.title == "Music")
        #expect(!network.loading)
    }

    @Test func aMediaServersTracksInTheOrderChosen() async throws {
        let settings = UiSettings(values: ["net.sort": .string("title")])
        let backend = FakeBackend(scene: .network, platform: .mac)
        backend.quick = true
        let api = PlayerApi(backend: backend)
        let player = PlayerStore(api: api, settings: settings, platform: .mac)
        await player.load().value
        let network = NetworkStore(api: api, settings: settings, player: player)
        #expect(network.sort == .title)
        await network.open().value
        let order = TextOrder(locale: Locale(identifier: "en"))

        let server = try #require(network.servers.first { $0.id == FakeNetwork.mediaServer })
        await settle(network) { network.open(server) }
        try await walk(network, into: "Music")
        try await walk(network, into: "Albums")
        try await walk(network, into: "Nordlys")
        let listed = try #require(network.entries)
        #expect(network.sortable(listed))
        let shown = network.shown(listed, order: order)
        #expect(shown.map(\.title) == ["Aurora Road", "Fjord Song", "Kveld", "Nordlys", "Polar Drift", "The Long Light"])
        // Play takes them as shown.
        await network.playAll(shown).value
        #expect(player.queue == shown.map(\.id))

        // The server's own order: as listed; kept for the next start.
        network.sort = .name
        #expect(network.shown(listed, order: order) == listed)
        #expect(settings.string("net.sort", "") == "name")

        // A share's files are by name, with no tags: no choice there.
        network.sort = .title
        network.close()
        let nas = try #require(network.servers.first { $0.id == "smb://nas.local" })
        await settle(network) { network.open(nas) }
        try await walk(network, into: "Music")
        try await walk(network, into: "Kari Lunde Trio")
        try await walk(network, into: "Nordlys (2021)")
        let files = try #require(network.entries)
        #expect(files.count > 1)
        #expect(!network.sortable(files))
        #expect(network.shown(files, order: order) == files)
    }

    @Test func aComputerThatWantsALogin() async throws {
        let (network, _) = await makeNetwork()
        await network.open().value
        let studio = try #require(network.servers.first { $0.id == "smb://\(FakeNetwork.studioHost)" })
        await settle(network) { network.open(studio) }
        #expect(network.error?.code == "networkLogin")
        #expect(network.error?.server != nil)
        let form = try #require(network.form)
        #expect(form.asked)
        #expect(form.host == FakeNetwork.studioHost)

        // As a guest again: said in the form, which stays open.
        await network.submit().value
        #expect(network.formError?.code == "networkLogin")
        #expect(network.form != nil)

        network.form?.user = "studio"
        network.form?.password = "secret"
        await network.submit().value
        for _ in 0..<300 where network.loading { try? await Task.sleep(for: .milliseconds(10)) }
        #expect(network.form == nil)
        #expect(network.error == nil)
        #expect(network.entries?.isEmpty == false)
        #expect(network.servers.first { $0.host == FakeNetwork.studioHost }?.saved == true)
    }

    @Test func anAwayServerSaysSo() async throws {
        let (network, _) = await makeNetwork()
        await network.open().value
        let away = try #require(network.servers.first { !$0.online })
        await settle(network) { network.open(away) }
        #expect(network.error?.code == "networkUnreachable")
        #expect(english.errorText(try #require(network.error)).contains(away.name))
    }

    /// "Try again" under a folder's error: it is asked for anew, and what was said goes.
    @Test func aFolderThatDidNotOpenIsTriedAgain() async throws {
        let backend = FakeBackend(scene: .network, platform: .mac)
        backend.quick = true
        let api = PlayerApi(backend: backend)
        let settings = UiSettings(values: [:])
        let network = NetworkStore(api: api, settings: settings, player: PlayerStore(api: api, settings: settings, platform: .mac))
        await network.open().value
        let studio = try #require(network.servers.first { $0.id == "smb://\(FakeNetwork.studioHost)" })
        await settle(network) { network.open(studio) }
        #expect(network.error != nil)
        await network.reload().value
        #expect(network.error != nil, "it still doesn't open")
        #expect(network.entries == nil)

        _ = try await api.networkAddSmb(host: FakeNetwork.studioHost, user: "studio", password: "secret", name: nil, share: nil)
        await network.reload().value
        #expect(network.error == nil)
        #expect(network.entries?.isEmpty == false)
    }

    /// A folder of several albums' tracks shows their pictures; an album's, and folders, don't.
    @Test func aMixedFolderIsOfSeveralAlbums() async throws {
        let (network, _) = await makeNetwork()
        await network.open().value
        let server = try #require(network.servers.first { $0.id == FakeNetwork.mediaServer })
        await settle(network) { network.open(server) }
        try await walk(network, into: "Music")
        try await walk(network, into: "All tracks")
        let all = try #require(network.entries)
        #expect(all.ofSeveralAlbums)
        #expect(!all.prefix(6).ofSeveralAlbums, "one album's")
        // Tracks without a picture don't make a second one.
        #expect(!([NetEntry(kind: "track", id: "x", title: "x")] + all.prefix(6)).ofSeveralAlbums)
        network.back()
        try await walk(network, into: "Albums")
        let albums = try #require(network.entries)
        #expect(Set(albums.compactMap(\.art)).count > 1)
        #expect(!albums.ofSeveralAlbums, "folders have their pictures anyway")
    }

    @Test func forgets() async throws {
        let (network, _) = await makeNetwork()
        await network.open().value
        let nas = try #require(network.servers.first { $0.id == "smb://nas.local" })
        // (The lists' places on it go too; the others' stay.)
        await settle(network) { network.open(nas) }
        network.places[try #require(network.place).key] = "Music"
        network.places[NetworkStore.serversPlace] = nas.id
        await network.forget(nas).value
        #expect(!network.servers.contains { $0.id == "smb://nas.local" })
        #expect(network.places == [NetworkStore.serversPlace: nas.id])
    }

    @Test func networkPathsAreNoFiles() {
        #expect(isNetworkPath("http://192.168.1.20:9790/a.flac"))
        #expect(isNetworkPath("smb://nas.local/Music/a.flac"))
        #expect(!isNetworkPath("/Users/me/Music/a.flac"))
        #expect(isRemotePath("smb://nas.local/Music/a.flac"))
    }
}

@Suite struct NetworkWordsTests {
    /// The shared dictionaries' (the desktop's Network section's) and the native table's.
    static let keys = """
        tab.network nav.network error.networkLogin error.networkUnreachable native.netIntro native.netDlnaIos
        net.searching net.searchAgain net.add net.mediaServer net.computer net.offline net.none net.noneHint net.empty
        net.forget net.changeSignIn net.signInTitle net.formText net.address net.addressHint net.user net.password
        net.optional net.guestHint net.share net.shareHint net.name net.connect net.checking lyrics.retry
        """.split(whereSeparator: \.isWhitespace).map(String.init)

    @Test(arguments: UiLocale.all)
    func everyLanguageHasTheNetworkWords(_ locale: UiLocale) {
        let words = Strings(locale: locale, dictionaries: dictionaries)
        let english = nativeWords[UiLocale.english.code] ?? [:]
        for key in Self.keys {
            let said = words.t(key, ["server": "NAS", "detail": "timed out"])
            #expect(said != key, "\(locale.code) lacks \(key)")
            #expect(!said.contains("{"), "\(locale.code) \(key) keeps a placeholder: \(said)")
            if locale.code != UiLocale.english.code, let en = english[key], en.count > 20 {
                // (The native sentences, translated: never English in another language.)
                #expect(said != en, "\(locale.code) \(key) is still English")
            }
        }
    }

    @Test func errorsAreWorded() {
        var login = EngineError(code: "networkLogin")
        login.server = "Studio Mac"
        #expect(english.errorText(login).hasPrefix("Studio Mac wants a user name and password"))
        var away = EngineError(code: "networkUnreachable", detail: "timed out")
        away.server = "NAS"
        #expect(english.errorText(away) == "couldn't reach NAS: timed out")
    }
}
