// The player's store on the stand-in core: the keys do what the web UI's and Android's do, and
// the settings they change are kept under the web UI's names.

import BitSpringCore
import Foundation
import Testing

@testable import BitSpringModel

@MainActor
func makeStore(_ scene: DemoScene = .bitPerfect, settings: UiSettings = UiSettings(values: [:])) async -> (PlayerStore, FakeBackend) {
    let backend = FakeBackend(scene: scene, platform: .iPhone)
    let store = PlayerStore(api: PlayerApi(backend: backend), settings: settings)
    store.adoptQueue(backend.sampleQueue, at: backend.startIndex)
    await store.load().value
    return (store, backend)
}

@MainActor
@Suite struct PlayerStoreTests {
    @Test func loadsWhatPlays() async {
        let (store, _) = await makeStore()
        #expect(store.now?.title == "I. Allegro")
        #expect(store.index == 0)
        #expect(store.queue.count == 5)
        #expect(store.playing)
        #expect(store.devices.map(\.name) == ["FiiO Q7", "Speaker"])
        // Nothing picked before: the system's default.
        #expect(store.selected == "usb:fiio-q7")
        #expect(store.deviceName == "FiiO Q7")
        #expect(store.signal == .bitPerfect)
        #expect(store.position() >= 74)
        #expect(store.label(of: store.queue[1]) == "II. Adagio")
    }

    @Test func playAndPause() async {
        let (store, _) = await makeStore()
        await store.togglePause().value
        #expect(store.status.paused)
        #expect(!store.playing)
        let at = store.position()
        try? await Task.sleep(for: .milliseconds(50))
        #expect(store.position() == at)
        await store.togglePause().value
        #expect(store.playing)
    }

    @Test func nextAndPrevious() async {
        let (store, _) = await makeStore()
        await store.next().value
        #expect(store.index == 1)
        #expect(store.now?.title == "II. Adagio")
        #expect(store.signal == .processed)
        // At the start of a track, previous is the track before.
        await store.previous().value
        #expect(store.index == 0)
        // Past its first 3 seconds, previous goes back to the start of the track.
        await store.seek(60).value
        await store.previous().value
        #expect(store.index == 0)
        #expect(store.position() < 1)
        // The last track: next does nothing unless the queue repeats.
        await store.playIndex(4).value
        #expect(!store.canNext)
        await store.next().value
        #expect(store.index == 4)
        store.cycleRepeat()
        #expect(store.canNext)
        await store.next().value
        #expect(store.index == 0)
    }

    @Test func shuffleKeepsThePlayingTrackAndComesBack() async {
        let settings = UiSettings(values: [:])
        let (store, _) = await makeStore(settings: settings)
        await store.next().value
        let before = store.queue
        let playing = store.queue[store.index]
        await store.toggleShuffle().value
        #expect(store.shuffle)
        #expect(settings.bool("shuffle", false))
        #expect(store.index == 0)
        #expect(store.queue[0] == playing)
        #expect(Set(store.queue) == Set(before))
        await store.toggleShuffle().value
        #expect(!store.shuffle)
        #expect(store.queue == before)
        #expect(store.queue[store.index] == playing)
    }

    @Test func repeatCyclesAndIsKept() async {
        let settings = UiSettings(values: ["repeat": .string("one")])
        let (store, _) = await makeStore(settings: settings)
        #expect(store.repeatMode == "one")
        store.cycleRepeat()
        #expect(store.repeatMode == "off")
        store.cycleRepeat()
        #expect(store.repeatMode == "all")
        #expect(settings.string("repeat", "") == "all")
    }

    @Test func favourite() async {
        let (store, _) = await makeStore()
        #expect(store.canMark)
        #expect(!store.isFavorite)
        await store.toggleFavorite().value
        #expect(store.isFavorite)
        await store.marks.load()
        #expect(store.isFavorite)
        await store.toggleFavorite().value
        #expect(!store.isFavorite)
    }

    @Test func queueEdits() async {
        let (store, _) = await makeStore()
        await store.playIndex(2).value
        let playing = store.queue[2]
        // Dragging an entry from before the playing one to the end: the playing one stays playing.
        store.move(from: [0], to: 5)
        #expect(store.queue[store.index] == playing)
        #expect(store.index == 1)
        // Taking out an entry after it changes nothing; taking out the playing one stops.
        store.remove(at: 3)
        #expect(store.queue.count == 4)
        #expect(store.now != nil)
        store.remove(at: store.index)
        #expect(store.now == nil)
        #expect(store.index == -1)
    }

    @Test func nothingPlayingStartsTheQueueOnPlay() async {
        let (store, backend) = await makeStore(.none)
        #expect(store.now == nil)
        #expect(store.signal == .none)
        #expect(!store.canMark)
        store.adoptQueue(FakeBackend(scene: .bitPerfect, platform: .iPhone).sampleQueue, at: -1)
        await store.togglePause().value
        #expect(store.now?.title == "I. Allegro")
        _ = backend
    }

    @Test func queueAdvanceError() async {
        let (store, _) = await makeStore(.advance)
        #expect(store.now == nil)
        #expect(store.index == 2)
        #expect(store.error == UiError(key: "err.play", name: "III. Scherzo", cause: EngineError(code: "formatRefused")))
        let line = english.errorLine(store.error!)
        #expect(line == "Couldn't play “III. Scherzo”: the device doesn't accept this format")
        let r = Readout(now: store.now, status: store.status, deviceName: store.deviceName, playerError: line, strings: english)
        #expect(r.tone == .alarm)
        #expect(r.verdict == line)
    }

    /// The Mac: Play after a long pause, another app on the DAC by then. It says why and keeps the
    /// place; once the DAC is free Play goes on there, and nothing speaks of the refusal any more.
    @Test func playRefusedAfterALongPauseIsForgottenOnceItPlays() async throws {
        let (store, backend) = await makeStore()
        await store.togglePause().value
        let at = store.position()
        let uid = try #require(store.now?.deviceUid)
        backend.releasePaused()
        backend.wontOpen([uid])
        await store.togglePause().value
        await store.refresh()
        #expect(store.error?.key == "err.play")
        #expect(store.error?.cause.code == "deviceBusy")
        #expect(store.status.paused)
        #expect(store.now != nil)
        #expect(store.position() == at)
        backend.wontOpen([])
        await store.togglePause().value
        await store.refresh()
        #expect(store.playing)
        #expect(store.error == nil)
    }

    @Test func pickingAnOutputContinuesThere() async {
        let settings = UiSettings(values: [:])
        let (store, _) = await makeStore(settings: settings)
        store.pickDevice("builtin:speaker")
        #expect(settings.string("device", "") == "builtin:speaker")
        #expect(store.device?.name == "Speaker")
        store.pickExclusive(false)
        #expect(settings.bool("exclusive", true) == false)
    }

    /// iPhone: AirPods put away in a long pause, then Play from the lock screen: the core goes on
    /// where iOS plays now, and that output is the one picked, without starting the track again.
    @Test func theRouteTheCorePlaysOnIsPicked() async throws {
        let backend = FakeBackend(scene: .bitPerfect, platform: .iPhone)
        let settings = UiSettings(values: [:])
        let store = PlayerStore(api: PlayerApi(backend: backend), settings: settings, platform: .iPhone)
        store.adoptQueue(backend.sampleQueue, at: backend.startIndex)
        await store.load().value
        await store.togglePause().value
        #expect(store.selected == "usb:fiio-q7")
        let speaker = try #require(store.devices.first { $0.uid == "builtin:speaker" })
        let started = backend.playFileCalls
        let sent = backend.dspSent.count
        backend.playAnew(on: speaker)
        for _ in 0..<200 where store.selected != speaker.uid { try? await Task.sleep(for: .milliseconds(10)) }
        #expect(store.selected == speaker.uid)
        #expect(store.device?.name == "Speaker")
        #expect(settings.string("device", "") == speaker.uid)
        try? await Task.sleep(for: .milliseconds(100))
        #expect(store.playing)
        // It plays there already: neither started nor given settings again.
        #expect(backend.playFileCalls == started)
        #expect(backend.dspSent.count == sent)
    }

    /// The same with processing kept for that output by an earlier start: the core gets it, once.
    @Test func theRouteTheCorePlaysOnGetsItsOwnProcessing() async throws {
        let backend = FakeBackend(scene: .bitPerfect, platform: .iPhone)
        var own = DspSettings.defaults
        own.crossfeed = "light"
        let settings = UiSettings(values: [:])
        settings.put("dspByDevice", encoding: ["builtin:speaker": DspEntry(name: "Speaker", settings: own)])
        let store = PlayerStore(api: PlayerApi(backend: backend), settings: settings, platform: .iPhone)
        store.adoptQueue(backend.sampleQueue, at: backend.startIndex)
        await store.load().value
        let speaker = try #require(store.devices.first { $0.uid == "builtin:speaker" })
        await store.togglePause().value
        let sent = backend.dspSent.count
        backend.playAnew(on: speaker)
        for _ in 0..<200 where backend.dspSent.count == sent { try? await Task.sleep(for: .milliseconds(10)) }
        try? await Task.sleep(for: .milliseconds(100))
        #expect(backend.dspSent.count == sent + 1)
        #expect(backend.dspSent.last?.uid == speaker.uid)
        #expect(backend.dspSent.last?.settings.crossfeed == "light")
    }

    /// The same with Play pressed in the app: its own look finds the new route, not the poll's.
    @Test func theRouteFoundByPlayItselfIsPicked() async throws {
        let backend = FakeBackend(scene: .bitPerfect, platform: .iPhone)
        let store = PlayerStore(api: PlayerApi(backend: backend), settings: UiSettings(values: [:]), platform: .iPhone)
        store.adoptQueue(backend.sampleQueue, at: backend.startIndex)
        await store.load().value
        await store.togglePause().value
        let speaker = try #require(store.devices.first { $0.uid == "builtin:speaker" })
        backend.changeRouteAtPlay(to: speaker)
        await store.togglePause().value
        for _ in 0..<200 where store.selected != speaker.uid { try? await Task.sleep(for: .milliseconds(10)) }
        #expect(store.selected == speaker.uid)
        #expect(store.playing)
    }

    /// Another output of the same name (two pairs of the same headphones) is another output. The
    /// core plays PCM there until it is told the DSD mode chosen for it, even one the output
    /// before had too: a DSD track then starts again, another needn't.
    @Test(arguments: [DemoScene.bitPerfect, .dsd])
    func anotherOutputOfTheSameNameIsPickedWithItsOwnDsdMode(_ scene: DemoScene) async throws {
        let backend = FakeBackend(scene: scene, platform: .iPhone)
        let settings = UiSettings(values: ["dopDevices": .array([.string("usb:fiio-q7"), .string("usb:fiio-q7-2")])])
        let store = PlayerStore(api: PlayerApi(backend: backend), settings: settings, platform: .iPhone)
        store.adoptQueue(backend.sampleQueue, at: backend.startIndex)
        await store.load().value
        await store.togglePause().value
        var twin = try #require(store.devices.first { $0.uid == "usb:fiio-q7" })
        twin.uid = "usb:fiio-q7-2"
        twin.key = twin.uid
        let sent = backend.dspSent.count
        backend.playAnew(on: twin)
        for _ in 0..<200 where backend.dspSent.count == sent && backend.dsdWireSent.isEmpty { try? await Task.sleep(for: .milliseconds(10)) }
        #expect(store.selected == twin.uid)
        if scene == .dsd {
            #expect(backend.dspSent.count == sent + 1)
            #expect(backend.dspSent.last?.uid == twin.uid)
            #expect(backend.dspSent.last?.dop == true)
            #expect(backend.dsdWireSent.isEmpty)
        } else {
            #expect(backend.dspSent.count == sent)
            #expect(backend.dsdWireSent.map(\.uid) == [twin.uid])
            #expect(backend.dsdWireSent.map(\.dop) == [true])
        }
    }

    @Test func pollingFollowsTheCore() async {
        let (store, _) = await makeStore()
        let watcher = Task { await store.whileVisible() }
        try? await Task.sleep(for: .milliseconds(600))
        #expect(store.status.active)
        watcher.cancel()
        await watcher.value
    }
}

@MainActor
@Suite struct PlayerStoreStartTests {
    /// The first start picks the system's default output without restarting what the core
    /// already plays (here: a track whose output failed, which must keep saying so).
    @Test func firstOutputPickLeavesPlaybackAlone() async {
        let settings = UiSettings(values: [:])
        let (store, _) = await makeStore(.error, settings: settings)
        try? await Task.sleep(for: .milliseconds(100))
        await store.refresh()
        #expect(settings.string("device", "") == "usb:fiio-q7")
        #expect(store.status.error?.code == "deviceUnplugged")
        let r = Readout(now: store.now, status: store.status, deviceName: store.deviceName, strings: english)
        #expect(r.tone == .alarm)
    }
}
