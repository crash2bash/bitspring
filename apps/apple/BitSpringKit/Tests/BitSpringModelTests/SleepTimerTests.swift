// The sleep timer as the core tells of it and as the player shows it (Android's
// SleepTimerTest.kt), and the store's side of it on the stand-in core.

import BitSpringCore
import Foundation
import Observation
import Testing

@testable import BitSpringModel

@Suite struct SleepTimerTests {
    private func status(_ json: String) throws -> Status {
        try JSONDecoder().decode(Status.self, from: Data(json.utf8))
    }

    @Test func theStatusSaysNoneATimeOrTheEndOfTheTrack() throws {
        #expect(try status(#"{"sleep":null}"#).sleep == nil)
        #expect(try status("{}").sleep == nil)
        #expect(try status(#"{"sleep":{"endsAt":1800000,"leftMs":60000}}"#).sleep == SleepTimer(endsAt: 1_800_000))
        #expect(try status(#"{"sleep":{"endsAt":null,"leftMs":null}}"#).sleep == SleepTimer())
    }

    @Test func theTimeLeftReachesZeroOnlyAtTheEnd() {
        let t = SleepTimer(endsAt: 100_000)
        #expect(t.secondsLeft(at: 40_000) == 60)
        #expect(t.secondsLeft(at: 40_001) == 60)
        #expect(t.secondsLeft(at: 41_000) == 59)
        #expect(t.secondsLeft(at: 99_999) == 1)
        #expect(t.secondsLeft(at: 100_000) == 0)
        #expect(t.secondsLeft(at: 500_000) == 0)
        #expect(SleepTimer().secondsLeft(at: 0) == nil)
    }

    /// Looked at each time it changes, no second is skipped or shown twice, down to 0.
    @Test func eachSecondIsShownOnce() {
        for left: Int64 in [2_500, 2_001, 2_999] {
            let t = SleepTimer(endsAt: 10_000 + left)
            let shown = [t.secondsLeft(at: 10_000)] + t.changes(from: 10_000).map { t.secondsLeft(at: 10_000 + $0) }
            #expect(shown == [3, 2, 1, 0])
            // A frame early, the same.
            #expect(t.changes(from: 10_000).map { t.secondsLeft(at: 10_000 + $0 - 17) } == [2, 1, 0])
        }
        #expect(Array(SleepTimer(endsAt: 10_000).changes(from: 10_000)).isEmpty)
        #expect(Array(SleepTimer().changes(from: 10_000)).isEmpty)
    }

    /// The core counts on the same clock, which doesn't go back or stand still.
    @Test func theClockGoesOn() async {
        let before = SleepTimer.clock()
        try? await Task.sleep(for: .milliseconds(20))
        #expect((19...5_000).contains(SleepTimer.clock() - before))
    }

    @Test func inWords() {
        #expect(english.sleepState(nil, left: nil) == nil)
        #expect(english.sleepState(SleepTimer(endsAt: 1), left: 1450) == "The music pauses in 24:10")
        #expect(english.sleepState(SleepTimer(), left: nil) == "The music pauses when the track ends")
    }

    /// What the core's `set_sleep_timer` is sent for each of the three.
    @Test func theCommandSaysMinutesTheEndOfTheTrackOrNeither() async throws {
        let backend = FakeBackend(scene: .bitPerfect, platform: .iPhone)
        let api = PlayerApi(backend: backend)
        try await api.setSleepTimer(minutes: 30)
        try await api.setSleepTimer(endOfTrack: true)
        try await api.setSleepTimer()
        #expect(backend.sleepSent.map(\.minutes) == [30, nil, nil])
        #expect(backend.sleepSent.map(\.endOfTrack) == [false, true, false])
    }
}

@MainActor
@Suite struct SleepTimerStoreTests {
    private func until(_ done: () -> Bool) async {
        for _ in 0..<500 where !done() { try? await Task.sleep(for: .milliseconds(10)) }
        #expect(done())
    }

    @Test func setChosenAnewAndTakenOff() async throws {
        let (store, _) = await makeStore()
        #expect(store.sleep == nil)
        await store.sleepIn(10).value
        let left = try #require(store.sleep?.secondsLeft())
        #expect((598...600).contains(left))
        await store.sleepAfterTrack().value
        #expect(store.sleep == SleepTimer())
        await store.sleepOff().value
        #expect(store.sleep == nil)
    }

    /// The core's own doing, and the UI hears of it with no screen up.
    @Test func theMusicPausesAndTheTimerIsOver() async {
        let (store, backend) = await makeStore()
        await store.sleepIn(30).value
        #expect(store.playing)
        backend.sleepTimeIsUp()
        await until { store.sleep == nil }
        #expect(!store.playing)
        #expect(store.status.active)
        await store.togglePause().value
        #expect(store.playing)
    }

    @Test func atTheTracksEndTheNextOneWaits() async {
        let (store, _) = await makeStore()
        await store.sleepAfterTrack().value
        await store.seek(251).value
        await store.refresh()
        #expect(store.index == 1)
        #expect(store.status.paused)
        #expect(store.sleep == nil)
    }

    /// Whoever shows the timer isn't woken by every poll of the position.
    @Test func aRunningTimerIsSetOnce() async {
        let (store, _) = await makeStore()
        await store.sleepIn(15).value
        final class Woken: @unchecked Sendable { var times = 0 }
        let woken = Woken()
        withObservationTracking { _ = store.sleep } onChange: { woken.times += 1 }
        for _ in 0..<3 { await store.refresh() }
        #expect(woken.times == 0)
        await store.sleepOff().value
        #expect(woken.times == 1)
    }

    @Test func theEndOfATrackNeedsATrack() async {
        let (idle, _) = await makeStore(.none)
        #expect(!idle.canSleepAfterTrack)
        let (store, _) = await makeStore()
        #expect(store.canSleepAfterTrack)
        // The queue played out: its last track is still shown, and has no end to wait for.
        await store.playIndex(4).value
        await store.seek(205).value
        await store.refresh()
        #expect(store.status.finished)
        #expect(!store.canSleepAfterTrack)
        await store.togglePause().value
        #expect(store.canSleepAfterTrack)
    }
}
