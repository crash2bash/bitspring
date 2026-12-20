import BitSpringCore
import Foundation
import Testing
@testable import BitSpringModel

/// The core with the Mac design's outputs (one of them a network player), and whether each
/// device list was asked to look for network players.
private actor SearchRecorder: Backend {
    let backend = FakeBackend(scene: .bitPerfect, platform: .mac, options: DemoOptions(content: .design))
    private(set) var searches: [Bool] = []

    nonisolated var events: AsyncStream<CoreEvent> { backend.events }

    func invoke(_ command: String, argsJSON: String) async throws -> Data {
        if command == "list_devices" {
            searches.append(argsJSON.contains("\"search\":true"))
        }
        return try await backend.invoke(command, argsJSON: argsJSON)
    }
}

/// The Network section's core: which commands it was given.
private actor CommandRecorder: Backend {
    let backend: FakeBackend
    private(set) var commands: [String] = []

    init() {
        backend = FakeBackend(scene: .network, platform: .mac)
        backend.quick = true
    }

    nonisolated var events: AsyncStream<CoreEvent> { backend.events }

    func invoke(_ command: String, argsJSON: String) async throws -> Data {
        commands.append(command)
        return try await backend.invoke(command, argsJSON: argsJSON)
    }
}

/// The Mac App Store build can't take connections (no network.server): no network players, no
/// phone remote. Every other build has both.
@MainActor
@Suite struct LocalServingTests {
    @Test func networkPlayersWhereTheAppMayServe() async {
        let core = SearchRecorder()
        let store = PlayerStore(api: PlayerApi(backend: core), settings: UiSettings(values: [:]), platform: .mac, networkPlayers: true)
        await store.refreshDevices(search: true)
        #expect(store.devices.contains { $0.network })
        #expect(await core.searches == [true])
    }

    @Test func noneInTheStoreBuild() async {
        let core = SearchRecorder()
        // A network player picked before (a settings backup from the website build).
        let settings = UiSettings(values: ["device": .string("upnp:wiim-living-room")])
        let store = PlayerStore(api: PlayerApi(backend: core), settings: settings, platform: .mac, networkPlayers: false)
        await store.refreshDevices(search: true)
        #expect(!store.devices.isEmpty)
        #expect(!store.devices.contains { $0.network })
        // Not looked for, and the picked one gives way at once to a local output.
        #expect(await core.searches == [false])
        #expect(!PlayerStore.isNetworkUid(store.selected))
    }

    @Test func noRemoteInTheStoreBuild() async {
        #expect(EnhancerOptions(platform: .mac, serves: true).hasRemote)
        #expect(!EnhancerOptions(platform: .mac, serves: false).hasRemote)
        let backend = FakeBackend(scene: .remote, platform: .mac)
        let store = SettingsStore(api: PlayerApi(backend: backend), settings: UiSettings(values: [:]), platform: .mac, serves: false)
        await store.load().value
        #expect(store.remote == nil && store.remoteAddress == nil)
    }

    /// No search of the core's own (its UDP sockets aren't allowed there): Bonjour's finds only,
    /// registered with the core, and what the core knows.
    @Test func bonjourAloneInTheStoreBuild() async {
        let core = CommandRecorder()
        let api = PlayerApi(backend: core)
        let settings = UiSettings(values: [:])
        let player = PlayerStore(api: api, settings: settings, platform: .mac, networkPlayers: false)
        let share = FoundShare(host: "192.168.1.77", name: "Studio")
        let network = NetworkStore(api: api, settings: settings, player: player, findShares: { [share] }, coreSearch: false)
        await network.open().value
        let commands = await core.commands
        #expect(!commands.contains("network_discover"))
        #expect(commands.contains("network_found_smb"))
        #expect(network.servers.contains { $0.id == "smb://192.168.1.77" })
    }

    /// The tests run unsandboxed: the build may serve.
    @Test func unsandboxedMayServe() {
        #expect(LocalServing.allowed)
    }
}
