// The iPhone's one route, which iOS chooses itself: whatever changes it, the output picked follows,
// and the music is started by one side only, the core or the UI.

import BitSpringCore
import Foundation
import Testing

@testable import BitSpringModel

private func route(_ uid: String, _ transport: String = "Bluetooth", maxDop: Int? = nil) -> Device {
    Device(
        uid: uid, key: uid, name: uid, transport: transport, channels: 2, rates: [48000], nominalRate: 48000,
        isDefault: true, bitPerfectCapable: transport == "Usb", maxDop: maxDop)
}

private let speaker = route("Speaker", "BuiltIn")
private let airPods = route("AirPods")
private let dac = route("Q7", "Usb", maxDop: 256)

@MainActor
@Suite struct RouteTests {
    /// The store on an iPhone whose route is `on`, its first track started there by the UI.
    private func start(on: Device = speaker, settings: [String: JSONValue] = [:]) async -> (PlayerStore, FakeBackend, UiSettings) {
        let backend = FakeBackend(scene: .bitPerfect, platform: .iPhone)
        backend.relist([on])
        let settings = UiSettings(values: settings)
        let store = PlayerStore(api: PlayerApi(backend: backend), settings: settings, platform: .iPhone)
        store.adoptQueue(backend.sampleQueue, at: backend.startIndex)
        await store.load().value
        await store.playIndex(0).value
        return (store, backend, settings)
    }

    /// The store waiting to resume at 42 seconds of the second track, nothing loaded.
    private func waiting(on: Device = speaker) async -> (PlayerStore, FakeBackend) {
        let paths = FakeBackend(scene: .bitPerfect, platform: .iPhone).sampleQueue
        let resume = ResumeStore(dir: FileManager.default.temporaryDirectory.appending(path: "route-\(UUID().uuidString)", directoryHint: .isDirectory))
        resume.saveNow(SavedPlace(paths: paths, straight: Array(paths.indices), nextPlace: paths.count, index: 1, position: 42, savedAt: 1000))
        let backend = FakeBackend(scene: .none, platform: .iPhone)
        backend.relist([on])
        let store = PlayerStore(api: PlayerApi(backend: backend), settings: UiSettings(values: [:]), platform: .iPhone, resume: resume)
        await store.load().value
        return (store, backend)
    }

    private func until(_ done: () -> Bool) async {
        for _ in 0..<500 where !done() { try? await Task.sleep(for: .milliseconds(10)) }
        #expect(done())
    }

    /// Long enough for a second start to show.
    private func settled(_ store: PlayerStore) async {
        try? await Task.sleep(for: .milliseconds(250))
        await store.refresh()
    }

    /// Plugged in while music plays: the core moves the track, the UI only follows, whichever of
    /// its two events comes first.
    @Test(arguments: [true, false])
    func pluggedInTheMusicGoesOnWithOneStart(_ outputsFirst: Bool) async {
        let (store, backend, settings) = await start()
        #expect(store.selected == speaker.uid)
        let starts = backend.playFileCalls
        if outputsFirst {
            backend.setOutputs([airPods], arrived: [airPods.uid])
            await until { store.selected == airPods.uid }
            backend.playAnew(on: airPods)
        } else {
            backend.playAnew(on: airPods)
            backend.setOutputs([airPods], arrived: [airPods.uid])
        }
        await until { store.selected == airPods.uid && store.now?.deviceUid == airPods.uid }
        await settled(store)
        #expect(store.playing)
        #expect(store.deviceName == airPods.name)
        #expect(settings.string("device", "") == airPods.uid)
        #expect(backend.playFileCalls == starts)
        #expect(!backend.dspSent.contains { $0.uid == airPods.uid })
    }

    /// The processing kept for that output reaches the core once: told before the core moves the
    /// track, it isn't sent again (each time restarts what plays).
    @Test(arguments: [true, false])
    func itsOwnProcessingIsSentOnce(_ outputsFirst: Bool) async throws {
        var own = DspSettings.defaults
        own.crossfeed = "light"
        let kept = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode([airPods.key: DspEntry(name: airPods.name, settings: own)]))
        let (store, backend, _) = await start(settings: ["dspByDevice": kept])
        if outputsFirst {
            backend.setOutputs([airPods], arrived: [airPods.uid])
            await until { backend.dspSent.last?.uid == airPods.uid }
            backend.playAnew(on: airPods)
        } else {
            backend.playAnew(on: airPods)
            backend.setOutputs([airPods], arrived: [airPods.uid])
        }
        await until { store.now?.deviceUid == airPods.uid && backend.dspSent.last?.uid == airPods.uid }
        await settled(store)
        #expect(backend.dspSent.filter { $0.uid == airPods.uid }.map(\.settings.crossfeed) == ["light"])
        #expect(store.dsp.crossfeed == "light")
        #expect(store.playing)
    }

    /// A DAC whose DSD mode was chosen before: the core is told it without another start, unless
    /// what plays is DSD, which it plays as PCM there until then.
    @Test func aDacsDsdModeIsTold() async {
        let (store, backend, _) = await start(settings: ["dopDevices": .array([.string(dac.key)])])
        let starts = backend.playFileCalls
        backend.setOutputs([dac], arrived: [dac.uid])
        await until { store.selected == dac.uid }
        backend.playAnew(on: dac)
        await until { !backend.dsdWireSent.isEmpty }
        await settled(store)
        #expect(backend.dsdWireSent.map(\.uid) == [dac.uid])
        #expect(backend.dsdWireSent.map(\.dop) == [true])
        #expect(!backend.dspSent.contains { $0.uid == dac.uid })
        #expect(backend.playFileCalls == starts)
        #expect(store.dop)
    }

    /// Pulled out: paused, and loaded once on the route there is now, still paused.
    @Test(arguments: [true, false])
    func pulledOutItWaitsPausedOnTheNextRoute(_ outputsToo: Bool) async {
        let (store, backend, _) = await start(on: airPods)
        let (starts, at) = (backend.playFileCalls, store.position())
        backend.pullOut(to: speaker)
        if outputsToo { backend.setOutputs([speaker]) }
        await until { store.selected == speaker.uid && backend.playFileCalls == starts + 1 && !store.loading }
        await settled(store)
        #expect(backend.playFileCalls == starts + 1)
        #expect(store.status.paused)
        #expect(store.status.error == nil)
        #expect(store.now?.deviceUid == speaker.uid)
        #expect(abs(store.position() - at) < 3)
    }

    /// Something plugged in may look like the output before it going, for a moment: the music the
    /// core then goes on with isn't paused by the UI.
    @Test func whatTheCoreGoesOnWithIsLeftAlone() async {
        let (store, backend, _) = await start()
        let starts = backend.playFileCalls
        backend.pullOut(to: airPods)
        await until { store.status.error != nil }
        backend.playAnew(on: airPods)
        await until { store.playing && store.selected == airPods.uid }
        try? await Task.sleep(for: PlayerStore.coreMoves)
        await settled(store)
        #expect(store.playing)
        #expect(store.status.error == nil)
        #expect(backend.playFileCalls == starts)
    }

    /// Paused by the listener, the output given back: the new route is picked and nothing starts.
    @Test func pausedNothingStarts() async {
        let (store, backend, _) = await start()
        await store.togglePause().value
        let starts = backend.playFileCalls
        backend.setOutputs([airPods], arrived: [airPods.uid])
        await until { store.selected == airPods.uid }
        await settled(store)
        #expect(store.status.paused)
        #expect(backend.playFileCalls == starts)
    }

    /// The AirPods connected with nothing loaded: Play goes there.
    @Test func withNothingLoadedPlayGoesToTheNewRoute() async {
        let (store, backend) = await waiting()
        #expect(store.selected == speaker.uid)
        backend.setOutputs([airPods], arrived: [airPods.uid])
        await until { store.selected == airPods.uid }
        #expect(backend.playFileCalls == 0)
        #expect(store.waiting != nil)
        await store.togglePause().value
        #expect(backend.playFileCalls == 1)
        #expect(store.now?.deviceUid == airPods.uid)
        #expect(store.playing)
    }

    /// The same with no word of it: Play finds the route there is now.
    @Test func aRouteNobodyToldOfIsFoundByPlay() async {
        let (store, backend) = await waiting()
        backend.relist([airPods])
        await store.togglePause().value
        #expect(store.selected == airPods.uid)
        #expect(store.now?.deviceUid == airPods.uid)
        #expect(store.playing)
        #expect(store.error == nil)
        #expect(store.position() >= 42 && store.position() < 44)
        // No route at all: said, and asked once more only.
        let (other, none) = await waiting()
        none.relist([])
        await other.togglePause().value
        #expect(other.error?.cause.code == "deviceNotFound")
        #expect(other.waiting != nil)
    }

    /// Pulled out while the track opens: loaded for the speaker, and not a sound from it until Play.
    @Test func pulledOutWhileATrackOpensItWaitsPaused() async {
        let (store, backend) = await waiting(on: airPods)
        backend.pullOutWhileOpening(leaving: speaker)
        await store.togglePause().value
        #expect(store.selected == speaker.uid)
        await settled(store)
        #expect(!store.playing)
        #expect(store.error == nil)
        #expect(store.position() >= 42 && store.position() < 44)
        await store.togglePause().value
        #expect(store.playing)
        #expect(store.now?.deviceUid == speaker.uid)
    }

    /// The app comes to the front: the route is read again.
    @Test func comingToTheFrontReadsTheRoute() async {
        let (store, backend) = await waiting()
        backend.relist([airPods])
        let seen = Task { await store.whileVisible() }
        await until { store.selected == airPods.uid }
        #expect(backend.playFileCalls == 0)
        seen.cancel()
        await seen.value
    }

    /// The Mac's switch is not the iPhone's: iOS plays on by itself what played, and nothing else.
    @Test func theMacsSwitchDoesNothingHere() async {
        let (store, backend) = await waiting()
        store.switchPlayOnPlug(true)
        backend.setOutputs([airPods], arrived: [airPods.uid])
        await until { store.selected == airPods.uid }
        await settled(store)
        #expect(backend.playFileCalls == 0)
    }

    /// Play on the lock screen as the queue has ended, the core still holding the output.
    @Test func resumeStartsAQueueThatHasEnded() async {
        let (store, backend, _) = await start()
        await store.playIndex(4).value
        await store.seek(205).value
        await store.refresh()
        #expect(store.status.active && store.status.finished)
        let starts = backend.playFileCalls
        backend.remote("resume")
        await until { store.playing }
        await settled(store)
        #expect(backend.playFileCalls == starts + 1)
        #expect(store.index == 4)
        // Paused, it only goes on; playing already, nothing.
        await store.togglePause().value
        backend.remote("resume")
        await until { store.playing }
        backend.remote("resume")
        await settled(store)
        #expect(store.playing)
        #expect(backend.playFileCalls == starts + 1)
    }
}
