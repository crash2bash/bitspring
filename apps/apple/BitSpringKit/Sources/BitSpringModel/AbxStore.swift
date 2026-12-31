import Foundation
import Observation

/// The blind test while it is open (AbxDialog.svelte with the page's part of it, +page.svelte's
/// `interrupted` and `endAbx`; Android's AbxState): asked for by the processing sheet (and on the
/// Mac by a quality report), it notes what the player was playing, prepares the two on the picked
/// output, follows the position (and starts the music over when it has run out), and when it is
/// closed stops its sound and plays the queue's track on from where it was, paused if it was.
///
/// It lives as long as the app, above every layout and every tab: a fold of the Duo, a resized
/// window, a switch of tab or the app going to the background leave the test as it is. Only
/// ``close(resume:)`` ends it, and whatever path leads there gives the player back.
@MainActor
@Observable
public final class AbxStore {
    public private(set) var request: AbxRequest?
    public private(set) var view = AbxView()
    /// The position in the music, as last read, and when (the bar runs on between reads).
    public private(set) var position: Double = 0
    public private(set) var positionAt = ContinuousClock.now
    public private(set) var duration: Double = 0

    /// Debug builds, for checks on digital silence (where both sides are the same samples):
    /// the keys work on two identical sides too.
    public var forceReady = false

    /// Files picked for the test whose access must be held until it ends (the Mac's sandbox):
    /// let go of at the end.
    @ObservationIgnored public var onEnd: (@MainActor () -> Void)?

    @ObservationIgnored private let api: PlayerApi
    @ObservationIgnored private let player: PlayerStore
    /// What the test interrupted.
    @ObservationIgnored private var interrupted: Interrupted?
    /// The sleep timer there was as the test began.
    @ObservationIgnored private var sleep: SleepTimer?
    /// Each test its own number: answers for a closed one are dropped.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var timer: Task<Void, Never>?
    /// The start on its way to the core (preparing takes seconds).
    @ObservationIgnored private var starting: Task<Void, Never>?

    public init(api: PlayerApi, player: PlayerStore) {
        self.api = api
        self.player = player
    }

    /// The position now, for the bar: run on from the last read while the music plays.
    public func position(at instant: ContinuousClock.Instant = .now) -> Double {
        guard !view.paused, view.ready else { return position }
        let d = positionAt.duration(to: instant)
        return min(duration, position + Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18)
    }

    /// Open a test: what plays now is noted, the two are prepared (seconds), then A plays.
    public func start(_ next: AbxRequest) {
        guard request == nil else { return }
        interrupted = player.interruption()
        sleep = player.status.sleep
        generation += 1
        let mine = generation
        view = AbxView()
        view.forceReady = forceReady
        position = 0
        duration = 0
        request = next
        player.handOver(true)
        let (api, uid, exclusive, total) = (api, player.selected, player.exclusive, view.total)
        starting = Task {
            do {
                let info = try await api.abxStart(next.kind, a: next.a, b: next.b, deviceUid: uid, exclusive: exclusive, trials: total)
                guard mine == generation else { return }
                view = view.preparedWith(info)
                duration = info.prepared.seconds
                positionAt = .now
            } catch {
                if mine == generation { view = view.failed(engineError(error)) }
            }
        }
        timer = Task { await follow(mine) }
    }

    /// The position, and the music started over when it has run out (every 200 ms, the web's
    /// timer). Nothing is asked once the test is closed.
    private func follow(_ mine: Int) async {
        while !Task.isCancelled, mine == generation, request != nil {
            try? await Task.sleep(for: .milliseconds(200))
            guard view.ready, view.error == nil, mine == generation else { continue }
            guard let s = try? await api.status(), mine == generation, request != nil else { continue }
            if s.active && !s.finished {
                position = s.position
                positionAt = .now
                if view.paused != s.paused { view.paused = s.paused }
            } else if !view.busy && !view.paused {
                try? await api.abxListen(view.listening)
            }
        }
    }

    /// Listen to A, B or X: from where the music is (or from its start once it has run out).
    public func listen(_ which: AbxWhich) {
        guard let next = view.listen(which) else { return }
        view = next
        let mine = generation
        Task {
            do {
                try await api.abxListen(which)
                if mine == generation { view = view.listened() }
            } catch {
                if mine == generation { view = view.failed(engineError(error)) }
            }
        }
    }

    /// "X is A" (or B): the next trial gets an X of its own; the score comes with the last.
    public func answer(isA: Bool) {
        guard let next = view.answer() else { return }
        view = next
        let mine = generation
        Task {
            do {
                let p = try await api.abxAnswer(isA: isA)
                if mine == generation { view = view.answered(p) }
            } catch {
                if mine == generation { view = view.failed(engineError(error)) }
            }
        }
    }

    /// The same two again, from the first trial.
    public func again() {
        guard view.result != nil else { return }
        view = view.again()
        Task { try? await api.abxAgain() }
    }

    /// How many trials: only before the first answer.
    public func setTrials(_ n: Int) {
        guard view.choosesTrials, view.ready else { return }
        let mine = generation
        Task {
            guard let total = try? await api.abxSetTrials(n), mine == generation else { return }
            view.total = total
        }
    }

    public func togglePause() {
        guard view.ready else { return }
        setPaused(!view.paused)
    }

    /// The test's sound paused (or on): kept by the test, so the music isn't started over.
    public func setPaused(_ paused: Bool) {
        guard request != nil else { return }
        if !paused { positionAt = .now }
        if paused { position = position() }
        view.paused = paused
        Task { try? await api.setPaused(paused) }
    }

    public func seek(_ seconds: Double) {
        guard view.ready else { return }
        position = seconds
        positionAt = .now
        Task { try? await api.seek(seconds) }
    }

    /// End the test, whichever way it is left: its sound stops, the player is given back, and
    /// (`resume`) what it interrupted plays on from where it was, paused if it was. (Closed
    /// before the test had taken the output: the music never stopped, and is left alone.)
    @discardableResult
    public func close(resume: Bool = true) -> Task<Void, Never> {
        guard request != nil else { return Task {} }
        let (was, sleep) = (interrupted, sleep)
        interrupted = nil
        request = nil
        generation += 1
        timer?.cancel()
        timer = nil
        let end = onEnd
        onEnd = nil
        let pending = starting
        starting = nil
        let (api, player) = (api, player)
        return Task {
            try? await api.abxStop()
            // A start still being prepared: the core leaves what plays alone when the stop came
            // after the start (it counts them), but a stop that overtook it on the way would let
            // it take the output once prepared. Stopped again once it has answered.
            if let pending {
                await pending.value
                try? await api.abxStop()
            }
            end?()
            player.handOver(false)
            let outputGone = await player.lookAtOutputsMissed()
            let status = try? await api.status()
            guard resume, var was, resumeAfterAbx(was, queue: player.queue, active: status?.active ?? false) else { return }
            // (Its output went during the test: not out loud on another one. Nor after the sleep
            // timer's time, which came during it.)
            if outputGone || (status != nil && ranOut(sleep, now: status?.sleep)) { was.paused = true }
            await player.resume(was).value
        }
    }
}
