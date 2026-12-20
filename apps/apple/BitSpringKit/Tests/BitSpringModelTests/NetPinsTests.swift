// Folders on the network pinned (Android's NetPinsTest.kt, case for case), and the Network
// section with them on the stand-in core.

import Foundation
import Testing

@testable import BitSpringModel

private let hires = NetPin(server: "smb://nas.local", kind: "smb", serverName: "QNAP TS-220", path: [PinStep(folder: "Music", title: "Music"), PinStep(folder: "Music/hires", title: "hires")])
private let jazz = NetPin(server: "uuid:4d696e69", kind: "dlna", serverName: "MiniDLNA", path: [PinStep(folder: "1", title: "Music"), PinStep(folder: "1$7", title: "Jazz")])

@MainActor
@Suite struct NetPinsTests {
    @Test func pinsComeBackAsStored() {
        let settings = UiSettings(values: [:])
        settings.netPins = [hires, jazz]
        #expect(settings.netPins == [hires, jazz])
        #expect(hires.folder == "Music/hires")
        #expect(hires.title == "hires")
        #expect(hires.place == "QNAP TS-220 › Music")
    }

    @Test func aPinThatCantBeReadIsLeftOut() throws {
        // As Android writes it.
        let text = #"[{"server":"smb://nas.local","kind":"smb","serverName":"QNAP","path":[]}, 42, {"server":"x"}, {"server":"uuid:4d696e69","kind":"dlna","serverName":"MiniDLNA","path":[{"folder":"1","title":"Music"},{"folder":"1$7","title":"Jazz"}]}]"#
        #expect(netPins(try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))) == [jazz])
        // The same folder twice: once, where it first was.
        let settings = UiSettings(values: [:])
        settings.netPins = [hires, jazz, NetPin(server: hires.server, kind: "smb", serverName: "NAS", path: hires.path)]
        #expect(settings.netPins == [hires, jazz])
        #expect(netPins(nil).isEmpty)
        #expect(netPins(.string("hires")).isEmpty)
    }

    @Test func aFolderIsPinnedOnceAndUnpinnedByItsServerAndPlace() {
        let pins = [NetPin]().adding(hires).adding(jazz).adding(NetPin(server: hires.server, kind: "smb", serverName: "NAS", path: hires.path))
        #expect(pins == [hires, jazz])
        #expect(pins.removing("smb://other", "Music/hires") == [hires, jazz])
        #expect(pins.removing("smb://nas.local", "Music/hires") == [jazz])
    }

    @Test func pinnedOpenedAndForgottenWithItsServer() async throws {
        let backend = FakeBackend(scene: .network, platform: .mac)
        backend.quick = true
        let api = PlayerApi(backend: backend)
        let settings = UiSettings(values: [:])
        let player = PlayerStore(api: api, settings: settings, platform: .mac)
        await player.load().value
        let network = NetworkStore(api: api, settings: settings, player: player)
        await network.open().value
        let nas = try #require(network.servers.first { $0.id == "smb://nas.local" })
        network.open(nas)
        try await waitFor { network.entries != nil }
        #expect(network.pinned() == nil, "a server's top can't be pinned")
        let music = try #require(network.entries?.first { $0.title == "Music" })
        #expect(network.pinned(music) == false)
        network.togglePin(music)
        #expect(network.pinned(music) == true)
        network.open(folder: music)
        try await waitFor { network.entries != nil }
        #expect(network.pinned() == true, "the same folder, open")
        let artist = try #require(network.entries?.first { $0.isFolder })
        network.open(folder: artist)
        try await waitFor { network.entries != nil }
        network.togglePin()
        #expect(network.pins.map(\.title) == ["Music", artist.title])
        #expect(network.pinned(depth: 1) == true)
        #expect(network.pinned(depth: 0) == nil)
        let listed = network.entries

        // Opened from the list: the way back is the one it was reached by.
        network.close()
        network.open(network.pins[1])
        #expect(network.place?.steps.map(\.title) == [nas.label, "Music", artist.title])
        try await waitFor { network.entries != nil }
        #expect(network.entries == listed)
        // Asked to sign in there, the form names the share of the folder open.
        network.signIn(to: nas)
        #expect(network.form?.share == String(music.id.prefix { $0 != "/" }))
        network.cancelForm()

        network.unpin(network.pins[0])
        #expect(network.pins.count == 1)
        await network.forget(nas).value
        #expect(network.pins.isEmpty)
    }

    /// A pin brings a name of its own (a backup's): until its computer is in the list, the form
    /// names it by its address.
    @Test func aComputerNotInTheListIsNamedByItsAddress() async throws {
        let backend = FakeBackend(scene: .network, platform: .mac)
        backend.quick = true
        let api = PlayerApi(backend: backend)
        let settings = UiSettings(values: [:])
        let network = NetworkStore(api: api, settings: settings, player: PlayerStore(api: api, settings: settings, platform: .mac))
        let host = FakeNetwork.studioHost
        network.open(NetPin(server: "smb://\(host)", kind: "smb", serverName: "Living room NAS", path: [PinStep(folder: "Projects", title: "Projects")]))
        try await waitFor { network.form != nil }
        #expect(network.form?.host == host)
        #expect(network.form?.name == "")
        #expect(network.form?.share == "Projects")
        // Found meanwhile: by the name it goes by there.
        await network.open().value
        try await waitFor { network.servers.contains { $0.host == host } }
        let found = try #require(network.servers.first { $0.host == host })
        network.signIn(to: NetServer(id: found.id, kind: "smb", name: "Living room NAS", saved: true, online: false))
        #expect(network.form?.name == found.name)
    }
}
