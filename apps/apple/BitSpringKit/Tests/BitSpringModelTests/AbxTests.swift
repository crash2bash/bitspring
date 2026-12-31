// The blind test: its statistics against values worked out by hand, the dialog's state as
// AbxDialog.svelte keeps it, the notes in the web UI's words, and the whole test on the stand-in
// core: prepared, listened to, answered through, and every way out giving the player back as it
// was (+page.svelte's `endAbx`).

import BitSpringCore
import Foundation
import Testing

@testable import BitSpringModel

@Suite struct AbxStatisticsTests {
    @Test func theChanceOfGuessingThatWell() {
        // P(at least k of n right by coin tosses) = sum C(n, i) / 2^n for i >= k.
        #expect(abxPValue(correct: 0, total: 16) == 1)
        #expect(abxPValue(correct: 16, total: 16) == 1.0 / 65536)
        #expect(abs(abxPValue(correct: 12, total: 16) - 2517.0 / 65536) < 1e-15)
        #expect(abs(abxPValue(correct: 14, total: 16) - 137.0 / 65536) < 1e-15)
        #expect(abs(abxPValue(correct: 3, total: 8) - 219.0 / 256) < 1e-15)
        #expect(abs(abxPValue(correct: 5, total: 8) - 93.0 / 256) < 1e-15)
        #expect(abxPValue(correct: 4, total: 0) == 1)
        // The convention the result's wording follows: below one in twenty.
        #expect(AbxResult(correct: 12, total: 16, p: abxPValue(correct: 12, total: 16), trials: []).heard)
        #expect(!AbxResult(correct: 11, total: 16, p: abxPValue(correct: 11, total: 16), trials: []).heard)
    }

    @Test func inWords() {
        // Two significant digits, as the web's `maximumSignificantDigits: 2`.
        #expect(english.abxChance(137.0 / 65536) == "Guessing does at least this well 0.21% of the time.")
        #expect(english.abxChance(219.0 / 256) == "Guessing does at least this well 86% of the time.")
        #expect(english.abxChance(2517.0 / 65536) == "Guessing does at least this well 3.8% of the time.")
        #expect(english.abxChance(1) == "Guessing does at least this well 100% of the time.")
        #expect(english.significant(0.000015, digits: 2) == "0.000015")
    }
}

@Suite struct AbxViewTests {
    private let prepared = AbxPrepared(rate: 48000, a: AbxSide(rate: 48000), b: AbxSide(rate: 48000), seconds: 60)

    @Test func theKeysWorkOnlyOnceTwoDifferentSidesArePrepared() {
        var v = AbxView()
        #expect(!v.ready && v.listen(.x) == nil && v.answer() == nil)
        var same = prepared
        same.identical = true
        v = v.preparedWith(AbxInfo(prepared: same, trials: 16))
        #expect(!v.ready && v.listen(.x) == nil)
        // (Debug builds, digital silence: tested anyway.)
        var forced = v
        forced.forceReady = true
        #expect(forced.ready)
        v = AbxView().preparedWith(AbxInfo(prepared: prepared, trials: 12))
        #expect(v.ready && v.total == 12 && v.choosesTrials)
        // One thing at a time: while a switch is on its way, nothing else goes.
        let switching = v.listen(.x)!
        #expect(switching.listening == .x && switching.busy)
        #expect(switching.listen(.a) == nil && switching.answer() == nil)
        v = switching.listened()
        #expect(!v.busy && !v.paused)
    }

    @Test func answeringThroughAndAgain() {
        var v = AbxView().preparedWith(AbxInfo(prepared: prepared, trials: 8))
        v = v.answer()!.answered(AbxProgress(done: 1, total: 8))
        #expect(v.done == 1 && !v.choosesTrials && v.result == nil)
        let result = AbxResult(correct: 6, total: 8, p: abxPValue(correct: 6, total: 8), trials: [])
        v = v.answer()!.answered(AbxProgress(done: 8, total: 8, result: result))
        #expect(v.result == result)
        // Over: no more answers.
        #expect(v.answer() == nil)
        v = v.again()
        #expect(v.result == nil && v.done == 0 && v.listening == .a && v.choosesTrials)
        // A failure stops the keys and says why.
        let failed = v.failed(EngineError(code: "abxNothing"))
        #expect(!failed.ready && failed.error?.code == "abxNothing")
    }

    @Test func theNotes() {
        let processing = AbxPrepared(rate: 44100, a: AbxSide(rate: 44100, gainDb: -1.4), b: AbxSide(rate: 44100, gainDb: -1.4), seconds: 300)
        #expect(abxNotes(.processing, processing).map(\.key) == ["abx.n.processing", "abx.n.both", "abx.n.fade"])
        #expect(english.abxNoteText(abxNotes(.processing, processing)[1]) == "B was brought to the loudness of A, and both were turned down by 1.4 dB so that B doesn't clip.")
        var matched = processing
        matched.a.gainDb = 0
        #expect(abxNotes(.processing, matched).map(\.key) == ["abx.n.processing", "abx.n.matched", "abx.n.fade"])
        let files = AbxPrepared(rate: 96000, a: AbxSide(rate: 96000, gainDb: 0), b: AbxSide(rate: 44100, resampled: true, gainDb: -0.8), offsetMs: -212.4, seconds: 600, shortened: true)
        let notes = abxNotes(.files, files)
        #expect(notes.map(\.key) == ["abx.n.rate", "abx.n.gain", "abx.n.offset", "abx.n.short", "abx.n.fade"])
        #expect(english.abxNoteText(notes[0]) == "Both play at 96 kHz, so the DAC never switches: B was converted from 44.1 kHz by the player. You compare what the files hold, not how the DAC handles each rate.")
        #expect(english.abxNoteText(notes[1]) == "B was turned down by 0.8 dB, so both are equally loud.")
        #expect(english.abxNoteText(notes[2]) == "A starts 212 ms later. The two were lined up to the sample.")
        #expect(english.abxNoteText(notes[3]) == "Only the first 10:00 of the music are compared.")
        let filters = AbxPrepared(rate: 352_800, a: AbxSide(rate: 44100, resampled: true, gainDb: -0.3), b: AbxSide(rate: 44100, resampled: true, gainDb: -0.3, filter: AbxFilter(kind: "linear", taps: 1_048_576)), seconds: 180)
        #expect(abxNotes(.filters, filters).map(\.key) == ["abx.n.filters", "abx.n.filtersGain", "abx.n.fade"])
        #expect(english.abxNoteText(abxNotes(.filters, filters)[0]) == "Both versions are this track resampled from 44.1 to 352.8 kHz. A: standard filter. B: Linear phase, 1M.")
        #expect(english.abxFilterName(AbxFilter(kind: "apodizing", taps: 4096)) == "Apodizing")
        #expect(english.abxFilterName(AbxFilter(kind: "minimum", taps: 4096)) == "Minimum phase, 4,096")
    }

    @Test func whatIsOffered() {
        var dsp = DspSettings()
        #expect(!canTestProcessing(path: "/m/a.flac", eqName: nil, settings: dsp))
        #expect(canTestProcessing(path: "/m/a.flac", eqName: "HD 650", settings: dsp))
        dsp.crossfeed = "light"
        #expect(canTestProcessing(path: "/m/a.flac", eqName: nil, settings: dsp))
        #expect(!canTestProcessing(path: "qobuz:track:1", eqName: nil, settings: dsp))
        #expect(!canTestProcessing(path: nil, eqName: "x", settings: dsp))
        var signal = Signal(sourceRate: 44100, sourceBits: 16, deviceRate: 352_800, dacBits: 32, transport: "Usb", bitPerfect: false)
        #expect(!canTestFilter(path: "/m/a.flac", signal: signal))
        signal.upsampleFilter = "linear"
        #expect(canTestFilter(path: "/m/a.flac", signal: signal))
        signal.dsdOut = 128
        #expect(!canTestFilter(path: "/m/a.flac", signal: signal))
    }

    @Test func whatToPlayAgain() {
        let was = Interrupted(path: "/m/b.flac", index: 1, position: 95, paused: false)
        #expect(resumeAfterAbx(was, queue: ["/m/a.flac", "/m/b.flac"], active: false))
        // Closed before the test had the output: the music never stopped.
        #expect(!resumeAfterAbx(was, queue: ["/m/a.flac", "/m/b.flac"], active: true))
        // The queue changed meanwhile, or nothing played.
        #expect(!resumeAfterAbx(was, queue: ["/m/b.flac"], active: false))
        #expect(!resumeAfterAbx(nil, queue: ["/m/a.flac"], active: false))
    }
}

/// The whole test on the stand-in core.
@MainActor
@Suite struct AbxStoreTests {
    private func make(_ scene: DemoScene = .processed) async -> (AbxStore, PlayerStore, FakeBackend) {
        let backend = FakeBackend(scene: scene, platform: .iPhone)
        backend.quick = true
        let api = PlayerApi(backend: backend)
        let player = PlayerStore(api: api, settings: UiSettings(values: scene.uiSettings(platform: .iPhone)))
        player.adoptQueue(backend.sampleQueue, at: backend.startIndex)
        await player.load().value
        await player.refresh()
        // (The poll the start-up's settings set off may be the one that brings the track.)
        for _ in 0..<200 where player.now == nil && !backend.sampleQueue.isEmpty { try? await Task.sleep(for: .milliseconds(10)) }
        return (AbxStore(api: api, player: player), player, backend)
    }

    private func waitUntil(_ done: @MainActor () -> Bool) async {
        for _ in 0..<200 where !done() { try? await Task.sleep(for: .milliseconds(10)) }
    }

    private func request(_ player: PlayerStore, _ kind: AbxRequest.Kind = .processing) -> AbxRequest {
        AbxRequest(kind: kind, a: player.now!.path, title: player.now!.title)
    }

    @Test func fromTheStartToTheResultAndAgain() async {
        let (abx, player, _) = await make()
        abx.start(request(player))
        #expect(player.inBlindTest && abx.request != nil && !abx.view.ready)
        await waitUntil { abx.view.ready }
        #expect(abx.view.total == 16 && abx.duration == 438)
        await player.refresh()
        // Nothing is shown as playing while the test has the player.
        #expect(player.now == nil && player.status.active)
        abx.setTrials(8)
        await waitUntil { abx.view.total == 8 }
        abx.listen(.x)
        await waitUntil { !abx.view.busy }
        #expect(abx.view.listening == .x)
        for i in 0..<8 {
            await waitUntil { !abx.view.busy }
            abx.answer(isA: i % 2 == 0)
        }
        await waitUntil { abx.view.result != nil }
        let result = abx.view.result!
        #expect(result.total == 8 && result.trials.count == 8)
        #expect(result.correct == result.trials.filter(\.right).count)
        #expect(result.p == abxPValue(correct: result.correct, total: 8))
        // The trial count is set before the first answer only.
        #expect(!abx.view.choosesTrials)
        abx.again()
        #expect(abx.view.result == nil && abx.view.done == 0 && abx.view.choosesTrials)
        await abx.close().value
    }

    @Test func closingPlaysOnWhatWasInterrupted() async {
        let (abx, player, backend) = await make()
        let path = player.now!.path
        let before = player.position()
        abx.start(request(player))
        await waitUntil { abx.view.ready }
        let plays = backend.playFileCalls
        await abx.close().value
        #expect(!player.inBlindTest && abx.request == nil)
        #expect(player.now?.path == path && player.index == 1)
        #expect(player.playing)
        #expect(abs(player.position() - before) < 1)
        #expect(backend.playFileCalls == plays + 1)
    }

    /// The sleep timer's time came during the test: the music doesn't start again after it.
    @Test func overTheSleepTimersTimeTheMusicStaysPaused() async {
        let (abx, player, backend) = await make()
        try? await PlayerApi(backend: backend).setSleepTimer(minutes: 10)
        await player.refresh()
        abx.start(request(player))
        await waitUntil { abx.view.ready }
        backend.sleepTimeIsUp()
        await abx.close().value
        await player.refresh()
        #expect(player.status.paused && player.now != nil)
        // One that still runs changes nothing.
        await player.togglePause().value
        try? await PlayerApi(backend: backend).setSleepTimer(minutes: 10)
        await player.refresh()
        abx.start(request(player))
        await waitUntil { abx.view.ready }
        await abx.close().value
        #expect(player.playing)
    }

    @Test func pausedStaysPaused() async {
        let (abx, player, _) = await make()
        await player.togglePause().value
        let at = player.position()
        abx.start(request(player))
        await waitUntil { abx.view.ready }
        await abx.close().value
        #expect(player.status.paused && player.now != nil)
        #expect(abs(player.position() - at) < 0.01)
    }

    @Test func closedWhileBeingPreparedTheMusicGoesOn() async {
        let (abx, player, backend) = await make()
        let plays = backend.playFileCalls
        abx.start(request(player))
        // Closed at once: the test never took the output (the stand-in answers in its own time).
        await abx.close().value
        await player.refresh()
        #expect(!player.inBlindTest)
        // Either the music never stopped, or it was played on from where it was: never left
        // without what was playing.
        #expect(player.now != nil && player.status.active)
        #expect(backend.playFileCalls <= plays + 1)
    }

    @Test func aTestThatFailedClosesCleanly() async {
        let (abx, player, _) = await make()
        abx.start(AbxRequest(kind: .processing, a: "qobuz:track:1", title: "Streamed"))
        await waitUntil { abx.view.error != nil }
        #expect(abx.view.error?.code == "abxNotFile" && !abx.view.ready)
        // The music never stopped; closing leaves it.
        await abx.close().value
        #expect(player.now != nil && player.playing && !player.inBlindTest)
    }

    @Test func notResumedWhenAskedNot() async {
        let (abx, player, backend) = await make()
        abx.start(request(player))
        await waitUntil { abx.view.ready }
        let plays = backend.playFileCalls
        await abx.close(resume: false).value
        await player.refresh()
        #expect(backend.playFileCalls == plays && !player.status.active && !player.inBlindTest)
    }

    @Test func pauseAndSeekStayTheTests() async {
        let (abx, player, _) = await make()
        abx.start(request(player))
        await waitUntil { abx.view.ready }
        abx.setPaused(true)
        try? await Task.sleep(for: .milliseconds(30))
        await player.refresh()
        #expect(player.status.paused && abx.view.paused)
        abx.seek(30)
        try? await Task.sleep(for: .milliseconds(30))
        await player.refresh()
        #expect(abs(player.status.position - 30) < 0.5)
        // A second test can't start over the first.
        abx.start(AbxRequest(kind: .filters, a: "/m/x.flac", title: "x"))
        #expect(abx.request?.kind == .processing)
        await abx.close().value
        #expect(!player.inBlindTest)
    }

    @Test func withNothingPlayingNothingIsPlayedAfter() async {
        let (abx, player, backend) = await make(.none)
        abx.start(AbxRequest(kind: .files, a: "/m/a.flac", b: "/m/b.flac", title: "A"))
        await waitUntil { abx.view.ready }
        #expect(abx.view.prepared?.offsetMs == 212 && abx.view.prepared?.rate == 96000)
        await abx.close().value
        await player.refresh()
        #expect(!player.status.active && backend.playFileCalls == 0)
    }
}
