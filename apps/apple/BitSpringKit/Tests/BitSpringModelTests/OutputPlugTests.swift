// Outputs plugged in and pulled out on a Mac: what takes the sound, what doesn't, and what
// happens to the music (the Windows app's OutputPlugTests.cs asks the same).

import BitSpringCore
import Foundation
import Testing

@testable import BitSpringModel

private func output(_ uid: String, _ transport: String, rate: Double = 48000, isDefault: Bool = false, network: Bool = false) -> Device {
    Device(
        uid: uid, key: uid, name: uid, transport: transport, channels: 2, rates: [44100, 48000, 192000], nominalRate: rate,
        isDefault: isDefault, bitPerfectCapable: true, network: network)
}

private let speakers = output("BuiltInSpeakerDevice", "BuiltIn", isDefault: true)
private let jack = output("BuiltInHeadphoneOutputDevice", "BuiltIn")
private let dac = output("usb:fiio-q7", "Usb")
private let airPods = output("bt:airpods", "Bluetooth")
private let display = output("hdmi:display", "Hdmi")
private let wiim = output("upnp:wiim", "Network", rate: 0, network: true)

@Suite struct OutputPlugRules {
    private func taken(_ arrived: Device..., from selected: Device, beside: [Device] = []) -> Device? {
        pluggedOutput(arrived.map(\.uid), devices: [selected] + beside + arrived, selected: selected.uid)
    }

    @Test func dacsAndHeadphonesTakeTheSound() {
        #expect(taken(dac, from: speakers) == dac)
        #expect(taken(jack, from: speakers) == jack)
        #expect(taken(airPods, from: speakers) == airPods)
        #expect(taken(dac, from: airPods) == dac)
        #expect(taken(dac, from: display) == dac)
        #expect(taken(output("usb:other", "Usb"), from: dac)?.uid == "usb:other")
    }

    @Test func aWireComesBeforeBluetooth() {
        #expect(taken(airPods, from: dac) == nil)
        #expect(taken(airPods, from: jack) == nil)
        #expect(taken(airPods, from: display) == nil)
        #expect(taken(airPods, dac, from: speakers) == dac)
    }

    @Test func displaysAndTheMacsOwnSpeakersDoNot() {
        #expect(taken(display, from: speakers) == nil)
        #expect(taken(output("airplay", "AirPlay"), from: speakers) == nil)
        #expect(taken(output("blackhole", "Virtual"), from: speakers) == nil)
        #expect(taken(speakers, from: display) == nil)
        // A headset in a call: its voice channel.
        #expect(taken(output("bt:headset", "Bluetooth", rate: 16000), from: speakers) == nil)
    }

    @Test func whatWasSetUpOnPurposeStays() {
        #expect(taken(dac, from: wiim) == nil)
        #expect(taken(dac, from: output("blackhole", "Virtual")) == nil)
        #expect(taken(dac, from: output("multi", "Aggregate")) == nil)
        #expect(taken(dac, from: output("airplay", "AirPlay")) == nil)
    }

    @Test func ofADevicesOutputsTheSystemsChoice() {
        let line = output("usb:x:line", "Usb")
        let phones = output("usb:x:phones", "Usb", isDefault: true)
        #expect(taken(line, phones, from: speakers) == phones)
    }

    @Test func notListedYetIsNothing() {
        #expect(pluggedOutput([dac.uid], devices: [speakers], selected: speakers.uid) == nil)
        #expect(pluggedOutput([], devices: [speakers, dac], selected: speakers.uid) == nil)
    }
}

@MainActor
@Suite struct OutputPlugTests {
    /// The store over the stand-in with `outputs` listed, playing on `selected`.
    private func start(_ outputs: [Device], on selected: Device) async -> (PlayerStore, FakeBackend, UiSettings) {
        let backend = FakeBackend(scene: .bitPerfect, platform: .mac)
        backend.setOutputs(outputs)
        let settings = UiSettings(values: ["device": .string(selected.uid)])
        let store = PlayerStore(api: PlayerApi(backend: backend), settings: settings, platform: .mac)
        store.adoptQueue(backend.sampleQueue, at: backend.startIndex)
        await store.load().value
        return (store, backend, settings)
    }

    /// Wait for `done` (at most 5 s).
    private func until(_ done: () -> Bool) async {
        for _ in 0..<500 where !done() { try? await Task.sleep(for: .milliseconds(10)) }
        #expect(done())
    }

    @Test func theMusicMovesToADacPluggedIn() async {
        let (store, backend, settings) = await start([speakers], on: speakers)
        let at = store.position()
        backend.setOutputs([speakers, dac], arrived: [dac.uid])
        await until { store.selected == dac.uid && backend.playFileCalls == 1 && !store.loading }
        #expect(store.playing)
        #expect(store.index == 0)
        #expect(abs(store.position() - at) < 3)
        #expect(settings.string("device", "") == dac.uid)
        #expect(backend.dspSent.last?.uid == dac.uid)
    }

    @Test func pausedItStaysPaused() async {
        let (store, backend, _) = await start([speakers], on: speakers)
        await store.togglePause().value
        backend.setOutputs([speakers, dac], arrived: [dac.uid])
        await until { store.selected == dac.uid && backend.playFileCalls == 1 && !store.loading }
        #expect(store.status.paused)
    }

    @Test func aDacPulledOutPausesAndIsPickedAgain() async {
        let (store, backend, _) = await start([speakers, dac], on: dac)
        #expect(store.playing)
        backend.setOutputs([speakers])
        await until { store.selected == speakers.uid && backend.playFileCalls == 1 && !store.loading }
        #expect(store.status.paused)
        // Back after a moment (no plug): picked again, still paused.
        backend.setOutputs([speakers, dac])
        await until { store.selected == dac.uid && backend.playFileCalls == 2 && !store.loading }
        #expect(store.status.paused)
    }

    @Test func anotherOutputPickedMeanwhileStays() async {
        let (store, backend, _) = await start([speakers, display, dac], on: dac)
        backend.setOutputs([speakers, display])
        await until { store.selected == speakers.uid }
        store.pickDevice(display.uid)
        backend.setOutputs([speakers, display, dac])
        await store.outputsChanged([]).value
        #expect(store.selected == display.uid)
    }

    @Test func backAfterAMomentTakesNothingFromTheSpeakers() async {
        let (store, backend, _) = await start([speakers, dac], on: speakers)
        backend.setOutputs([speakers])
        await store.outputsChanged([]).value
        backend.setOutputs([speakers, dac])
        await store.outputsChanged([]).value
        #expect(store.selected == speakers.uid)
        #expect(store.playing)
        #expect(backend.playFileCalls == 0)
    }

    @Test func pulledOutDuringABlindTestTheMusicWaitsPaused() async {
        let (store, backend, _) = await start([speakers, dac], on: dac)
        let abx = AbxStore(api: PlayerApi(backend: backend), player: store)
        abx.start(AbxRequest(kind: .processing, a: store.now!.path, title: "Test"))
        backend.setOutputs([speakers])
        await store.outputsChanged([]).value
        #expect(store.selected == dac.uid)
        #expect(backend.playFileCalls == 0)
        await abx.close().value
        #expect(store.selected == speakers.uid)
        await store.refresh()
        #expect(!store.playing)
    }

    @Test func withNoOutputLeftTheOneThatWentStaysPicked() async {
        let (store, backend, settings) = await start([dac], on: dac)
        backend.setOutputs([])
        await until { store.status.paused }
        #expect(store.selected == dac.uid)
        #expect(settings.string("device", "") == dac.uid)
        // Another one turns up: the track is taken there, with its own processing.
        backend.setOutputs([speakers], arrived: [speakers.uid])
        await until { store.selected == speakers.uid && backend.playFileCalls == 1 && !store.loading }
        #expect(store.status.paused)
        #expect(backend.dspSent.last?.uid == speakers.uid)
    }

    @Test func ofADacsOutputsTheOneLeftBehindIsPickedAgain() async {
        let line = output("usb:x:line", "Usb")
        let phones = output("usb:x:phones", "Usb", isDefault: true)
        let (store, backend, _) = await start([speakers, line, phones], on: line)
        backend.setOutputs([speakers])
        await until { store.selected == speakers.uid }
        backend.setOutputs([speakers, line, phones])
        await store.outputsChanged([line.uid, phones.uid]).value
        #expect(store.selected == line.uid)
    }

    @Test func backButListedLateItIsStillPickedAgain() async {
        let (store, backend, _) = await start([speakers, dac], on: dac)
        backend.setOutputs([speakers])
        await until { store.selected == speakers.uid }
        let change = store.outputsChanged([])
        try? await Task.sleep(for: .milliseconds(100))
        backend.relist([speakers, dac])
        await change.value
        #expect(store.selected == dac.uid)
    }

    @Test func aDacThatWontOpenLeavesTheMusicWhereItWas() async {
        let (store, backend, settings) = await start([speakers], on: speakers)
        let at = store.position()
        backend.wontOpen([dac.uid])
        backend.setOutputs([speakers, dac])
        await store.outputsChanged([dac.uid]).value
        await store.refresh()
        #expect(store.selected == speakers.uid)
        #expect(settings.string("device", "") == speakers.uid)
        #expect(store.playing)
        #expect(store.error == nil)
        #expect(abs(store.position() - at) < 3)
    }

    @Test func aDacBackButTakenLeavesTheMusicOnTheStandIn() async {
        let (store, backend, settings) = await start([speakers, dac], on: dac)
        backend.setOutputs([speakers])
        await until { store.selected == speakers.uid && backend.playFileCalls == 1 && !store.loading }
        await store.togglePause().value
        #expect(store.playing)
        // Another app took the DAC as it came back.
        backend.wontOpen([dac.uid])
        backend.setOutputs([speakers, dac])
        await until { backend.playFileCalls == 3 && !store.loading }
        await store.refresh()
        #expect(store.selected == speakers.uid)
        #expect(settings.string("device", "") == speakers.uid)
        #expect(store.playing)
        #expect(store.error == nil)
    }

    @Test func exclusiveAccessChangedWhileATrackOpensIsNotLost() async {
        let (store, backend, _) = await start([speakers], on: speakers)
        let was = store.exclusive
        backend.holdOpening()
        let opening = store.playIndex(1)
        await until { backend.exclusiveSent == [was] }
        store.pickExclusive(!was)
        try? await Task.sleep(for: .milliseconds(100))
        #expect(backend.exclusiveSent == [was])
        backend.letOpen()
        await opening.value
        await until { backend.exclusiveSent == [was, !was] && !store.loading }
        #expect(store.index == 1)
        #expect(store.playing)
    }

    @Test func aHeadsetIsPickedAgainOnceItsCallIsOver() async {
        let (store, backend, _) = await start([speakers, airPods], on: airPods)
        backend.setOutputs([speakers])
        await until { store.selected == speakers.uid }
        // (The looks that follow every change are over: only the one after a call is left.)
        await store.outputsChanged([]).value
        try? await Task.sleep(for: .milliseconds(200))
        backend.relist([speakers, output(airPods.uid, "Bluetooth", rate: 16000)])
        await store.refreshDevices()
        #expect(store.selected == speakers.uid)
        // The call ends: nothing says so, no output came or went.
        backend.relist([speakers, airPods])
        await until { store.selected == airPods.uid }
    }

    @Test func aNetworkPlayerNeverStandsIn() async {
        let (store, backend, _) = await start([dac, wiim], on: dac)
        backend.setOutputs([wiim])
        await until { store.status.paused }
        await store.refreshDevices()
        #expect(store.selected == dac.uid)
        #expect(backend.playFileCalls == 0)
    }

    @Test func aHeadsetBackInACallWaits() async {
        let (store, backend, _) = await start([speakers, airPods], on: airPods)
        backend.setOutputs([speakers])
        await until { store.selected == speakers.uid }
        backend.relist([speakers, output(airPods.uid, "Bluetooth", rate: 16000)])
        await store.refreshDevices()
        #expect(store.selected == speakers.uid)
        backend.relist([speakers, airPods])
        await store.refreshDevices()
        #expect(store.selected == airPods.uid)
    }

    @Test func aListThatCouldntBeReadIsAskedForAgain() async {
        let (store, backend, _) = await start([speakers, dac], on: dac)
        backend.refuse("list_devices")
        backend.setOutputs([speakers])
        try? await Task.sleep(for: .milliseconds(200))
        #expect(store.selected == dac.uid)
        backend.refuse("list_devices", false)
        await until { store.selected == speakers.uid }
    }

    @Test func aBlindTestBegunDuringTheSwitchKeepsThePlayer() async {
        let (store, backend, _) = await start([speakers, dac], on: speakers)
        store.pickDevice(dac.uid)
        store.handOver(true)
        try? await Task.sleep(for: .milliseconds(200))
        #expect(backend.playFileCalls == 0)
    }
}
