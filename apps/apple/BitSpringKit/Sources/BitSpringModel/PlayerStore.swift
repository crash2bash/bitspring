import BitSpringCore
import Foundation
import Observation

/// An error the player shows (in the signal readout, where the web UI shows `error`): which
/// message (`key`, an `err.*` key), the track it is about (`name`) and the core's reason. Worded
/// by the screen, in whatever language is on then.
public struct UiError: Sendable, Hashable {
    public var key: String
    public var name: String?
    public var cause: EngineError

    public init(key: String, name: String? = nil, cause: EngineError) {
        self.key = key
        self.name = name
        self.cause = cause
    }
}

/// The player's brain, as the web UI's page has it (apps/desktop/src/routes/+page.svelte) and
/// Android's PlayerState.kt: the queue and the playing entry, shuffle and repeat, the outputs,
/// the status polled from the core and the track it plays. The queue is the UI's: it hands the
/// core the paths (`set_queue`) and plays one by index (`play_file`); the core goes on to the
/// next by itself and the player catches up (`nowRev`, `queueIndex`).
///
/// On the main actor, so its state changes in one order, as on the web UI's one thread; the
/// commands wait off it (the backend's own threads). Built only on ``PlayerApi``, so it runs the
/// same on the Rust core and on ``FakeBackend``. It lives as long as the app: the system's media
/// keys and the phone remote reach it with no screen up.
///
/// The actions return their `Task`, for whoever must know when one is done (tests); the
/// screens ignore it.
@MainActor
@Observable
public final class PlayerStore {
    public private(set) var status = Status()
    /// When ``status`` was read: the position runs on from there while playing.
    public private(set) var statusAt = ContinuousClock.now
    public private(set) var now: NowPlaying?
    public private(set) var error: UiError?
    /// A track is being started (the play key waits).
    public private(set) var loading = false

    // MARK: The queue

    private var q = QueueState()
    public var queue: [String] { q.paths }
    public var index: Int { q.index }

    /// Shuffle and repeat stay as they were left, from launch to launch.
    public private(set) var shuffle: Bool
    public private(set) var repeatMode: String

    public var canNext: Bool { index < queue.count - 1 || (repeatMode == "all" && !queue.isEmpty) }

    /// What to call queue entries whose file names don't say it (labels.svelte.ts): CUE tracks,
    /// streaming tracks. Filled wherever such tracks reach the app.
    public private(set) var labels: [String: String] = [:]

    public func label(of path: String) -> String {
        labels[path] ?? Format.trackName(path)
    }

    /// The core's nowRev we are showing; when it moves, the queue went on by itself.
    @ObservationIgnored private var knownRev: Int64 = 0

    // MARK: Outputs

    public private(set) var devices: [Device] = []
    /// The output picked (its uid), as saved under `device`.
    public private(set) var selected: String
    /// Shared or exclusive access (the Mac); the iPhone has one way only.
    public private(set) var exclusive: Bool
    /// The settings keys of the outputs DoP is switched on for: DSD goes to them as DoP, not PCM.
    public private(set) var dopDevices: [String]

    /// The settings key of output `uid` (see `Device.key`): the list's, else the uid itself.
    public func key(of uid: String) -> String { devices.first { $0.uid == uid }?.key ?? uid }
    public var dop: Bool { dopDevices.contains(key(of: selected)) }

    /// The output picked, else the system's default.
    public var device: Device? {
        devices.first { $0.uid == selected } ?? devices.first { $0.isDefault } ?? devices.first
    }

    /// The name to show for the output: the one playing, else the one picked.
    public var deviceName: String { now?.deviceName ?? device?.name ?? "" }

    // MARK: What the screens read

    public var signal: SignalState { SignalState(now: now, status: status) }
    public var playing: Bool { status.active && !status.paused }

    /// The playing track can carry the listener's heart (a file, not a streaming track).
    public var canMark: Bool { markable(now?.path) }
    public var isFavorite: Bool { canMark && marks.isFavorite(now!.path) }

    /// The track's length as the screens show it: the core's while it plays, else the track's own.
    public var duration: Double { status.active ? status.duration : (now?.duration ?? 0) }

    /// The position at `instant`, between two polls.
    public func position(at instant: ContinuousClock.Instant = .now) -> Double {
        var p = status.position
        if status.active && !status.paused {
            let elapsed = statusAt.duration(to: instant)
            p += Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
        }
        return min(max(p, 0), max(status.duration, 0))
    }

    public let marks: MarksStore
    @ObservationIgnored private let api: PlayerApi
    @ObservationIgnored private let settings: UiSettings

    public init(api: PlayerApi, settings: UiSettings) {
        self.api = api
        self.settings = settings
        self.marks = MarksStore(api: api)
        shuffle = settings.bool("shuffle", false)
        repeatMode = settings.choice("repeat", repeatModes, "off")
        let device = settings.string("device", "")
        let exclusive = settings.bool("exclusive", true)
        let dopDevices = settings.stringList("dopDevices")
        selected = device
        self.exclusive = exclusive
        self.dopDevices = dopDevices
        lastOutput = "\(device)|\(exclusive)"
        lastSelected = device
        lastDop = dopDevices.contains(device)
        lastDopDevice = device
    }

    // MARK: Start-up

    /// The queue to start with, from wherever the app got it (the stand-in's demo).
    public func adoptQueue(_ paths: [String], at index: Int) {
        var next = QueueState().replacing(with: paths)
        next.index = index
        setQueue(next)
    }

    /// Names for queue entries whose file names don't say them.
    public func remember(labels more: [String: String]) {
        labels.merge(more) { _, new in new }
    }

    /// What the page did once, at its start: the outputs, fades and crossfade, the marks, the
    /// play modes, and from then on the core's events. Returns when the first answers are in.
    @discardableResult
    public func load() -> Task<Void, Never> {
        if !settings.bool("fades", true) { quietly { try await $0.setFades(false) } }
        let crossfade = settings.double("crossfade", 0)
        if crossfade > 0 { quietly { try await $0.setCrossfade(crossfade) } }
        mirrorQueue()
        mirrorModes()
        events = Task { [weak self, api] in
            for await event in api.events {
                guard let self else { return }
                switch event.name {
                // The player changed by itself (the next track, the end of the queue, a device
                // gone, a key in the system's media controls): its state now.
                case "player": pollNow()
                // A mark made without the screens (the phone remote, the API, a scan).
                case "marks": Task { await marks.load() }
                // The phone remote and the local API: carried out like the player's own keys.
                case "remote":
                    if let command = try? event.payload(as: RemoteCommand.self) {
                        Task { await onRemote(command) }
                    }
                default: break
                }
            }
        }
        return Task {
            async let devices: Void = refreshDevices()
            async let marks: Void = marks.load()
            _ = await (devices, marks)
            try? await catchUp()
        }
    }

    @ObservationIgnored private var events: Task<Void, Never>?

    private func setQueue(_ next: QueueState) {
        guard next != q else { return }
        q = next
        mirrorQueue()
    }

    private func setIndex(_ i: Int) {
        var next = q
        next.index = i
        setQueue(next)
    }

    // One at a time and the latest only: the queue as it stands when the call goes out
    // (`set_queue` on every change of the queue or of the entry playing).
    @ObservationIgnored private var queueDirty = false
    @ObservationIgnored private var queueMirroring = false

    private func mirrorQueue() {
        queueDirty = true
        guard !queueMirroring else { return }
        queueMirroring = true
        Task {
            while queueDirty {
                queueDirty = false
                try? await api.setQueue(q.paths, index: q.index >= 0 ? q.index : nil, rev: knownRev)
            }
            queueMirroring = false
        }
    }

    // The core decides what follows a track that ends, so it knows how the keys stand.
    @ObservationIgnored private var modesDirty = false
    @ObservationIgnored private var modesMirroring = false

    private func mirrorModes() {
        modesDirty = true
        guard !modesMirroring else { return }
        modesMirroring = true
        Task {
            while modesDirty {
                modesDirty = false
                try? await api.setPlayModes(shuffle: shuffle, repeat: repeatMode)
            }
            modesMirroring = false
        }
    }

    /// Run a command whose failure the web UI ignores too.
    private func quietly(_ command: @escaping @Sendable (PlayerApi) async throws -> Void) {
        let api = api
        Task { try? await command(api) }
    }

    // MARK: Polling

    /// The app can be seen: the status is asked for on a timer only then.
    @ObservationIgnored private var visible = false
    @ObservationIgnored private var polling = false
    @ObservationIgnored private var pollAgain = false
    @ObservationIgnored private var pollTimer: Task<Void, Never>?

    static let pollPlaying: Duration = .milliseconds(250)
    static let pollIdle: Duration = .seconds(2)

    /// Polls the core for as long as the caller runs it (while the app can be seen): often
    /// while music plays (the position, the lamp), every two seconds at rest, never while the
    /// app is out of sight. What the player changes by itself comes at once in between, as a
    /// `player` event, seen or not.
    public func whileVisible() async {
        visible = true
        pollNow()
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(3600))
        }
        visible = false
        pollTimer?.cancel()
    }

    private var pollEvery: Duration {
        loading || (status.active && (!status.paused || status.buffering)) ? Self.pollPlaying : Self.pollIdle
    }

    /// The state now (one at a time: asked for while one runs, another follows it at once).
    public func pollNow() {
        pollTimer?.cancel()
        if polling {
            pollAgain = true
            return
        }
        polling = true
        Task {
            // The core moved on to the next track (or stopped at one it couldn't play). (A
            // failure is asked again at the next turn.)
            try? await catchUp()
            polling = false
            if pollAgain {
                pollAgain = false
                pollNow()
            } else if visible {
                let every = pollEvery
                pollTimer = Task {
                    try? await Task.sleep(for: every)
                    if !Task.isCancelled { pollNow() }
                }
            }
        }
    }

    /// The state now, before acting on it (tests, the remote with no screen up).
    public func refresh() async {
        try? await catchUp()
    }

    /// Fetch the status; when the core has moved on to another track by itself, show it.
    private func catchUp() async throws {
        let s = try await api.status()
        status = s
        statusAt = .now
        guard s.nowRev != knownRev, !loading else { return }
        knownRev = s.nowRev
        showNow(try await api.nowPlaying())
        if let i = s.queueIndex { setIndex(i) }
        if let advance = s.advanceError { error = UiError(key: "err.play", name: advance.name, cause: advance.error) }
    }

    private func showNow(_ next: NowPlaying?) {
        let had = now != nil
        now = next
        // Nothing loaded any more: the picker goes back to the list's rate, so read the list
        // again (the output stays at what the last track set).
        if had && next == nil { Task { await refreshDevices() } }
    }

    // MARK: Playing

    private func playIndexNow(_ i: Int, startAt: Double = 0, paused: Bool = false) async {
        guard q.paths.indices.contains(i), !selected.isEmpty else { return }
        let path = q.paths[i]
        loading = true
        do {
            try await api.setQueue(q.paths, index: i, rev: knownRev)
            let n = try await api.playFile(path, deviceUid: selected, exclusive: exclusive, startAt: startAt, dop: dop, index: i, paused: paused)
            showNow(n)
            knownRev = n.rev
            // Where the new track starts, until the next poll says more: the position, the
            // seek bar and "previous" go by it in the meantime, not by the old track's.
            status.active = true
            status.paused = paused
            status.finished = false
            status.position = startAt
            status.duration = n.duration
            status.nowRev = n.rev
            statusAt = .now
            setIndex(i)
            error = nil
        } catch {
            self.error = UiError(key: "err.play", name: label(of: path), cause: engineError(error))
            setIndex(i)
        }
        loading = false
        // (The web page follows by the `player` event; this shows the new state at once.)
        pollNow()
    }

    @discardableResult
    public func playIndex(_ i: Int) -> Task<Void, Never> {
        Task { await playIndexNow(i) }
    }

    /// Replace the queue with `paths` and play from `start` (library "Play"). With shuffle on,
    /// the rest follows in a random order.
    @discardableResult
    public func playPaths(_ paths: [String], start: Int) -> Task<Void, Never> {
        Task { await playPathsNow(paths, start: start) }
    }

    private func playPathsNow(_ paths: [String], start: Int) async {
        var from = start
        setQueue(q.replacing(with: paths))
        if shuffle {
            var next = q
            next.index = -1
            setQueue(next.reordered(shuffledOrder(next.paths.count, first: from)))
            from = 0
        }
        await playIndexNow(from)
    }

    /// Append to the queue; start playing if nothing is.
    @discardableResult
    public func enqueue(_ paths: [String]) -> Task<Void, Never> {
        Task { await enqueueNow(paths) }
    }

    private func enqueueNow(_ paths: [String]) async {
        let first = q.paths.count
        setQueue(q.appending(paths))
        if !status.active || status.finished { await playIndexNow(first) }
    }

    public func remove(at i: Int) {
        guard q.paths.indices.contains(i) else { return }
        let (rest, current) = q.removing(at: i)
        setQueue(rest)
        if current {
            quietly { try await $0.stop() }
            showNow(nil)
        }
    }

    /// The queue's entries dragged to another place; what plays goes on playing.
    public func move(from: IndexSet, to: Int) {
        setQueue(q.moving(from: from, to: to))
    }

    public func clearQueue() {
        quietly { try await $0.stop() }
        var empty = q.replacing(with: [])
        empty.index = -1
        setQueue(empty)
        showNow(nil)
    }

    @discardableResult
    public func togglePause() -> Task<Void, Never> {
        Task { await togglePauseNow() }
    }

    private func togglePauseNow() async {
        guard status.active else {
            if !q.paths.isEmpty { await playIndexNow(max(q.index, 0)) }
            return
        }
        try? await api.setPaused(!status.paused)
        try? await catchUp()
        pollNow()
    }

    /// With the queue on repeat its ends meet: next from the last track is the first, and back.
    @discardableResult
    public func next() -> Task<Void, Never> {
        Task { await nextNow() }
    }

    private func nextNow() async {
        if q.index < q.paths.count - 1 {
            await playIndexNow(q.index + 1)
        } else if repeatMode == "all" && !q.paths.isEmpty {
            await playIndexNow(0)
        }
    }

    /// Back to the start of the track past its first 3 seconds, else the track before.
    @discardableResult
    public func previous() -> Task<Void, Never> {
        Task { await previousNow() }
    }

    private func previousNow() async {
        if position() > 3 || (q.index <= 0 && repeatMode != "all") {
            await seekNow(0)
        } else {
            await playIndexNow(q.index > 0 ? q.index - 1 : q.paths.count - 1)
        }
    }

    @discardableResult
    public func seek(_ seconds: Double) -> Task<Void, Never> {
        // Shown at once, so the thumb doesn't jump back while the core catches up.
        status.position = seconds
        statusAt = .now
        return Task { await seekNow(seconds) }
    }

    private func seekNow(_ seconds: Double) async {
        status.position = seconds
        statusAt = .now
        try? await api.seek(seconds)
    }

    // MARK: Shuffle and repeat

    private func setShuffleFlag(_ on: Bool) {
        guard on != shuffle else { return }
        shuffle = on
        settings.put("shuffle", on)
        mirrorModes()
    }

    @discardableResult
    public func toggleShuffle() -> Task<Void, Never> {
        Task { await setShuffleNow(!shuffle) }
    }

    /// Shuffle the queue around the playing track, or put it back in the order it was added in.
    /// Playback goes on.
    private func setShuffleNow(_ on: Bool) async {
        guard on != shuffle else { return }
        // The core may have moved on to the next track a moment ago: go by what plays now.
        try? await catchUp()
        setShuffleFlag(on)
        setQueue(q.reordered(on ? shuffledOrder(q.paths.count, first: q.index) : straightOrder(q.straight)))
    }

    private func pickRepeat(_ mode: String) {
        guard mode != repeatMode, repeatModes.contains(mode) else { return }
        repeatMode = mode
        settings.put("repeat", mode)
        mirrorModes()
    }

    /// off → all → one → off, as the desktop's repeat key.
    public func cycleRepeat() {
        pickRepeat(nextRepeat(repeatMode))
    }

    // MARK: Marks

    @discardableResult
    public func toggleFavorite() -> Task<Void, Never> {
        guard let path = now?.path, canMark else { return Task {} }
        return marks.setFavorite(path, !isFavorite)
    }

    // MARK: Outputs

    /// Read the outputs again; the picked one gone, the system's default takes its place.
    public func refreshDevices(search: Bool? = nil) async {
        do {
            devices = try await api.listDevices(search: search ?? Self.isNetworkUid(selected))
            dopChanged()
            // A network player answers a few seconds after start-up: don't give up on it.
            if !devices.contains(where: { $0.uid == selected }) && !Self.isNetworkUid(selected) {
                let fallback = (devices.first { $0.isDefault } ?? devices.first)?.uid ?? ""
                if selected.isEmpty {
                    // Nothing picked yet (a first start): the default is taken as it is. What the
                    // core already plays goes on where it is, unrestarted.
                    selected = fallback
                    lastSelected = fallback
                    lastOutput = "\(fallback)|\(exclusive)"
                    settings.put("device", fallback)
                    dopChanged()
                } else {
                    selectOutput(fallback)
                }
            }
        } catch {
            self.error = UiError(key: "err.devices", cause: engineError(error))
        }
    }

    /// Play on output `uid` from now on (a track playing goes on there).
    public func pickDevice(_ uid: String) {
        selectOutput(uid)
    }

    /// Exclusive access (the Mac's switch): the DAC's rate follows each track, other apps are
    /// kept out.
    public func pickExclusive(_ on: Bool) {
        guard on != exclusive else { return }
        exclusive = on
        outputChanged()
    }

    private func selectOutput(_ uid: String) {
        guard uid != selected else { return }
        selected = uid
        outputChanged()
        dopChanged()
    }

    @ObservationIgnored private var lastOutput: String
    @ObservationIgnored private var lastSelected: String
    /// Bumped on every switch of output: only the latest one goes on to restart the track.
    @ObservationIgnored private var switches = 0

    /// Switching device or access mode mid-track: continue the same track on the new output.
    private func outputChanged() {
        settings.put("device", selected)
        settings.put("exclusive", exclusive)
        let key = "\(selected)|\(exclusive)"
        guard key != lastOutput else { return }
        lastOutput = key
        lastSelected = selected
        switches += 1
        let mine = switches
        Task {
            // Same position, same pause state: switching outputs while paused stays paused.
            guard mine == switches, status.active, q.index >= 0 else { return }
            await playIndexNow(q.index, startAt: position(), paused: status.paused)
        }
    }

    @ObservationIgnored private var lastDop: Bool
    @ObservationIgnored private var lastDopDevice: String

    /// DoP switched for the current device: only a DSD track needs to restart. Not on a switch
    /// of output, which restarts the track itself.
    private func dopChanged() {
        settings.put("dopDevices", dopDevices)
        let sameDevice = selected == lastDopDevice
        lastDopDevice = selected
        guard dop != lastDop else { return }
        lastDop = dop
        if sameDevice && status.active && q.index >= 0 && now?.signal.dsdRate != nil {
            let (i, at, paused) = (q.index, position(), status.paused)
            Task { await playIndexNow(i, startAt: at, paused: paused) }
        }
    }

    // MARK: Playback settings

    /// Pause, seek and stop fade over a few milliseconds instead of clicking.
    public func setFades(_ on: Bool) {
        settings.put("fades", on)
        quietly { try await $0.setFades(on) }
    }

    // MARK: The phone remote and the local API

    private func onRemote(_ c: RemoteCommand) async {
        // Out of sight the status is as old as the last look at it: look now.
        if !visible { try? await catchUp() }
        switch c.kind {
        case "toggle": await togglePauseNow()
        // (The API's own: play and pause that say which, and stop.)
        case "resume":
            if !status.active { await togglePauseNow() } else if status.paused { try? await api.setPaused(false) }
        case "pause":
            if status.active && !status.paused { try? await api.setPaused(true) }
        case "stop":
            try? await api.stop()
            showNow(nil)
        case "next": await nextNow()
        case "prev": await previousNow()
        case "shuffle": await setShuffleNow(c.on ?? !shuffle)
        case "repeat": pickRepeat(c.mode ?? nextRepeat(repeatMode))
        case "seek": if let secs = c.secs { try? await api.seek(secs) }
        case "jump": if let i = c.index { await playIndexNow(i) }
        case "play": if let paths = c.paths { await playPathsNow(paths, start: c.index ?? 0) }
        case "enqueue": if let paths = c.paths { await enqueueNow(paths) }
        default: break
        }
        pollNow()
    }

    /// The loudest peak per channel since the last call; silence on failure.
    public func meter() async -> [Double] {
        (try? await api.meter()) ?? [-200, -200]
    }

    /// The uid of a network player (UPnP or Chromecast), which may take a moment to be found.
    public static func isNetworkUid(_ uid: String) -> Bool {
        uid.hasPrefix("upnp:") || uid.hasPrefix("cast:")
    }
}
