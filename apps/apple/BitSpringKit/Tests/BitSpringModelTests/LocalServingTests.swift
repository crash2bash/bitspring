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

    /// The tests run unsandboxed: the build may serve.
    @Test func unsandboxedMayServe() {
        #expect(LocalServing.allowed)
    }
}
