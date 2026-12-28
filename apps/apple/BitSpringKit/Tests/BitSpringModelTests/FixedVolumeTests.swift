// Fixed volume on the Mac: a DAC with a volume control of its own is held at full level while
// something plays on it. The core does the holding; the store keeps which outputs, tells the
// core before anything plays and on every change, and offers it only where it makes sense.

import Foundation
import Testing

@testable import BitSpringModel

@MainActor
private func start(_ platform: Platform = .mac, settings: UiSettings) async -> (PlayerStore, FakeBackend) {
    let backend = FakeBackend(scene: .bitPerfect, platform: platform)
    let store = PlayerStore(api: PlayerApi(backend: backend), settings: settings, platform: platform)
    await store.load().value
    return (store, backend)
}

@MainActor
@Suite struct FixedVolumeTests {
    @Test func keptPerOutputAndToldToTheCore() async {
        let settings = UiSettings(values: ["fixedVolumeOutputs": .array([.string("another-dac")])])
        let (store, backend) = await start(settings: settings)
        #expect(!store.fixedVolume)
        let key = store.selectedKey
        // A yes for a DAC that isn't the one picked any more.
        await store.setFixedVolume(true, for: "gone-dac").value
        #expect(!store.fixedVolume)
        await store.setFixedVolume(true, for: key).value
        #expect(store.fixedVolume)
        #expect(settings.stringList("fixedVolumeOutputs") == ["another-dac", key])
        await store.setFixedVolume(true, for: key).value
        await store.setFixedVolume(false, for: key).value
        #expect(!store.fixedVolume)
        #expect(settings.stringList("fixedVolumeOutputs") == ["another-dac"])
        // At the start, then once for each change.
        #expect(backend.fixedVolumeSent == [["another-dac"], ["another-dac", key], ["another-dac"]])
    }

    @Test func nothingIsSentWithoutOne() async {
        let (_, backend) = await start(settings: UiSettings(values: [:]))
        #expect(backend.fixedVolumeSent.isEmpty)
    }

    @Test func anIPhoneHasNone() async {
        let (store, backend) = await start(.iPhone, settings: UiSettings(values: ["fixedVolumeOutputs": .array([.string("usb:fiio-q7")])]))
        await store.setFixedVolume(true, for: store.selectedKey).value
        #expect(backend.fixedVolumeSent.isEmpty)
    }

    @Test func onlyWhereTheOutputMayHaveAKnob() {
        func device(_ transport: String, capable: Bool = true, network: Bool = false) -> Device {
            Device(uid: "d", key: "d", name: "Out", transport: transport, channels: 2, rates: [48000], nominalRate: 48000, isDefault: false, bitPerfectCapable: capable, network: network)
        }
        for t in ["Usb", "Thunderbolt", "Hdmi", "DisplayPort"] { #expect(device(t).canFixVolume, "\(t)") }
        #expect(!device("BuiltIn").canFixVolume)
        #expect(!device("Bluetooth", capable: false).canFixVolume)
        #expect(!device("Network", network: true).canFixVolume)
    }
}
