// Bit-perfect mode, per output (Android's BitPerfectModeTest.kt, for the Mac's and the iPhone's
// outputs): which outputs can have it and why the others can't, the core told before anything
// plays and on every change, and the Mac's exclusive access coming and going with it.

import Foundation
import Testing

@testable import BitSpringModel

private func device(_ transport: String, _ name: String = "Out", capable: Bool = true, network: Bool = false) -> Device {
    Device(
        uid: "\(transport):\(name)", key: "\(transport):\(name)", name: name, transport: transport, channels: 2, rates: [48000],
        nominalRate: 48000, isDefault: true, bitPerfectCapable: capable, network: network
    )
}

@MainActor
private func macStore(_ scene: DemoScene = .bitPerfect, settings: UiSettings = UiSettings(values: [:])) async -> (PlayerStore, FakeBackend) {
    let backend = FakeBackend(scene: scene, platform: .mac)
    let store = PlayerStore(api: PlayerApi(backend: backend), settings: settings, platform: .mac)
    store.adoptQueue(backend.sampleQueue, at: backend.startIndex)
    await store.load().value
    return (store, backend)
}

@MainActor
@Suite struct BitPerfectModeTests {
    @Test func aMacsOwnOutputsAndNetworkPlayersCanHaveIt() {
        // Exclusive access wherever the engine says the transport can be bit-perfect.
        for t in ["Usb", "BuiltIn", "Hdmi", "DisplayPort", "Thunderbolt", "Other(1735287148)"] {
            #expect(bitPerfectOffer(device(t), platform: .mac) == .exclusive, "\(t)")
        }
        #expect(bitPerfectOffer(device("Network", "Living room", network: true), platform: .mac) == .network)
        #expect(BitPerfectOffer.exclusive.possible && BitPerfectOffer.network.possible)
        #expect(BitPerfectOffer.exclusive.textKey == "bp.help.exclusive")
    }

    @Test func aMacSaysWhyNot() {
        #expect(bitPerfectOffer(device("Bluetooth", "AirPods", capable: false), platform: .mac) == .bluetooth)
        #expect(bitPerfectOffer(device("AirPlay", "Apple TV", capable: false), platform: .mac) == .airplay)
        #expect(bitPerfectOffer(device("Aggregate", "Studio", capable: false), platform: .mac) == .virtual)
        #expect(bitPerfectOffer(device("Virtual", "BlackHole", capable: false), platform: .mac) == .virtual)
        #expect(bitPerfectOffer(nil, platform: .mac) == .none)
        #expect(bitPerfectOffer(device("Usb", capable: false), platform: .mac) == .none)
        #expect(BitPerfectOffer.virtual.textKey == "bp.no.virtual")
    }

    @Test func anIPhonesUsbDacCanHaveItItsSpeakerCant() {
        // iOS names a USB DAC's port after its jack: USB, the headphones.
        #expect(bitPerfectOffer(device("Usb", "FiiO Q7"), platform: .iPhone) == .phone)
        #expect(bitPerfectOffer(device("BuiltIn", "FiiO Q7"), platform: .iPhone) == .phone)
        // Every port the engine doesn't know, CarPlay as well as a line out: nothing promised.
        #expect(bitPerfectOffer(device("Other(0)", "CarPlay"), platform: .iPhone) == .none)
        #expect(bitPerfectOffer(device("Other(0)", "Line Out"), platform: .iPhone) == .none)
        // The engine names the speaker "Speaker" (ios_out.rs current_route).
        #expect(bitPerfectOffer(device("BuiltIn", "Speaker", capable: false), platform: .iPhone) == .phoneSpeaker)
        #expect(bitPerfectOffer(device("BuiltIn", " Speaker "), platform: .iPhone) == .phoneSpeaker)
        #expect(bitPerfectOffer(device("Bluetooth", "AirPods"), platform: .iPhone) == .bluetooth)
        #expect(bitPerfectOffer(device("AirPlay", "Living room"), platform: .iPhone) == .airplay)
        #expect(bitPerfectOffer(device("Hdmi", "TV"), platform: .iPhone) == .hdmi)
        #expect(bitPerfectOffer(nil, platform: .iPhone) == .none)
        #expect(BitPerfectOffer.phone.textKey == "bp.help.phone")
        #expect(BitPerfectOffer.phoneSpeaker.textKey == "bp.no.phoneSpeaker")
    }

    @Test func everySentenceIsTranslated() {
        for offer in BitPerfectOffer.allCases {
            #expect(english.has(offer.textKey), "\(offer.textKey)")
        }
        for key in ["bp.title", "bp.bypassed", "bp.bypassedNothing", "bp.bypassedKept", "bp.turnOff", "bp.signalHint"] {
            #expect(english.has(key), "\(key)")
        }
    }

    @Test func theCoreHasTheSavedOutputsBeforeAnythingPlays() async {
        let settings = UiSettings(values: ["bitPerfectOutputs": .array([.string("usb:fiio-q7")])])
        let (store, backend) = await makeStore(settings: settings)
        #expect(backend.bitPerfectSent.first?.keys == ["usb:fiio-q7"])
        #expect(store.bitPerfectMode)
        // The header says nothing plays processed, whatever is kept for the output.
        #expect(store.enhancerStateKeys == ["enh.off"])
        #expect(!store.offersBitPerfectMode)
    }

    @Test func turningItOnPassesTheProcessingByInPlace() async {
        let settings = UiSettings(values: [:])
        let (store, backend) = await makeStore(.processed, settings: settings)
        #expect(store.now?.signal.eq != nil)
        #expect(store.offersBitPerfectMode)
        let rev = store.now?.rev
        await store.setBitPerfectMode(true).value
        #expect(store.bitPerfectMode)
        #expect(settings.stringList("bitPerfectOutputs") == ["usb:fiio-q7"])
        #expect(backend.bitPerfectSent.last?.keys == ["usb:fiio-q7"])
        #expect(backend.bitPerfectSent.last?.restart == true)
        // The same track, on without its EQ; the EQ kept for when the mode is off.
        #expect(store.now?.rev == rev)
        #expect(store.now?.signal.eq == nil)
        #expect(store.eqName != nil)
        await store.setBitPerfectMode(false).value
        #expect(!store.bitPerfectMode)
        #expect(settings.stringList("bitPerfectOutputs").isEmpty)
        #expect(store.now?.signal.eq != nil)
    }

    @Test func theEqualizerSaysTheModePassesItBy() async {
        let (eq, player, _) = await makeEq()
        #expect(eq.heard && !eq.bypassedByMode)
        await player.setBitPerfectMode(true).value
        // The switch stays on (the preset is the output's still), but nothing of it is heard.
        #expect(eq.bound && !eq.heard && eq.bypassedByMode)
        await player.setBitPerfectMode(false).value
        #expect(eq.heard && !eq.bypassedByMode)
    }

    @Test func theWayToTheModeOnlyWhileSomethingPlays() async {
        let (store, _) = await makeStore(.processed)
        #expect(store.hasLiveSignal && store.offersBitPerfectMode)
        // At a start that comes back to a kept place, the track shown is a stand-in (no signal
        // yet, so not bit-perfect): nothing plays to offer the mode for.
        let paths = FakeBackend(scene: .bitPerfect, platform: .iPhone).sampleQueue
        let dir = FileManager.default.temporaryDirectory.appending(path: "bp-waiting-\(UUID().uuidString)", directoryHint: .isDirectory)
        let resume = ResumeStore(dir: dir)
        resume.save(SavedPlace(paths: paths, straight: Array(paths.indices), nextPlace: paths.count, index: 1, position: 42, savedAt: 1000))
        resume.flush()
        let waiting = PlayerStore(api: PlayerApi(backend: FakeBackend(scene: .none, platform: .iPhone)), settings: UiSettings(values: [:]), platform: .iPhone, resume: ResumeStore(dir: dir))
        await waiting.load().value
        #expect(waiting.now != nil && waiting.waiting != nil)
        #expect(bitPerfectOffer(waiting.picked, platform: .iPhone).possible)
        #expect(!waiting.offersBitPerfectMode)
    }

    @Test func notOnAnIPhonesSpeaker() async {
        let (store, backend) = await makeStore()
        store.pickDevice("builtin:speaker")
        let sends = backend.bitPerfectSent.count
        await store.setBitPerfectMode(true).value
        #expect(!store.bitPerfectMode)
        #expect(backend.bitPerfectSent.count == sends)
    }

    @Test func onAMacItTakesTheOutputForItself() async {
        let settings = UiSettings(values: ["exclusive": .bool(false)])
        let (store, backend) = await macStore(.processed, settings: settings)
        #expect(!store.exclusive)
        await store.setBitPerfectMode(true).value
        #expect(store.bitPerfectMode)
        #expect(store.exclusive)
        #expect(settings.bool("exclusive", false))
        // Restarted once, by the switch to exclusive access: not by the mode first.
        #expect(backend.bitPerfectSent.last?.restart == false)
        // Exclusive access off: the Mac's own outputs leave the mode, a network player's stays.
        await store.setBitPerfectMode(false).value
        await store.setBitPerfectMode(true).value
        #expect(store.bitPerfectMode)
        store.pickExclusive(false)
        #expect(!store.bitPerfectMode)
        #expect(settings.stringList("bitPerfectOutputs").isEmpty)
    }

    @Test func aMacKeepsANetworkPlayersModeWithoutExclusiveAccess() async {
        let saved: JSONValue = .array([.string("upnp:living-room"), .string("usb:fiio-q7")])
        let settings = UiSettings(values: ["exclusive": .bool(false), "bitPerfectOutputs": saved])
        let (store, backend) = await macStore(settings: settings)
        // (A Mac's own output saved in the mode without exclusive access: the app stopped
        // between the two.)
        #expect(store.bitPerfectOutputs == ["upnp:living-room"])
        #expect(settings.stringList("bitPerfectOutputs") == ["upnp:living-room"])
        #expect(backend.bitPerfectSent.first?.keys == ["upnp:living-room"])
        store.pickExclusive(true)
        store.pickExclusive(false)
        #expect(store.bitPerfectOutputs == ["upnp:living-room"])
    }

    @Test func aBackupsStoresAreCheckedByTheCoresReaders() async {
        let (store, _) = await makeStore()
        let good = SettingsBackup.Backup(app: "1", files: ["playlists.json": "[]", "eq.json": "{}", "ui-settings.json": "{}"], folders: nil, skipped: [])
        #expect(await store.backupReads(good))
        let bad = SettingsBackup.Backup(app: "1", files: ["playlists.json": "{}"], folders: nil, skipped: [])
        #expect(!(await store.backupReads(bad)))
        // (None of a store: nothing to check.)
        let none = SettingsBackup.Backup(app: "1", files: ["eq.json": String?.none], folders: nil, skipped: [])
        #expect(await store.backupReads(none))
    }
}
