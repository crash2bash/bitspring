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
    /// The core's state, read at every poll (four times a second while music plays): a view that
    /// reads it is drawn again each time. The lists read ``signal``, ``playing`` and
    /// ``hasLiveSignal`` instead, which change only when they change.
    public private(set) var status = Status() {
        didSet {
            settleSignal()
            if status.sleep != sleep { sleep = status.sleep }
        }
    }
    /// When ``status`` was read: the position runs on from there while playing.
    public private(set) var statusAt = ContinuousClock.now
    public private(set) var now: NowPlaying? {
        didSet { settleSignal() }
    }
    public private(set) var error: UiError?
    /// A track is being started (the play key waits).
    public private(set) var loading = false
    /// The channel test plays (the output sheet's "Check left and right channels"): `now` is the
    /// test, not a track; the keys that move through the queue wait for it to end.
    public private(set) var testing = false
    /// A blind test has the player (``AbxStore``): nothing is shown as playing, the queue stands
    /// still, and what comes from outside (the system's media keys, the phone remote) only
    /// pauses, resumes or seeks the test's sound.
    public private(set) var inBlindTest = false
    /// The player waits to resume (see Resume.swift): the app started with a place to come back
    /// to. The queue's entry ``index`` is shown as paused at the place, and nothing is loaded in
    /// the core: no output opened, no DAC asked for, until Play starts it there
    /// (``togglePause()``). Meanwhile ``now`` is a stand-in for the track, with no signal: the
    /// lamp and the readout see nothing playing.
    public private(set) var waiting: Waiting?

    // MARK: The queue

    private var q = QueueState()
    public var queue: [String] { q.paths }
    public var index: Int { q.index }

    /// Shuffle and repeat stay as they were left, from launch to launch.
    public private(set) var shuffle: Bool
    public private(set) var repeatMode: String

    /// Where in the library the queue was started (nil: elsewhere: a file opened, the phone
    /// remote, streaming), kept across starts under `playedFrom` as Android keeps it: where a tap
    /// on the playing track's cover leads (``coverPlace(_:trackPath:)``).
    public private(set) var playedFrom: PlayedFrom? {
        didSet {
            guard playedFrom != oldValue else { return }
            settings.put("playedFrom", playedFrom?.encoded ?? "")
        }
    }

    // MARK: Folders played through

    /// Settings, "Play folders one after another": a queue started in the Folders section goes
    /// on, at its last track, with the next folder (PlayOn.swift).
    public private(set) var folderPlayOn: Bool
    /// The last track of the folder the queue was started with, or went on into: while the queue
    /// still ends with it, the next folder may follow. Kept (`folderPlayOnTail`), so a queue come
    /// back after a restart goes on too.
    @ObservationIgnored private var playOnTail: String? {
        didSet {
            if playOnTail != oldValue { settings.put("folderPlayOnTail", playOnTail ?? "") }
        }
    }
    /// What follows the folder of a track, as the library knows it (LibraryStore).
    @ObservationIgnored public var folderAfter: (@MainActor (_ last: String) async -> PlayOnNext?)?
    /// The queue the next folder was last looked for: asked once for each.
    @ObservationIgnored private var playOnAsked: QueueState?
    /// A queue is being replaced: until its track starts, the index is still the old one's, and
    /// may happen to point at the new queue's last entry.
    @ObservationIgnored private var replacing = 0

    public func switchFolderPlayOn(_ on: Bool) {
        folderPlayOn = on
        settings.put("folderPlayOn", on)
        playOnIfDue()
    }

    /// Goes on into the next folder as the queue's last track starts (or is waited at), while
    /// ``playsOn(on:index:paths:tail:repeatMode:shuffle:)`` says so: added then, the core has it
    /// to open ahead, with no gap. One folder at a time, and only if the queue is still as it was
    /// when the next one was looked for. Looked at after every change of the queue, the track,
    /// the modes or the status; none of it needs a screen up.
    private func playOnIfDue() {
        // (Nor once the queue has ended: the core lets the output go a little later, and the last
        // track stays shown.)
        let settled = !loading && replacing == 0 && (waiting != nil || (status.active && q.paths.indices.contains(q.index) && now?.path == q.paths[q.index]))
        guard settled, !testing, !inBlindTest, !status.finished,
              playsOn(on: folderPlayOn, index: q.index, paths: q.paths, tail: playOnTail, repeatMode: repeatMode, shuffle: shuffle),
              let last = q.paths.last, let folderAfter
        else {
            playOnAsked = nil
            return
        }
        guard playOnAsked != q else { return }
        let asked = q
        playOnAsked = asked
        Task {
            guard let next = await folderAfter(last), let tail = next.paths.last else { return }
            guard q == asked, playOnAsked == asked, playOnTail == last else { return }
            playOnTail = tail
            setQueue(q.appending(next.paths))
            // (Its tracks' covers lead into the Folders section; the earlier folders' to their
            // albums, as anything else in the queue does.)
            playedFrom = PlayedFrom(.folder, next.folder)
            NSLog("BitSpring: folders played through: %d tracks of the next folder added", next.paths.count)
        }
    }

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
    /// The outputs (settings keys) in Bit-perfect mode, saved as `bitPerfectOutputs` (Android's
    /// key): the core passes their processing, EQ, crossfade and fades by while they are in it,
    /// and keeps those as they are for when the mode is off again (see ``bitPerfectOffer``).
    public private(set) var bitPerfectOutputs: [String]

    /// The Mac's outputs (settings keys) held at full volume while something plays on them, saved
    /// as `fixedVolumeOutputs`: DACs with a volume control of their own.
    public private(set) var fixedVolumeOutputs: [String]

    /// Settings, "Play when headphones are connected" (the Mac's; off unless switched on, saved
    /// under Android's key): what is paused or waits to resume plays on the DAC or headphones
    /// just plugged in, once it has moved there (``outputsChanged(_:)``).
    public private(set) var playOnPlug: Bool

    public func switchPlayOnPlug(_ on: Bool) {
        playOnPlug = on
        settings.put("playOnPlug", on)
    }

    /// The settings key of output `uid` (see `Device.key`): the list's, else the uid itself.
    public func key(of uid: String) -> String { devices.first { $0.uid == uid }?.key ?? uid }
    /// The settings key of the output picked.
    public var selectedKey: String { key(of: selected) }
    public var dop: Bool { dopDevices.contains(selectedKey) }

    /// The output picked, else the system's default.
    public var device: Device? {
        devices.first { $0.uid == selected } ?? devices.first { $0.isDefault } ?? devices.first
    }

    /// The name to show for the output: the one playing, else the one picked.
    public var deviceName: String { (testing ? now : liveNow)?.deviceName ?? device?.name ?? "" }

    // MARK: What the screens read

    /// What reaches the DAC, kept apart from the status it comes from: a list's rows show it
    /// (the playing row in the signal's colour) and are drawn again only when it changes, not at
    /// every poll of the position.
    public private(set) var signal: SignalState = .none
    /// A track is loaded and not finished (`status.hasLiveSignal`), likewise kept apart.
    public private(set) var hasLiveSignal = false
    public private(set) var playing = false
    public var liveNow: NowPlaying? { hasLiveSignal ? now : nil }

    /// The three above after a change of the status or the track, each set only when it moves
    /// (an equal value set would still wake whoever reads it).
    private func settleSignal() {
        let next = SignalState(now: now, status: status)
        if next != signal { signal = next }
        if status.hasLiveSignal != hasLiveSignal { hasLiveSignal = status.hasLiveSignal }
        let sounding = status.hasLiveSignal && !status.paused
        if sounding != playing { playing = sounding }
    }

    /// The playing track can carry the listener's heart (a file, not a streaming track).
    public var canMark: Bool { !testing && !inBlindTest && markable(now?.path) }
    public var isFavorite: Bool { canMark && marks.isFavorite(now!.path) }

    /// The track's length as the screens show it: the core's while it plays, else the track's own.
    public var duration: Double { status.active ? status.duration : (now?.duration ?? 0) }

    /// The position at `instant`, between two polls; waiting to resume, the place. While the
    /// core buffers (a stream that stalls) the position stands still: the core's own.
    public func position(at instant: ContinuousClock.Instant = .now) -> Double {
        if let waiting, !testing { return waiting.position }
        var p = status.position
        if status.active && !status.paused && !status.buffering {
            let elapsed = statusAt.duration(to: instant)
            p += Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
        }
        return min(max(p, 0), max(status.duration, 0))
    }

    // MARK: The sleep timer

    /// The sleep timer while one is set, kept apart from the status it comes from: its key is
    /// drawn again when it is set or over, not at every poll. The core pauses the music and
    /// takes it off.
    public private(set) var sleep: SleepTimer?

    /// There is a track whose end the timer can wait for (none once the queue has played out,
    /// though its last one is still shown).
    public var canSleepAfterTrack: Bool { now != nil && !testing && !ended }

    /// The music pauses `minutes` from now.
    @discardableResult
    public func sleepIn(_ minutes: Int) -> Task<Void, Never> { setSleep { try await $0.setSleepTimer(minutes: minutes) } }

    /// The music pauses when the track that plays ends; the one after it waits, paused.
    @discardableResult
    public func sleepAfterTrack() -> Task<Void, Never> { setSleep { try await $0.setSleepTimer(endOfTrack: true) } }

    @discardableResult
    public func sleepOff() -> Task<Void, Never> { setSleep { try await $0.setSleepTimer() } }

    private func setSleep(_ set: @escaping @Sendable (PlayerApi) async throws -> Void) -> Task<Void, Never> {
        Task {
            try? await set(api)
            try? await catchUp()
            pollNow()
        }
    }

    // MARK: Processing, per output

    /// Each output's processing, by settings key (`dspByDevice`). An output without an entry
    /// has the defaults.
    public private(set) var dspByDevice: [String: DspEntry]

    /// The settings of the output with settings key `key`.
    public func dspOf(_ key: String) -> DspSettings { dspByDevice[key]?.settings ?? .defaults }

    /// What the processing panel shows and edits: the picked output's.
    public var dsp: DspSettings { dspOf(selectedKey) }

    /// The impulse response loaded for the picked output.
    public private(set) var ir: IrInfo?

    /// The picked output's name, as the list has it or as it was last seen (nil: not known
    /// yet, or an output of an earlier version that never said its name: `enh.earlierOutput`).
    public var dspDeviceName: String? {
        if let d = devices.first(where: { $0.uid == selected }) { return d.name }
        guard let e = dspByDevice[selectedKey] else { return nil }
        return storedOutputName(key: selectedKey, name: e.name)
    }

    /// The other outputs with settings of their own, to copy from; `earlier` names one that
    /// never said its name.
    public func dspOthers(earlier: String) -> [DspSource] {
        otherOutputs(dspByDevice, selectedKey: selectedKey, earlier: earlier)
    }

    // MARK: The equalizer's state, for the processing sheet and the headphone hint

    /// The EQ state (presets, bindings), once read; nil until then or when it can't be read.
    public private(set) var eqState: EqState?
    /// The start-up adoption of an earlier version's EQ has run (the hint waits for it).
    public private(set) var eqAdopted = false

    /// The EQ preset that plays on the picked output (nil: EQ off there).
    public var eqName: String? { eqState?.presetName(on: selectedKey) }

    /// The output picked at launch, as saved: an earlier version's EQ belongs to it.
    @ObservationIgnored private let launchDevice: String

    /// The settings keys of the outputs the headphone hint is not to be offered for again.
    public private(set) var eqHintDismissed: [String]
    /// The core's answer for an output: the model to look the profiles up by, if any.
    private var eqHintAnswer: (key: String, model: String?)?
    @ObservationIgnored private var eqHintAsked = 0
    /// The filter (and the DSD output) an automatic step left on, until the listener picks one.
    public private(set) var filterStepped: FilterStepped?
    public private(set) var dsdStepped: DsdStepped?

    /// Bumped when `set_dsp` answers a new signal path: a `now_playing` asked before it is older.
    @ObservationIgnored private var signalSeq = 0
    /// What plays is to be read again at the next poll, whatever the core's nowRev says.
    @ObservationIgnored private var nowStale = false
    /// The settings of the picked output have been sent to the core since start-up.
    @ObservationIgnored private var dspPushed = false
    /// The core's last automatic steps taken over (their seq).
    @ObservationIgnored private var stepSeen: Int64?
    @ObservationIgnored private var dsdStepSeen: Int64?
    /// The one set of processing settings of earlier versions (`dsp`), until it becomes the
    /// picked output's: once, when the device list is in and the picked output is in it.
    @ObservationIgnored private var legacyDsp: DspSettings?

    public let marks: MarksStore
    public let platform: Platform
    @ObservationIgnored private let api: PlayerApi
    @ObservationIgnored private let settings: UiSettings
    /// Where listening stopped is kept (nil: nowhere, the stand-in's demo and the tests).
    @ObservationIgnored private let resume: ResumeStore?
    /// The access held to music handed over from outside the library (the Mac App Store's
    /// sandbox), kept with the place for the queue's entries in it.
    @ObservationIgnored public let access: FileAccess

    /// This run's home folder: on the iPhone, where what was kept with an earlier one's paths is
    /// found again after an update gave the app's folder another id (tests give their own).
    @ObservationIgnored public let home: String

    public init(api: PlayerApi, settings: UiSettings, platform: Platform = .current, resume: ResumeStore? = nil, access: FileAccess? = nil, home: String = NSHomeDirectory()) {
        self.api = api
        self.home = home
        self.settings = settings
        self.platform = platform
        self.resume = resume
        self.access = access ?? FileAccess(.none)
        self.marks = MarksStore(api: api)
        shuffle = settings.bool("shuffle", false)
        repeatMode = settings.choice("repeat", repeatModes, "off")
        // (A folder kept by an earlier version of the app, its folder since moved: followed there.)
        let from = PlayedFrom.decode(settings.string("playedFrom", ""))
        let moved = from?.relocated(home: home) { FileManager.default.fileExists(atPath: $0) }
        if moved != from, let moved { settings.put("playedFrom", moved.encoded) }
        playedFrom = moved
        folderPlayOn = settings.bool("folderPlayOn", true)
        playOnPlug = settings.bool("playOnPlug", false)
        // (Followed as the queue kept is, which its last track is part of.)
        let tail = settings.string("folderPlayOnTail", "")
        playOnTail = tail.isEmpty ? nil : relocatedPath(tail, home: home) { _ in true } ?? tail
        let device = settings.string("device", "")
        // (The iPhone has one way to its outputs, exclusive as the core takes it: a computer's
        // shared access, come with a settings backup, would keep DoP from a DAC that takes it.)
        let exclusive = platform == .mac ? settings.bool("exclusive", true) : true
        let dopDevices = settings.stringList("dopDevices")
        selected = device
        self.exclusive = exclusive
        self.dopDevices = dopDevices
        // (On the Mac a local output's mode is exclusive access: one saved without it, the app
        // stopped between the two, is off, and stays off when exclusive access comes back.)
        let saved = settings.stringList("bitPerfectOutputs")
        let kept = platform == .mac && !exclusive ? saved.filter(Self.isNetworkUid) : saved
        if kept != saved { settings.put("bitPerfectOutputs", kept) }
        bitPerfectOutputs = kept
        fixedVolumeOutputs = settings.stringList("fixedVolumeOutputs")
        lastOutput = "\(device)|\(exclusive)"
        lastSelected = device
        lastDop = dopDevices.contains(device)
        lastDopDevice = device
        dspByDevice = settings.decoded("dspByDevice", as: [String: DspEntry].self) ?? [:]
        launchDevice = device
        fades = settings.bool("fades", false)
        crossfade = settings.double("crossfade", 0)
        eqHintDismissed = settings.stringList("eqHintDismissed")
        // An update from a version with one set of settings for every output (`dsp`): they
        // belong to the output that was picked when they were made, connected now or not (a DAC
        // unplugged at the first start after the update must not lose them to the speakers
        // picked in its place). Settings nobody ever changed are nobody's. (On Android the
        // saved uid says nothing after a replug: there they wait for the device list.)
        if settings["dspByDevice"] == nil, let legacy = settings.decoded("dsp", as: DspSettings.self), legacy != .defaults {
            if !device.isEmpty && !device.hasPrefix("android:") {
                dspByDevice[device] = DspEntry(name: device, settings: legacy)
                settings.put("dspByDevice", encoding: dspByDevice)
            } else {
                legacyDsp = legacy
            }
        }
    }

    // MARK: Start-up

    /// The queue to start with, from wherever the app got it (the stand-in's demo).
    public func adoptQueue(_ paths: [String], at index: Int) {
        var next = QueueState().replacing(with: paths)
        next.index = index
        playOnTail = nil
        setQueue(next)
    }

    /// Names for queue entries whose file names don't say them.
    public func remember(labels more: [String: String]) {
        labels.merge(more) { _, new in new }
    }

    /// What the queue knows of entries no library lists (a network track: what its media server
    /// said of it), for their rows: the artist, the album, the length.
    public private(set) var details: [String: EntryDetails] = [:]

    /// The details of entries no library lists; the artist is kept with the place, as a
    /// streaming track's is.
    public func remember(details more: [String: EntryDetails]) {
        details.merge(more) { _, new in new }
        for (path, d) in more {
            if let artist = d.artist, !artist.isEmpty { keptArtists[path] = artist }
        }
    }

    /// Tags written into files this run (the tag editor), by path: the core keeps what it read
    /// when a track started, so the playing track's title, artist and album are shown as edited
    /// until it starts again (and its queue row is named by the new title).
    @ObservationIgnored private var retagged: [String: TagEdit] = [:]

    /// The tag editor wrote `edits`: what plays, and the queue, follow them.
    public func followTags(_ edits: [(String, TagEdit)]) {
        for (path, edit) in edits {
            var kept = retagged[path] ?? TagEdit()
            if let v = edit.title { kept.title = v }
            if let v = edit.artist { kept.artist = v }
            if let v = edit.album { kept.album = v }
            retagged[path] = kept
            if let title = edit.title, !title.isEmpty { labels[path] = title }
        }
        if let now { self.now = retagged(now) }
    }

    /// `n` with the tags edited this run in place of those the core read.
    private func retagged(_ n: NowPlaying) -> NowPlaying {
        guard let e = retagged[n.path] else { return n }
        var out = n
        if let v = e.title { out.title = v.isEmpty ? Format.trackName(n.path) : v }
        if let v = e.artist { out.artist = v.isEmpty ? nil : v }
        if let v = e.album { out.album = v.isEmpty ? nil : v }
        return out
    }

    /// What the page did once, at its start: the outputs and the picked one's processing (with
    /// a step down the core took while no screen saw it), fades and crossfade, the marks, the
    /// play modes, and from then on the core's events. Returns when the first answers are in
    /// and the processing is sent: from then on a track can be played.
    @discardableResult
    public func load() -> Task<Void, Never> {
        // First, before anything can start a track: the outputs in Bit-perfect mode, so that
        // none starts with their processing. A track waits for it (``playIndexNow``); a
        // failure leaves the core with none in the mode.
        let keys = bitPerfectOutputs
        bitPerfectSent += 1
        let mine = bitPerfectSent
        bitPerfectSends = Task { [api] in
            _ = try? await api.setBitPerfectOutputs(keys)
            self.bitPerfectDone(mine)
        }
        if platform == .mac && !fixedVolumeOutputs.isEmpty { sendFixedVolume() }
        if !settings.bool("fades", false) { quietly { try await $0.setFades(false) } }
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
                // A DAC or headphones plugged in or pulled out.
                case "outputs":
                    if let change = try? event.payload(as: OutputsChange.self) { outputsChanged(change.arrived) }
                default: break
                }
            }
        }
        let cameBack = Task { await comeBack() }
        self.cameBack = cameBack
        let loaded = Task {
            // The place kept last time first: what follows goes by the queue it brings back.
            await cameBack.value
            async let marks: Void = marks.load()
            // The devices first, so the picked output and whose settings to send are known.
            await refreshDevices()
            // The EQ of an earlier version needs the device list too; nothing here waits for it.
            Task { await loadEq() }
            if let s = try? await api.status() {
                adoptFilterStep(s.filterStep)
                adoptDsdStep(s.dsdStep)
            }
            await applyDsp(dsp)
            dspPushed = true
            await marks
            try? await catchUp()
        }
        self.loaded = loaded
        return loaded
    }

    /// The start (``load()``) is over: the outputs, their settings and the queue are there.
    @ObservationIgnored private var loaded: Task<Void, Never>?
    @ObservationIgnored private var events: Task<Void, Never>?

    private func setQueue(_ next: QueueState) {
        guard next != q else { return }
        q = next
        // (An empty queue was started nowhere: what is added next leads to its own album.)
        if q.paths.isEmpty { playedFrom = nil }
        mirrorQueue()
        // (Music handed over that left the queue: its access is let go.)
        access.settle(q.paths)
        // (Waiting to resume, the stand-in follows the entry waited at.)
        if waiting != nil { showWaiting() }
        keepIfChanged()
        playOnIfDue()
    }

    private func setIndex(_ i: Int) {
        var next = q
        next.index = i
        setQueue(next)
    }

    /// `i` the entry playing, if it is still `path`: the queue may have changed while the core
    /// started it (emptied entry by entry, replaced by another play). An index from before isn't
    /// this queue's: set on an emptied one, it would even make it a queue started nowhere while
    /// the next play has already said where it was started.
    private func setIndexIfStill(_ i: Int, _ path: String) {
        guard q.paths.indices.contains(i), q.paths[i] == path else { return }
        setIndex(i)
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
        // (The route may have changed while the app slept, with no one to tell.)
        if platform == .iPhone { routeChanged() }
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(3600))
        }
        visible = false
        pollTimer?.cancel()
    }

    private var pollEvery: Duration {
        loading || testing || (status.hasLiveSignal && (!status.paused || status.buffering)) ? Self.pollPlaying : Self.pollIdle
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
            if (try? await catchUp()) != nil {
                // iPhone: the output route changed (a DAC unplugged): pick up the new one, and
                // load the track there, paused.
                let outputError = status.error
                if platform == .iPhone, outputError != nil, outputError != lastOutputError {
                    await refreshDevices()
                    await loadOnRoute()
                }
                if startedByCore {
                    startedByCore = false
                    await followRoute()
                }
                lastOutputError = outputError
                // The channel test is over: back to the queue's track, from its start.
                if status.finished && testing {
                    testing = false
                    try? await api.stop()
                    showNow(nil)
                    // (Waiting to resume, nothing played before the test: the place goes on
                    // waiting.)
                    if waiting != nil { showWaiting() } else if q.index >= 0 { await playIndexNow(q.index) }
                }
            }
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

    @ObservationIgnored private var lastOutputError: EngineError?
    /// iPhone: the core started what plays by itself, whichever look found it (Play's own, say):
    /// the next turn of the poll sees to its output (``followRoute()``).
    @ObservationIgnored private var startedByCore = false

    /// The state now, before acting on it (tests, the remote with no screen up). The track too,
    /// when another look (the poll the start-up's settings set off) is fetching it right now.
    public func refresh() async {
        try? await catchUp()
        for _ in 0..<200 where fetchingNow > 0 {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    /// Looks that are fetching the track now.
    @ObservationIgnored private var fetchingNow = 0

    /// Fetch the status; when the core has moved on to another track by itself, show it.
    private func catchUp() async throws {
        let s = try await api.status()
        let released = status.active && !s.active && now != nil && s.advanceError == nil && waiting == nil
        status = s
        statusAt = .now
        // (Waiting to resume, what has finished in the core was a test. And a jump back from the
        // queue's end plays its last track again. While the core lets the output go its answer is
        // the one before, "buffering": nothing to go by.)
        if !testing, !inBlindTest, waiting == nil {
            if s.finished {
                if !ended { ended = true }
            } else if s.active, !s.buffering, ended {
                ended = false
            }
        }
        defer {
            keepIfChanged()
            playOnIfDue()
        }
        // At the end of the queue the Mac releases the DAC and restores its system rate.
        if platform == .mac && released { Task { await refreshDevices() } }
        adoptFilterStep(s.filterStep)
        adoptDsdStep(s.dsdStep)
        guard s.nowRev != knownRev || nowStale, !loading else { return }
        let started = s.nowRev != knownRev
        let byCore = platform == .iPhone && started
        knownRev = s.nowRev
        nowStale = false
        let seq = signalSeq
        fetchingNow += 1
        defer { fetchingNow -= 1 }
        var n = try await api.nowPlaying()
        // New processing answered while this was on its way: its signal is the newer one.
        if seq != signalSeq, let cur = now, n?.path == cur.path { n?.signal = cur.signal }
        // The queue stopped at a track it couldn't open: nothing is loaded (the core still
        // names the track before it), the player shows that track and why. (The channel test
        // is no track: it stays on show until it ends.)
        if !testing && !(waiting != nil && n == nil) {
            showNow(s.advanceError != nil && !s.active ? nil : n)
            // (Only now: another look meanwhile would go by the track before it.)
            if byCore { startedByCore = true }
            // (What the core played before this side started anything is no move of its.)
            if playedOn.isEmpty { playedOn = n?.deviceUid ?? "" }
            // A track the core started itself: what it plays wins over a place waited at.
            if n != nil {
                setWaiting(nil)
                ended = s.finished
            }
        }
        // (Waiting to resume with nothing loaded, the entry waited at stays the queue's.)
        if n != nil || waiting == nil, let i = s.queueIndex { setIndex(i) }
        if let advance = s.advanceError {
            error = UiError(key: "err.play", name: advance.name, cause: advance.error)
        } else if started, s.active, n != nil, error?.key == "err.play" {
            // (Refused before, after a long pause say: Play pressed again, and the core could
            // start it this time.)
            error = nil
        }
    }

    private func showNow(_ next: NowPlaying?) {
        let had = now != nil && !showingStandIn
        let next = next.map(retagged)
        now = next
        showingStandIn = false
        // The track's own title from its tags, for its queue row from now on.
        // (A file without a title in its tags is named after its file by the core: left to the
        // queue's own way of naming it.)
        if let next, !next.title.isEmpty, next.title != Format.fileName(next.path), labels[next.path] != next.title {
            labels[next.path] = next.title
        }
        // Nothing loaded any more: the picker goes back to the list's rate, so read the list
        // again (the output stays at what the last track set).
        if had && next == nil { Task { await refreshDevices() } }
    }

    // MARK: Where listening stopped

    /// The start's look at the place kept is over (``comeBack()``): what follows it may go on.
    @ObservationIgnored private var cameBack: Task<Void, Never>?
    /// The place is kept from now on (after the start's look at the place kept before).
    @ObservationIgnored private var keeping = false
    /// The queue played to its end (the last track finished, its output perhaps let go since):
    /// what is kept is its first track from the start. Until a track starts again.
    private var ended = false
    /// ``now`` is the stand-in for the track waiting to resume, not what the core plays.
    @ObservationIgnored private var showingStandIn = false
    /// The artists of the entries the library may not know, as the place kept named them.
    @ObservationIgnored private var keptArtists: [String: String] = [:]
    /// The library's artwork of the tracks waited at, by path (empty: asked, or none).
    @ObservationIgnored private var standInCovers: [String: String] = [:]
    /// What the place was last kept for (or looked at, while it couldn't be kept).
    @ObservationIgnored private var keptFor: KeptFor?
    /// The ten-second saves, while music plays.
    @ObservationIgnored private var keepTimer: Task<Void, Never>?

    /// The library's track at a path, for the track waiting to resume (``LibraryStore`` sets it).
    @ObservationIgnored public var libraryTrack: (@MainActor (String) -> LibTrack?)?
    /// The library's folders (nil: not known yet), for the bookmarks kept with the place
    /// (``LibraryStore`` sets it).
    @ObservationIgnored public var libraryFolders: (@MainActor () -> [String]?)?

    /// Everything but the position: a change of any of it keeps the place at once.
    private struct KeptFor: Equatable {
        var queue: QueueState
        var waiting: Waiting?
        var rev: Int64?
        var active: Bool
        var paused: Bool
        var finished: Bool
        var loading: Bool
        var testing: Bool
        var inBlindTest: Bool
    }

    static let keepEvery: Duration = .seconds(10)

    /// At the start: the place kept last time comes back as a queue waiting to resume, when the
    /// core has nothing loaded and nothing was queued meanwhile (the stand-in's demo queue, a
    /// file handed over at launch). A core that already plays keeps what it plays. From then on
    /// the place is kept as it changes.
    private func comeBack() async {
        defer {
            keeping = true
            keepIfChanged()
            playOnIfDue()
        }
        guard let resume else { return }
        let home = home
        let saved = await Task.detached(priority: .userInitiated) {
            // (On the iPhone the app's folder may have moved with an update: its files are found there.)
            resume.load()?.relocated(home: home) { FileManager.default.fileExists(atPath: $0) }
        }.value
        let core = try? await api.status()
        let untouched = q.paths.isEmpty && now == nil && !loading && !testing
        guard var saved, untouched, core?.active != true else { return }
        // Music handed over from outside the library: its access back through the bookmarks
        // kept, before anything asks whether its files are still there (folders that moved
        // followed).
        if let bookmarks = saved.bookmarks {
            saved = saved.moving(await access.restore(bookmarks))
            guard q.paths.isEmpty && now == nil && !loading && !testing else {
                access.settle(q.paths)
                return
            }
        }
        labels.merge(saved.labels.mapValues(\.title)) { mine, _ in mine }
        keptArtists = saved.labels.compactMapValues(\.artist)
        waiting = Waiting(position: saved.position, duration: saved.duration, album: saved.album, cover: saved.cover)
        setQueue(saved.queue)
        showWaiting()
        NSLog("BitSpring: listening place back: entry %d of %d at %.1f s; nothing is opened until Play", saved.index + 1, saved.paths.count, saved.position)
    }

    private func setWaiting(_ next: Waiting?) {
        guard next != waiting else { return }
        waiting = next
        if next != nil {
            showWaiting()
        } else if showingStandIn {
            showingStandIn = false
            now = nil
        }
        keepIfChanged()
    }

    /// The track waiting to resume, as the screens show it: as the library knows it, else as the
    /// queue names it, with the album and the artwork kept with it; its artwork otherwise the
    /// library's album's. No signal: nothing plays.
    private func showWaiting() {
        guard let w = waiting, !testing, q.paths.indices.contains(q.index) else { return }
        let path = q.paths[q.index]
        let t = libraryTrack?(path)
        let cover = w.cover ?? standInCovers[path].flatMap { $0.isEmpty ? nil : $0 }
        let signal = Signal(sourceRate: t?.sampleRate ?? 0, sourceBits: t?.bits, deviceRate: 0, dacBits: nil, transport: "", bitPerfect: false)
        now = retagged(NowPlaying(
            path: path,
            title: t?.title ?? label(of: path),
            artist: t?.artist ?? keptArtists[path] ?? details[path]?.artist,
            album: t?.album ?? w.album ?? details[path]?.album,
            year: t?.year,
            cover: cover,
            channels: t?.channels ?? 2,
            duration: w.duration > 0 ? w.duration : t?.duration ?? details[path]?.duration ?? 0,
            deviceName: "",
            signal: signal,
            rev: -1
        ))
        showingStandIn = true
        // (Embedded art isn't kept: the library's copy of the album's artwork, asked for once.)
        if cover == nil, let t, standInCovers[path] == nil {
            standInCovers[path] = ""
            let api = api
            Task {
                guard let file = (try? await api.coverPath(t.albumId, small: false)) ?? nil else { return }
                standInCovers[path] = file
                if waiting != nil, showingStandIn, now?.path == path { showWaiting() }
            }
        }
    }

    /// The library's lists changed: the track waiting to resume is shown as it knows it now.
    public func libraryChanged() {
        if waiting != nil { showWaiting() }
        // (No folder may have followed in the lists as they were: a launch's first, before its
        // scan.)
        playOnAsked = nil
        playOnIfDue()
    }

    /// The library's first whole look at this start is in (`known`: its tracks' paths): the
    /// remembered queue loses the entries that are gone, quietly (see ``dropGone(_:waiting:keep:)``,
    /// ``stillThere(_:known:signedIn:exists:)``). Only while it still waits to resume: once
    /// something plays, the queue is the listener's, and a track that can't be found says so
    /// when it comes.
    public func dropGoneEntries(known: Set<String>) async {
        await cameBack?.value
        guard let w = waiting else { return }
        let before = q
        // (The services signed in; nil when the core couldn't say: their tracks stay, not knowing.)
        var signedIn: Set<String>? = []
        if before.paths.contains(where: { serviceOf($0) != nil }) {
            do {
                let st = try await api.streamingStatus()
                signedIn = st.available ? Set(st.accounts.filter(\.signedIn).map(\.service)) : []
            } catch {
                signedIn = nil
            }
        }
        let paths = Set(before.paths)
        let unreachable = access.unreachable
        let there = await Task.detached(priority: .utility) { [signedIn] in
            Dictionary(uniqueKeysWithValues: paths.map { p in (p, stillThere(p, known: known, signedIn: signedIn, unreachable: unreachable, exists: isFile)) })
        }.value
        // (Changed meanwhile: the listener's doing, which comes first.)
        guard q == before, waiting == w else { return }
        guard let kept = dropGone(before, waiting: w, keep: { there[$0] ?? true }) else {
            var empty = QueueState()
            empty.index = -1
            setWaiting(nil)
            setQueue(empty)
            NSLog("BitSpring: listening place gone: none of its %d tracks is there any more", before.paths.count)
            return
        }
        guard kept.queue != before else { return }
        waiting = kept.waiting
        setQueue(kept.queue)
        showWaiting()
        keepIfChanged()
        NSLog("BitSpring: listening place: %d of %d tracks gone, left out", before.paths.count - kept.queue.paths.count, before.paths.count)
    }

    /// Keep the place if anything but the position changed since it was last kept: the queue or
    /// its entry, the track, playing / paused / finished / nothing loaded, the place waited at,
    /// a track done starting. The position, which moves all the time, is kept every ten seconds
    /// while music plays (the process can end without a word), and when the app goes out of
    /// sight or quits (``keepNow()``).
    private func keepIfChanged() {
        guard keeping else { return }
        let key = KeptFor(queue: q, waiting: waiting, rev: showingStandIn ? nil : now?.rev, active: status.active, paused: status.paused, finished: status.finished, loading: loading, testing: testing, inBlindTest: inBlindTest)
        let sounding = status.hasLiveSignal && !status.paused && !testing && waiting == nil
        if sounding, keepTimer == nil {
            keepTimer = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: Self.keepEvery)
                    guard !Task.isCancelled else { return }
                    // (The core's position now: with the app out of sight the polls stop, and
                    // the time since the last one isn't music heard if the stream stalled.)
                    await self?.lookAgain()
                    guard !Task.isCancelled else { return }
                    self?.keep()
                }
            }
        } else if !sounding, let timer = keepTimer {
            timer.cancel()
            keepTimer = nil
        }
        guard key != keptFor else { return }
        keptFor = key
        keep()
    }

    /// Keep the place as it stands. Not while a track starts, the channel test plays or a blind
    /// test has the player: the status is then not the queue's track's.
    private func keep() {
        guard keeping, let resume, !loading, !testing, !inBlindTest else { return }
        resume.save(placeNow())
    }

    /// Keep the place now, on disk before this returns: the app quits (or goes out of sight,
    /// see ``keepGoingAway()``).
    public func keepNow() {
        guard keeping, let resume, !loading, !testing, !inBlindTest else { return }
        resume.saveNow(placeNow())
    }

    /// The app goes out of sight (the system may end it there): the place kept at once, then
    /// again with the core's position read afresh (the last poll's, run on to now, may not be
    /// what was heard: a stream that stalled meanwhile).
    @discardableResult
    public func keepGoingAway() -> Task<Void, Never> {
        keepNow()
        return Task {
            await lookAgain()
            keepNow()
        }
    }

    /// The status read again, quietly (a failure leaves the last one).
    private func lookAgain() async {
        try? await catchUp()
    }

    /// The place as it stands now (see ``spotToKeep(_:waiting:loaded:ended:position:duration:)``),
    /// with what the queue calls its entries.
    private func placeNow() -> SavedPlace? {
        let n = testing || showingStandIn ? nil : now
        let loaded = n != nil && status.active && !status.finished && !loading ? n?.path : nil
        let length = status.duration > 0 ? status.duration : n?.duration ?? 0
        // (Buffering, the core's own position: nothing is heard meanwhile.)
        let at = status.buffering ? status.position : position()
        guard let spot = spotToKeep(q, waiting: waiting, loaded: loaded, ended: ended, position: at, duration: length) else { return nil }
        let path = q.paths[spot.index]
        let w = spot.index == q.index ? waiting : nil
        let track = spot.index == q.index && n?.path == path ? n : nil
        var words: [String: SavedLabel] = [:]
        for p in q.paths {
            if let title = labels[p] { words[p] = SavedLabel(title: title, artist: keptArtists[p]) }
        }
        // (A streaming track's artist, which no library knows.)
        if let track, serviceOf(path) != nil, let artist = track.artist { words[path] = SavedLabel(title: words[path]?.title ?? track.title, artist: artist) }
        return SavedPlace(
            paths: q.paths,
            straight: q.straight,
            nextPlace: q.nextPlace,
            index: spot.index,
            position: spot.position,
            duration: spot.duration,
            savedAt: Int64((Date().timeIntervalSince1970 * 1000).rounded()),
            labels: words,
            album: track?.album ?? w?.album,
            // (Embedded art is the file's own, found again from the library; an address is kept.)
            cover: (track?.cover ?? w?.cover).flatMap { $0.hasPrefix("data:") ? nil : $0 },
            bookmarks: access.bookmarks(for: q.paths, libraryFolders: libraryFolders?())
        )
    }

    // MARK: Playing

    /// `again`: a second try, on the route found after the first (see below).
    /// `ifRev`: only if the core still has what it had at that `now_rev` (see ``loadOnRoute()``).
    private func playIndexNow(_ i: Int, startAt: Double = 0, paused: Bool = false, again: Bool = false, ifRev: Int64? = nil) async {
        // (Not before the core has the outputs in Bit-perfect mode as they were chosen. Only
        // while a send is under way: awaiting even a finished task leaves the main actor for a
        // moment, and a queue change could come in between.)
        if let sends = bitPerfectSends { await sends.value }
        // (Nor before it knows which are held at full volume: not to jump there in the music.)
        if let sends = fixedVolumeSends { await sends.value }
        guard q.paths.indices.contains(i), !selected.isEmpty else { return }
        let path = q.paths[i]
        let from = q.index
        loading = true
        testing = false
        var asked: String?
        do {
            try await api.setQueue(q.paths, index: i, rev: knownRev)
            let (uid, alone) = (selected, exclusive)
            asked = uid
            let n = try await api.playFile(path, deviceUid: uid, exclusive: alone, startAt: startAt, dop: dop, index: i, paused: paused, ifRev: ifRev)
            (playedOn, playedAlone) = (uid, alone)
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
            setWaiting(nil)
            ended = false
            setIndexIfStill(i, path)
            error = nil
        } catch {
            let cause = engineError(error)
            // (Play was pressed while the file opened: the core has started the track already.)
            if ifRev != nil, cause.code == "playSuperseded" {
                loading = false
                pollNow()
                return
            }
            // iPhone: the route changed with no one to tell of it. The one there is now is the
            // one picked, and the track starts there.
            // (Pulled out while the file opened: it is loaded for the speaker, and stays paused as
            // whatever loses its output.)
            if platform == .iPhone, ["deviceNotFound", "deviceUnplugged"].contains(cause.code), !again {
                await refreshDevices()
                if selected != asked, q.paths.indices.contains(i), q.paths[i] == path {
                    await playIndexNow(i, startAt: startAt, paused: paused || cause.code == "deviceUnplugged", again: true, ifRev: ifRev)
                    return
                }
            }
            if let asked { refusedOn = asked }
            self.error = UiError(key: "err.play", name: label(of: path), cause: cause)
            // Waiting to resume, the place stays; another entry that didn't start waits in its
            // stead, from its start (as the play key would try it next).
            if waiting != nil && i != from { setWaiting(.start) }
            setIndexIfStill(i, path)
            // The output refused it in mid-track, and the core let the track go for the try: it
            // waits at its place, for Play or for its output to come back.
            if waiting == nil, startAt > 0, let s = try? await api.status(), !s.active, q.paths.indices.contains(q.index), q.paths[q.index] == path {
                setWaiting(Waiting(position: startAt, duration: now?.path == path ? now?.duration ?? 0 : 0))
            }
        }
        loading = false
        keepIfChanged()
        playOnIfDue()
        // (The web page follows by the `player` event; this shows the new state at once.)
        pollNow()
    }

    @discardableResult
    public func playIndex(_ i: Int) -> Task<Void, Never> {
        Task { await playIndexNow(i) }
    }

    /// Replace the queue with `paths` and play from `start` (library "Play"). With shuffle on,
    /// the rest follows in a random order. `from`: where in the library it was started (nil:
    /// elsewhere). `playOn`: a folder's tracks in the order shown, which go on into the next
    /// folder; anything else stops at its end.
    @discardableResult
    public func playPaths(_ paths: [String], start: Int, from: PlayedFrom? = nil, playOn: Bool = false) -> Task<Void, Never> {
        playedFrom = from
        return Task { await playPathsNow(paths, start: start, playOn: playOn) }
    }

    private func playPathsNow(_ paths: [String], start: Int, playOn: Bool = false) async {
        replacing += 1
        defer {
            replacing -= 1
            playOnIfDue()
        }
        playOnTail = playOn ? paths.last : nil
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

    /// Replace the queue with `paths` in a random order and play it (library "Shuffle"):
    /// shuffle switches on.
    @discardableResult
    public func playShuffled(_ paths: [String], from: PlayedFrom? = nil) -> Task<Void, Never> {
        if !paths.isEmpty { playedFrom = from }
        return Task { await playShuffledNow(paths) }
    }

    private func playShuffledNow(_ paths: [String]) async {
        guard !paths.isEmpty else { return }
        playOnTail = nil
        setShuffleFlag(true)
        var next = q.replacing(with: paths)
        next.index = -1
        setQueue(next.reordered(shuffledOrder(paths.count, first: -1)))
        // Before the first track opens: volume levelling treats a shuffled queue track by track.
        try? await api.setPlayModes(shuffle: true, repeat: repeatMode)
        await playIndexNow(0)
    }

    /// Append to the queue; start playing if nothing is.
    @discardableResult
    public func enqueue(_ paths: [String]) -> Task<Void, Never> {
        Task { await enqueueNow(paths) }
    }

    private func enqueueNow(_ paths: [String]) async {
        let first = q.paths.count
        // A fresh queue (nothing left of the one before, or none since the start): started from
        // nowhere in the library. Added to a queue still there, where it was started stays.
        if q.paths.isEmpty { playedFrom = nil }
        if !paths.isEmpty { playOnTail = nil }
        setQueue(q.appending(paths))
        // (Waiting to resume, a track is there, paused: what is added waits behind it.)
        if waiting == nil && (!status.active || status.finished) { await playIndexNow(first) }
    }

    // MARK: Opening files

    /// Dropped or picked files and folders (+page.svelte's `addPaths`): folders walked, the
    /// audio files in them added to the queue, which starts playing if nothing plays.
    @discardableResult
    public func addPaths(_ paths: [String]) -> Task<Void, Never> {
        Task { await addPathsNow(paths, play: false) }
    }

    /// The same, but the queue becomes these files and plays from the first (`-open`).
    @discardableResult
    public func openPaths(_ paths: [String], paused: Bool = false) -> Task<Void, Never> {
        Task { await addPathsNow(paths, play: true, paused: paused) }
    }

    private func addPathsNow(_ paths: [String], play: Bool, paused: Bool = false) async {
        guard !paths.isEmpty else { return }
        let expanded: [ExpandedFile]
        do {
            expanded = try await api.expandPaths(paths)
        } catch {
            self.error = UiError(key: "err.addFiles", cause: engineError(error))
            return
        }
        guard !expanded.isEmpty else {
            error = UiError(key: "err.noAudio", cause: EngineError(code: "other"))
            return
        }
        // Tracks of an album ripped to one file get their names from its CUE sheet.
        remember(labels: Dictionary(expanded.compactMap { f in f.title.map { (f.path, $0) } }) { _, new in new })
        let files = expanded.map(\.path)
        // (Opened from outside the library: the cover leads to the album.)
        if play { playedFrom = nil }
        if play && paused {
            // (Loaded and held at its start: nothing is heard.)
            playOnTail = nil
            setQueue(q.replacing(with: files))
            await playIndexNow(0, paused: true)
        } else if play {
            await playPathsNow(files, start: 0)
        } else {
            await enqueueNow(files)
        }
    }

    /// iPhone: files picked in the Files app, as copies the app made (`importing`): kept in the
    /// app's own music folder (`import_files`, which deletes the copies given), then added as
    /// any other files. `copies` are the copies' paths.
    @discardableResult
    public func importFiles(_ copies: [String]) -> Task<Void, Never> {
        Task {
            guard !copies.isEmpty else { return }
            do {
                let kept = try await api.importFiles(copies)
                await addPathsNow(kept, play: false)
            } catch {
                self.error = UiError(key: "err.addFiles", cause: engineError(error))
            }
        }
    }

    /// The app could not read what it was handed (a picked file it couldn't copy).
    public func failedToAdd(_ message: String) {
        error = UiError(key: "err.addFiles", cause: EngineError(code: "other", message: message))
    }

    public func remove(at i: Int) {
        guard q.paths.indices.contains(i) else { return }
        let (rest, current) = q.removing(at: i)
        if current && waiting != nil {
            // The track waited at taken out: the next one waits in its place, from its start
            // (nothing is loaded to stop).
            let next = waitingAfterRemoval(rest, removed: i)
            setWaiting(next != nil ? .start : nil)
            setQueue(next ?? rest)
            return
        }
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
        // (The place kept goes with the queue: that is what the listener means.)
        setWaiting(nil)
        playedFrom = nil
        playOnTail = nil
        ended = false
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
        // Waiting to resume: the track starts at the place, through the usual start.
        if let w = waiting, !testing {
            guard !loading else { return }
            if let move = waitingPlay(q, w) { await waitingMove(move) }
            return
        }
        guard status.hasLiveSignal else {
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

    /// A key's doing while waiting to resume (see ``WaitingMove``).
    private func waitingMove(_ move: WaitingMove) async {
        if let i = move.index { await playIndexNow(i, startAt: move.at) } else { await seekNow(move.at) }
    }

    private func nextNow() async {
        if waiting != nil && !testing {
            // Waiting to resume: the track after, from its start.
            if let move = waitingNext(q, repeatMode: repeatMode) { await waitingMove(move) }
            return
        }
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
        if waiting != nil && !testing {
            // Waiting to resume: the track before, from its start (at the queue's first, the
            // place goes back to its start, still without a sound).
            await waitingMove(waitingPrevious(q, repeatMode: repeatMode))
            return
        }
        if position() > 3 || (q.index <= 0 && repeatMode != "all") {
            await seekNow(0)
        } else {
            await playIndexNow(q.index > 0 ? q.index - 1 : q.paths.count - 1)
        }
    }

    @discardableResult
    public func seek(_ seconds: Double) -> Task<Void, Never> {
        // Waiting to resume, the place moves (and is kept), nothing more: no sound.
        if let w = waiting, !testing {
            setWaiting(w.seek(seconds, length: duration))
            return Task {}
        }
        // Shown at once, so the thumb doesn't jump back while the core catches up.
        status.position = seconds
        statusAt = .now
        return Task { await seekNow(seconds) }
    }

    private func seekNow(_ seconds: Double) async {
        if let w = waiting, !testing {
            setWaiting(w.seek(seconds, length: duration))
            return
        }
        status.position = seconds
        statusAt = .now
        try? await api.seek(seconds)
        // (A seek moves the place by more than the ten-second saves would catch up with.)
        keep()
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
        playOnIfDue()
    }

    private func pickRepeat(_ mode: String) {
        guard mode != repeatMode, repeatModes.contains(mode) else { return }
        repeatMode = mode
        settings.put("repeat", mode)
        mirrorModes()
        playOnIfDue()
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

    /// Read the outputs again; the picked one gone, what plays there pauses and the system's
    /// default takes its place, until the one gone is back (see ``leftBehind``). On the iPhone
    /// the one route there is becomes the one picked (``takeRoute(_:)``). False when they
    /// couldn't be read.
    @discardableResult
    public func refreshDevices(search: Bool? = nil) async -> Bool {
        do {
            deviceAsks += 1
            let mine = deviceAsks
            let list = try await api.listDevices(search: search ?? Self.isNetworkUid(selected))
            // (A list asked for before the one we have: an output plugged in since would seem gone.)
            guard mine > devicesFrom else { return true }
            devicesFrom = mine
            let gone = platform == .mac ? goneOutput(before: devices, after: list, selected: selected) : nil
            devices = list
            dopChanged()
            if let gone {
                // (A stand-in gone in turn leaves the first one awaited, not itself.)
                if leftBehind == nil || selected != standIn { leftBehind = gone.uid }
                pausing = Task { await pauseForGoneOutput() }
            }
            // (Another look at the outputs, meanwhile, waits for the pause too: the default must
            // not take over what still plays.)
            await pausing?.value
            // A network player answers a few seconds after start-up: don't give up on it. (The
            // iPhone has none: one named by a computer's settings backup gives way at once.)
            let awaited = platform == .mac && Self.isNetworkUid(selected)
            if !devices.contains(where: { $0.uid == selected }) && !awaited {
                let fallback = (devices.first { $0.isDefault } ?? devices.first)?.uid ?? ""
                if selected.isEmpty {
                    // Nothing picked yet (a first start): the default is taken as it is. What the
                    // core already plays goes on where it is, unrestarted.
                    selected = fallback
                    lastSelected = fallback
                    lastOutput = "\(fallback)|\(exclusive)"
                    settings.put("device", fallback)
                    dopChanged()
                } else if let local = devices.first(where: \.isDefault) ?? devices.first(where: { !$0.network }) {
                    // (No output of this computer's left: the one that went stays picked until
                    // there is one. Never a network player, which may be in another room.)
                    if platform == .iPhone {
                        await takeRoute(local)
                    } else {
                        selectOutput(local.uid)
                        if leftBehind != nil { standIn = local.uid }
                    }
                }
            } else if let back = leftBehind {
                // Back, and the stand-in still picked: picked again. (Not under a blind test,
                // which has the player: the look after it does it.)
                // (The music's place now: with no window on screen the last look can be long past.)
                if selected == standIn, !inBlindTest, devices.contains(where: { $0.uid == back }) { try? await catchUp() }
                if selected != standIn {
                    if leftBehind == back { leftBehind = nil }
                } else if !inBlindTest, leftBehind == back, let d = devices.first(where: { $0.uid == back }) {
                    if let again = comesBack(d, to: picked, plays: playing) {
                        leftBehind = nil
                        if again { moveByItself(to: back) }
                    } else {
                        lookAgainAfterCall()
                    }
                }
            }
            // An update from a version with one set of settings, where they couldn't be given
            // to an output at once: they become the picked output's (sent at once if the
            // start-up has sent the picked output's settings already).
            if let legacy = legacyDsp, devices.contains(where: { $0.uid == selected }) {
                storeDsp(selectedKey, legacy)
                if dspPushed { await applyDsp(dspOf(selectedKey)) }
            }
            // Settings kept for an output take its name as the list has it now (they may have
            // been stored while it was away, or it was renamed).
            var renamed = false
            for d in devices {
                if var e = dspByDevice[d.key], e.name != d.name {
                    e.name = d.name
                    dspByDevice[d.key] = e
                    renamed = true
                }
            }
            if renamed { settings.put("dspByDevice", encoding: dspByDevice) }
            return true
        } catch {
            self.error = UiError(key: "err.devices", cause: engineError(error))
            return false
        }
    }

    /// Play on output `uid` from now on (a track playing goes on there).
    public func pickDevice(_ uid: String) {
        plugs += 1
        leftBehind = nil
        testOutput = uid
        selectOutput(uid)
    }

    /// The picked output that went away: listed again, it is picked again, while ``standIn`` (the
    /// default that took its place) is still the one picked.
    @ObservationIgnored private var leftBehind: String?
    @ObservationIgnored private var standIn: String?
    /// The pause of what played on an output that went.
    @ObservationIgnored private var pausing: Task<Void, Never>?
    /// Bumped on every plug and every output picked by hand: a plug still waiting for its output
    /// gives way to whatever came after it.
    @ObservationIgnored private var plugs = 0
    /// The outputs changed during a blind test: looked at once it is over.
    @ObservationIgnored private var outputsMissed = false
    /// The output a blind test took the player on (or one picked by hand since).
    @ObservationIgnored private var testOutput = ""
    /// Reads of the outputs asked for so far, and the one ``devices`` came from.
    @ObservationIgnored private var deviceAsks = 0
    @ObservationIgnored private var devicesFrom = 0

    /// How long to wait for an output plugged in to be listed, before each look.
    static let plugWaits: [Duration] = [.zero, .milliseconds(500), .seconds(1), .seconds(2)]

    /// The system's outputs changed (the core's `outputs`): the list follows at once, and what
    /// plays moves to a DAC or headphones among the `arrived` (``pluggedOutput(_:devices:selected:)``),
    /// at its place, paused if it was, with that output's own processing; with ``playOnPlug``
    /// what is paused then plays there. Not during a blind test, nor the channel check. On the
    /// iPhone see ``routeChanged()``.
    @discardableResult
    func outputsChanged(_ arrived: [String]) -> Task<Void, Never> {
        if platform == .iPhone { return routeChanged() }
        if !arrived.isEmpty { plugs += 1 }
        let mine = plugs
        return Task {
            await loaded?.value
            // (An output left behind may be on its way back, listed a little later: looked for
            // as one plugged in is.)
            for wait in Self.plugWaits {
                try? await Task.sleep(for: wait)
                await trackOpened()
                if inBlindTest {
                    outputsMissed = true
                    return
                }
                let read = await refreshDevices()
                if arrived.isEmpty {
                    if read && leftBehind == nil { return }
                    continue
                }
                guard mine == plugs else { return }
                if arrived.allSatisfy({ uid in devices.contains { $0.uid == uid } }) { break }
            }
            if arrived.isEmpty { return }
            // (The one picked is among them: it was left behind, and is back. That is the choice,
            // whatever other outputs came with it.)
            if arrived.contains(selected) {
                let back = selected
                await movingByItself?.value
                // (Or it stands in for one that went at the same moment.)
                await switching?.value
                await playIfPlugged(back, mine)
                return
            }
            await trackOpened()
            // (Its place now: with no window on screen the last look can be long past.)
            try? await catchUp()
            guard mine == plugs, !loading, !testing, !inBlindTest,
                let d = pluggedOutput(arrived, devices: devices, selected: selected)
            else { return }
            leftBehind = nil
            await moveByItself(to: d.uid).value
            await playIfPlugged(d.uid, mine)
        }
    }

    /// "Play when headphones are connected": what is paused, stopped or waits to resume plays on
    /// output `uid`, which the plug `plug` (``plugs``) brought, once the track has moved there.
    /// Not if the output refused it (the one before is picked again then), went meanwhile, or
    /// another one was picked by hand since.
    private func playIfPlugged(_ uid: String, _ plug: Int) async {
        // (An output that is back is picked again whatever it is; only headphones and DACs start
        // the music.)
        func there() -> Bool { plug == plugs && selected == uid && devices.contains { $0.uid == uid && playsWhenPlugged($0) } }
        guard playOnPlug, there() else { return }
        // (With no window on screen the last look can be long past.)
        try? await catchUp()
        // (What is loaded on another output still wasn't moved.)
        let elsewhere = status.hasLiveSignal && now?.deviceUid.map { $0 != uid } == true
        guard there(), !elsewhere, pausedOnQueue else { return }
        NSLog("BitSpring: headphones connected: playing on there")
        await togglePauseNow()
    }

    /// Something of the queue's is paused, stopped or waits to resume (not a queue played to its
    /// end, nor during a test).
    private var pausedOnQueue: Bool {
        guard !testing, !inBlindTest, !ended, !loading, q.paths.indices.contains(q.index) else { return false }
        return waiting != nil || !status.active || (status.paused && !status.finished)
    }

    /// Move to output `uid`, plugged in or back, which nobody asked for by name. Listed, it may
    /// still refuse to open (another app has it, say), and the track had to end for the try: the
    /// music then goes on where it was. (Only then: a move that found nothing left to take along,
    /// the track over meanwhile, leaves the output picked.)
    @discardableResult
    private func moveByItself(to uid: String) -> Task<Void, Never> {
        let mine = plugs
        let (from, before, live) = (selected, (index: q.index, at: position(), paused: status.paused), canRestart)
        refusedOn = ""
        tried = nil
        selectOutput(uid)
        let moving = switching
        let move = Task {
            @MainActor func ours() -> Bool { refusedOn == uid && selected == uid && mine == plugs && !loading && !testing && !inBlindTest }
            await moving?.value
            guard live, ours() else { return }
            // (What the try itself took along: the music may have gone on, or paused, before it.)
            let (i, at, paused) = tried ?? before
            try? await catchUp()
            guard ours() else { return }
            selectOutput(from)
            await switching?.value
            if !status.hasLiveSignal, selected == from, !loading, !inBlindTest { await playIndexNow(i, startAt: at, paused: paused) }
        }
        movingByItself = move
        return move
    }

    /// The latest move nobody asked for by name, until it is settled where the music plays.
    @ObservationIgnored private var movingByItself: Task<Void, Never>?

    /// The headset left behind is back, but in a call (``comesBack(_:to:plays:)``). Its end isn't
    /// told as an output coming or going: looked at again every few seconds until then.
    private func lookAgainAfterCall() {
        guard callLook == nil else { return }
        callLook = Task { [weak self] in
            try? await Task.sleep(for: Self.callWait)
            guard let self else { return }
            callLook = nil
            // (A blind test has the player: the look after it does this.)
            if inBlindTest {
                outputsMissed = true
            } else if await !refreshDevices(), leftBehind != nil {
                lookAgainAfterCall()
            }
        }
    }

    @ObservationIgnored private var callLook: Task<Void, Never>?
    static let callWait: Duration = .seconds(3)

    /// After a blind test (``AbxStore``), before what it interrupted plays on: outputs that went
    /// or came meanwhile. True when the output picked went: the music must then wait, paused.
    func lookAtOutputsMissed() async -> Bool {
        if outputsMissed {
            outputsMissed = false
            // (The test's sound is over: the status still says it plays.)
            try? await catchUp()
            await refreshDevices()
        }
        // (Any other look at the outputs may have come first and taken the default.)
        return selected != testOutput
    }

    /// A track being opened goes to the output picked when it started: a switch of output waits
    /// for it (5 seconds at most), so that it moves that track, not the one before.
    private func trackOpened() async {
        for _ in 0..<100 where loading { try? await Task.sleep(for: .milliseconds(50)) }
    }

    /// Pause what plays: its output went. It stays paused on the output that takes over, and
    /// Play goes on there, as the listener chooses.
    private func pauseForGoneOutput() async {
        guard status.active, !status.finished, !testing, !inBlindTest else { return }
        try? await api.setPaused(true)
        // (The place the core paused at, before the other output takes the track on from there.)
        do { try await catchUp() } catch { status.paused = true }
    }

    /// Exclusive access (the Mac's switch): the DAC's rate follows each track, other apps are
    /// kept out.
    public func pickExclusive(_ on: Bool) {
        guard on != exclusive else { return }
        exclusive = on
        // Bit-perfect mode on a Mac's own output is exclusive access: without it, the mode is
        // off there too. (Sent before the switch below restarts what plays, which waits for it.)
        if !on && platform == .mac {
            let next = bitPerfectOutputs.filter(Self.isNetworkUid)
            if next != bitPerfectOutputs {
                keepBitPerfect(next)
                sendBitPerfect(next, restart: !canRestart)
            }
        }
        outputChanged()
    }

    /// DoP for the picked output, by its settings key (on Android the uid changes each time
    /// the DAC is plugged in, the key doesn't).
    public func setDop(_ on: Bool) {
        guard let key = device?.key else { return }
        let rest = dopDevices.filter { $0 != key }
        dopDevices = on ? rest + [key] : rest
        dopChanged()
    }

    /// Play on the output named `name` (or with that uid) from now on, its processing sent;
    /// false when there is no such output (nothing changes then). For launch arguments.
    public func useOutput(named name: String) async -> Bool {
        if devices.isEmpty { await refreshDevices() }
        guard let d = devices.first(where: { $0.name == name || $0.uid == name }) else { return false }
        selectOutput(d.uid)
        await applyDsp(dspOf(d.key), uid: d.uid)
        return true
    }

    /// The output's own volume, when it has one (a network player); nil: none.
    public func outputVolume(_ uid: String) async -> OutputVolume? {
        (try? await api.outputVolume(uid)) ?? nil
    }

    public func setOutputVolume(_ uid: String, _ volume: Int) {
        quietly { try await $0.setOutputVolume(uid, volume) }
    }

    /// The picked output is held at full volume while something plays on it. (Never one that
    /// can't be, whatever a restored backup names: the core leaves it alone, too.)
    public var fixedVolume: Bool { picked.map { $0.canFixVolume && fixedVolumeOutputs.contains($0.key) } == true }

    /// Output `key` (settings key) held at full volume from now on, or let go (it stays where it
    /// is). Nothing unless it is still the one picked: the listener said yes for that DAC, and
    /// the list may have moved on to another. On only where ``Device/canFixVolume`` says so, and
    /// asked for: with no volume control of its own, a DAC is at its loudest there.
    @discardableResult
    public func setFixedVolume(_ on: Bool, for key: String) -> Task<Void, Never> {
        guard platform == .mac, let d = picked, d.key == key, d.canFixVolume, on != fixedVolume else { return Task {} }
        let rest = fixedVolumeOutputs.filter { $0 != d.key }
        fixedVolumeOutputs = on ? rest + [d.key] : rest
        settings.put("fixedVolumeOutputs", fixedVolumeOutputs)
        return sendFixedVolume()
    }

    /// The outputs held at full volume to the core, one send at a time in the order made.
    @discardableResult
    private func sendFixedVolume() -> Task<Void, Never> {
        let (before, keys) = (fixedVolumeSends, fixedVolumeOutputs)
        fixedVolumeSent += 1
        let mine = fixedVolumeSent
        let sent = Task { [api] in
            await before?.value
            try? await api.setFixedVolumeOutputs(keys)
            if mine == fixedVolumeSent { fixedVolumeSends = nil }
        }
        fixedVolumeSends = sent
        return sent
    }

    /// The latest send while it is under way: the next one, and a track to start, wait for it.
    @ObservationIgnored private var fixedVolumeSends: Task<Void, Never>?
    @ObservationIgnored private var fixedVolumeSent = 0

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
        let moved = selected != lastSelected
        lastSelected = selected
        let uid = selected
        switching = Task { await switchOutput(uid, moved: moved) }
    }

    /// The latest switch of output, until what plays has moved.
    @ObservationIgnored private var switching: Task<Void, Never>?
    /// The output the last track started here plays on, and whether with exclusive access.
    @ObservationIgnored private var playedOn = ""
    @ObservationIgnored private var playedAlone = false
    /// The output that last refused a track.
    @ObservationIgnored private var refusedOn = ""
    /// What the latest switch of output started again there: the entry, its place, paused or not.
    @ObservationIgnored private var tried: (index: Int, at: Double, paused: Bool)?

    /// Another output (`moved`) or access mode: on another output, its own processing goes in
    /// first (the old output plays on meanwhile, untouched); then the track continues there.
    private func switchOutput(_ uid: String, moved: Bool) async {
        switches += 1
        let mine = switches
        if moved {
            filterStepped = nil
            dsdStepped = nil
            await applyDsp(dspOf(key(of: uid)), uid: uid)
            guard mine == switches else { return }
        }
        // (A track being opened goes first: opened for the output or the access before, it moves
        // too.)
        if loading {
            await trackOpened()
            if playedOn == uid && playedAlone == exclusive { return }
        }
        // Same position, same pause state: switching outputs while paused stays paused. (A blind
        // test begun meanwhile has the player.)
        guard mine == switches, canRestart, !inBlindTest, !loading else { return }
        let now = (index: q.index, at: position(), paused: status.paused)
        tried = now
        await playIndexNow(now.index, startAt: now.at, paused: now.paused)
    }

    /// iPhone: the route changed (the core's `outputs`), or may have. iOS has one at a time and
    /// chooses it itself: it is read again and picked, also with nothing loaded, so that Play
    /// goes there. Nothing starts here: what plays as headphones or a DAC are plugged in the core
    /// moves there itself (``followRoute()``), and what it pauses as they are pulled out is
    /// loaded again as the error comes (``loadOnRoute()``).
    @discardableResult
    private func routeChanged() -> Task<Void, Never> {
        Task {
            await loaded?.value
            await trackOpened()
            if inBlindTest {
                outputsMissed = true
                return
            }
            await refreshDevices()
        }
    }

    /// iPhone: `route`, the one there is, as the output picked, its own processing sent if the
    /// core wasn't told it yet (kept there until something plays on it).
    private func takeRoute(_ route: Device) async {
        selected = route.uid
        lastSelected = route.uid
        lastOutput = "\(route.uid)|\(exclusive)"
        settings.put("device", route.uid)
        filterStepped = nil
        dsdStepped = nil
        dopChanged()
        // (The impulse response shown was the other output's.)
        let known = told[selectedKey]
        ir = known?.ir
        let own = dspOf(selectedKey)
        if own != known?.settings ?? .defaults { await applyDsp(own) }
    }

    /// iPhone: the core started what plays anew by itself, on the route iOS has by then, whatever
    /// was picked: Play after a long pause, from the lock screen say (the AirPods put away while
    /// the app slept: the core's `find_device_to_play_on`), or headphones or a DAC plugged in as
    /// it played. That output is picked here too. The track already plays there: it starts again
    /// only for processing of that output's own the core wasn't told yet (``takeRoute(_:)``), or
    /// to go out as DSD: the core plays PCM on an output it wasn't told the mode of.
    private func followRoute() async {
        guard let on = now?.deviceUid, !selected.isEmpty, !testing, !inBlindTest else { return }
        if on != selected {
            guard let list = try? await api.listDevices(search: false),
                let route = list.first(where: { $0.uid == on }), !loading
            else { return }
            devices = list
            if route.uid != selected { await takeRoute(route) }
        }
        // (The output it played on before: the queue went on by itself, or a pause was long.)
        guard on != playedOn else { return }
        playedOn = on
        guard dop, !loading, let n = now, n.deviceUid == on, !n.signal.dop, n.signal.dsdOut == nil else { return }
        // (A reason it can't go as DSD: the mode is known, and nothing is won by another start.)
        if (n.signal.dsdRate != nil && n.signal.dsdNote == nil) || dsp.dsdOut != nil {
            await applyDsp(dsp)
        } else {
            try? await api.setDsdWire(on, dop: true)
        }
    }

    /// iPhone: what the core paused because its output went (the headphones pulled out) is loaded
    /// again on the route there is now, paused where it stands: its error goes, and Play goes on
    /// there. The core has the first word: what it starts anew by itself (Play pressed, something
    /// plugged in rather than pulled out) must not be paused again from here.
    private func loadOnRoute() async {
        try? await Task.sleep(for: Self.coreMoves)
        try? await catchUp()
        guard canRestart, status.paused, status.error != nil, !status.buffering, !inBlindTest, !loading,
            let on = now?.deviceUid, on != selected, devices.contains(where: { $0.uid == selected })
        else { return }
        await playIndexNow(q.index, startAt: position(), paused: true, ifRev: knownRev)
    }

    /// How long the core is given to go on by itself after an output's error.
    static let coreMoves: Duration = .milliseconds(300)

    @ObservationIgnored private var lastDop: Bool
    @ObservationIgnored private var lastDopDevice: String

    /// DoP switched for the current device: only a DSD track needs to restart, or any track
    /// while DSD output is chosen (it goes as DoP too). Not on a switch of output, which
    /// restarts the track itself once that output's settings are in.
    private func dopChanged() {
        settings.put("dopDevices", dopDevices)
        let sameDevice = selected == lastDopDevice
        lastDopDevice = selected
        guard dop != lastDop else { return }
        lastDop = dop
        if sameDevice && status.hasLiveSignal && q.index >= 0 && (now?.signal.dsdRate != nil || dsp.dsdOut != nil) {
            let (i, at, paused) = (q.index, position(), status.paused)
            Task { await playIndexNow(i, startAt: at, paused: paused) }
        }
    }

    /// A track is loaded and in the queue: a change of output or mode starts it again in place.
    /// (Not under a channel check: what sounds is its tone, not the queue's track.)
    private var canRestart: Bool { status.hasLiveSignal && q.index >= 0 && !testing }

    // MARK: Bit-perfect mode, per output

    /// The output picked, while it is listed: a network player not found yet has none.
    /// Bit-perfect mode goes by it, as the output sheet's switch does, not by ``device`` (which
    /// falls back to the system's default meanwhile: a switch shown there would act on another
    /// output).
    public var picked: Device? { devices.first { $0.uid == selected } }

    /// The picked output is in Bit-perfect mode.
    public var bitPerfectMode: Bool { picked.map { bitPerfectOutputs.contains($0.key) } == true }

    /// Bit-perfect mode on or off for the picked output, where it can be had
    /// (``bitPerfectOffer(_:platform:)``). On a Mac's own output it turns exclusive access on as
    /// well (off leaves it be). What plays there goes on in place without its processing, or
    /// with it again. The task ends when the core has it.
    @discardableResult
    public func setBitPerfectMode(_ on: Bool) -> Task<Void, Never> {
        guard let d = picked else { return Task {} }
        let offer = bitPerfectOffer(d, platform: platform)
        if on && !offer.possible { return Task {} }
        let rest = bitPerfectOutputs.filter { $0 != d.key }
        let next = on ? rest + [d.key] : rest
        guard next != bitPerfectOutputs else { return Task {} }
        keepBitPerfect(next)
        let takes = on && offer == .exclusive && !exclusive
        // What plays restarts once, in exclusive access, not shared first: the switch to it
        // restarts it, so the core's own restart is left out where that one will happen. (Not
        // if the mode left the output meanwhile: exclusive access turned off again took it out.)
        return sendBitPerfect(next, restart: !(takes && canRestart)) { [weak self] in
            guard let self, takes, bitPerfectOutputs.contains(d.key) else { return }
            pickExclusive(true)
        }
    }

    private func keepBitPerfect(_ next: [String]) {
        bitPerfectOutputs = next
        settings.put("bitPerfectOutputs", next)
    }

    /// The outputs in Bit-perfect mode to the core, one send at a time in the order made (the
    /// last is the core's). What plays restarts there if its output came in or left; a restart
    /// that failed says why, as a processing change does. `then` runs after, on success or not;
    /// `restart` false leaves the restart to it.
    @discardableResult
    private func sendBitPerfect(_ next: [String], restart: Bool = true, then: (@MainActor () -> Void)? = nil) -> Task<Void, Never> {
        let before = bitPerfectSends
        bitPerfectSent += 1
        let mine = bitPerfectSent
        let sent = Task { [api] in
            defer { bitPerfectDone(mine) }
            await before?.value
            do {
                let restarted = try await api.setBitPerfectOutputs(next, restart: restart) != nil
                if next == bitPerfectOutputs {
                    // The signal as the core has it after the restart, for the track shown if
                    // that is the one it restarted (one that began meanwhile has its own rev:
                    // the next poll brings it, with this signal).
                    if restarted, let fresh = (try? await api.nowPlaying()) ?? nil, var n = now, fresh.rev == n.rev, !testing {
                        signalSeq += 1
                        n.signal = fresh.signal
                        now = n
                    }
                    if error?.key == "err.dsp" { error = nil }
                }
                if restarted { pollNow() }
            } catch {
                self.error = UiError(key: "err.dsp", cause: engineError(error))
            }
            then?()
        }
        bitPerfectSends = sent
        return sent
    }

    /// The latest send of the outputs in Bit-perfect mode: the next one, and a track to start,
    /// wait for it.
    @ObservationIgnored private var bitPerfectSends: Task<Void, Never>?
    @ObservationIgnored private var bitPerfectSent = 0

    /// Send `mine` done: if it is the latest, nothing is under way any more.
    private func bitPerfectDone(_ mine: Int) {
        if mine == bitPerfectSent { bitPerfectSends = nil }
    }

    /// Every core store of `backup` reads as the core reads its own (``SettingsBackup/read(_:)``
    /// checks their shape only): one that wouldn't is set aside at the next start, its settings
    /// gone. The UI's own settings are no store of the core's.
    public func backupReads(_ backup: SettingsBackup.Backup) async -> Bool {
        for (name, text) in backup.files {
            guard let text, SettingsBackup.coreStores.contains(name) else { continue }
            guard (try? await api.storeReads(name, text)) == true else { return false }
        }
        return true
    }

    // MARK: Processing

    /// The processing the core was last told of each output (settings keys), with the impulse
    /// response it answered. One it wasn't told of has the defaults there.
    @ObservationIgnored private var told: [String: (settings: DspSettings, ir: IrInfo?)] = [:]

    /// Keep `next` as the output `key`'s own.
    private func storeDsp(_ key: String, _ next: DspSettings) {
        let name = devices.first { $0.key == key }?.name ?? dspByDevice[key]?.name ?? key
        dspByDevice[key] = DspEntry(name: name, settings: next)
        // Settings of their own now: the earlier versions' must not land on top of them.
        legacyDsp = nil
        settings.put("dspByDevice", encoding: dspByDevice)
    }

    /// Apply processing settings to output `uid` (the picked one unless said) and keep them as
    /// its own; a track playing there continues in place with the new chain.
    public func applyDsp(_ next: DspSettings, uid: String? = nil) async {
        let uid = uid ?? selected
        // No output at all: nothing to apply them to.
        guard !uid.isEmpty else { return }
        let key = key(of: uid)
        let before = dspOf(key)
        if key == selectedKey {
            if next.upsampleFilter != before.upsampleFilter || next.upsampleTaps != before.upsampleTaps { filterStepped = nil }
            if next.dsdOut != before.dsdOut || next.dsdOrder != before.dsdOrder { dsdStepped = nil }
        }
        do {
            let res = try await api.setDsp(uid, next, dop: dopDevices.contains(key))
            // An output that has only ever had the defaults gets no entry: nothing to copy from it.
            if dspByDevice[key] != nil || next != .defaults { storeDsp(key, next) }
            told[key] = (next, res.convolution)
            // The impulse response shown is the picked output's (it may have changed meanwhile).
            if selectedKey == key { ir = res.convolution }
            if let signal = res.signal, !testing {
                signalSeq += 1
                if var n = now {
                    n.signal = signal
                    now = n
                } else {
                    // The track isn't on show yet (the first poll is on its way): read it again.
                    nowStale = true
                }
            }
            if error?.key == "err.dsp" { error = nil }
            // The track restarted with the new chain: its level and load at once, not at the
            // next turn of the poll.
            if res.signal != nil { pollNow() }
        } catch {
            self.error = UiError(key: "err.dsp", cause: engineError(error))
            // An unreadable impulse response shouldn't take the rest of the settings down with it.
            if next.convolution != nil && next.convolution != before.convolution { return }
            if next.convolution != nil {
                var without = next
                without.convolution = nil
                await applyDsp(without, uid: uid)
            }
        }
    }

    /// The processor couldn't keep up and the core moved to a cheaper upsampling filter, already
    /// playing: take it into the settings of the output it played on, as they are kept (not sent
    /// back: nothing to restart). The panel says why only if that output is the picked one.
    private func adoptFilterStep(_ step: FilterStep?) {
        guard let step, step.seq != stepSeen else { return }
        stepSeen = step.seq
        var next = dspOf(step.deviceKey)
        next.upsampleFilter = step.filter
        if step.taps == 1_048_576 || step.taps == 65536 { next.upsampleTaps = step.taps! }
        storeDsp(step.deviceKey, next)
        told[step.deviceKey]?.settings = next
        if step.deviceKey == selectedKey { filterStepped = FilterStepped(filter: step.filter, taps: step.taps) }
        followSignal()
    }

    /// The same for the DSD output: the core went to a lower rate, the 5th-order modulator, or
    /// PCM, already playing.
    private func adoptDsdStep(_ step: DsdStep?) {
        guard let step, step.seq != dsdStepSeen else { return }
        dsdStepSeen = step.seq
        var next = dspOf(step.deviceKey)
        // A lower rate keeps the modulator, so a change of order means the order was the step.
        // What played before tells it (with the setting for a step taken while no screen saw it).
        let before = now?.signal.dsdOutOrder ?? next.dsdOrder
        let kind = step.dsdOut == nil ? "off" : step.order != nil && step.order != before ? "order" : "rate"
        let dsdOut = step.dsdOut.flatMap { [64, 128, 256].contains($0) ? $0 : nil }
        next.dsdOut = dsdOut
        if step.order == 5 || step.order == 7 { next.dsdOrder = step.order! }
        storeDsp(step.deviceKey, next)
        told[step.deviceKey]?.settings = next
        if step.deviceKey == selectedKey { dsdStepped = DsdStepped(dsdOut: dsdOut, order: step.order, kind: kind) }
        followSignal()
    }

    /// The track restarted with a step's settings: show its new signal path. (Unless newer
    /// processing answered while this was on its way: its signal is the newer one. At start-up
    /// the settings sent right after the step used to lose to this answer, when it came last.)
    private func followSignal() {
        let seq = signalSeq
        Task {
            guard let n = (try? await api.nowPlaying()) ?? nil, seq == signalSeq, var cur = now, !testing, n.path == cur.path else { return }
            cur.signal = n.signal
            now = cur
        }
    }

    // MARK: Playback settings

    /// Pause, seek and stop fade over a few milliseconds instead of clicking (`fades`).
    public private(set) var fades: Bool
    /// Tracks of different albums cross into each other over this many seconds; 0 = off
    /// (`crossfade`).
    public private(set) var crossfade: Double

    public func setFades(_ on: Bool) {
        fades = on
        settings.put("fades", on)
        quietly { try await $0.setFades(on) }
    }

    public func setCrossfade(_ secs: Double) {
        crossfade = secs
        settings.put("crossfade", secs)
        quietly { try await $0.setCrossfade(secs) }
    }

    // MARK: Processing, from the sheet

    /// Copy another output's processing (not its EQ) to the picked one.
    @discardableResult
    public func copyDsp(from key: String) -> Task<Void, Never> {
        guard let from = dspByDevice[key] else { return Task {} }
        return Task { await applyDsp(from.settings) }
    }

    /// The channel test on the picked output: `title` and `subtitle` name it on the player
    /// while it plays (3 seconds); then the queue's track plays again from its start.
    @discardableResult
    public func channelTest(title: String, subtitle: String) -> Task<Void, Never> {
        Task {
            guard !selected.isEmpty else { return }
            if let sends = fixedVolumeSends { await sends.value }
            do {
                let signal = try await api.channelTest(selected)
                testing = true
                error = nil
                now = NowPlaying(
                    path: "", title: title, artist: subtitle, album: nil, year: nil, cover: nil,
                    channels: 2, duration: 3, deviceName: deviceName, signal: signal, rev: knownRev
                )
            } catch {
                self.error = UiError(key: "err.test", cause: engineError(error))
            }
            pollNow()
        }
    }

    // MARK: The blind test

    /// What a blind test would interrupt: the queue's track playing (or paused) now, and where.
    public func interruption() -> Interrupted? {
        let i = q.index
        guard status.active, !status.finished, !testing, q.paths.indices.contains(i) else { return nil }
        return Interrupted(path: q.paths[i], index: i, position: position(), paused: status.paused)
    }

    /// A blind test takes the player (`true`) or gives it back.
    public func handOver(_ on: Bool) {
        inBlindTest = on
        if on { testOutput = selected }
        keepIfChanged()
        pollNow()
    }

    /// Play on what a blind test interrupted, from where it was, paused if it was.
    @discardableResult
    public func resume(_ was: Interrupted) -> Task<Void, Never> {
        Task { await playIndexNow(was.index, startAt: was.position, paused: was.paused) }
    }

    /// The app couldn't hand the core what was picked for processing (a picked impulse
    /// response it couldn't copy): said as a refusal of the core's is.
    public func failedToApply(_ message: String) {
        error = UiError(key: "err.dsp", cause: EngineError(code: "other", message: message))
    }

    // MARK: Volume levelling

    /// How much of the library has its loudness measured; nil when the core doesn't say.
    public func loudnessStatus() async -> LoudnessStatus? {
        try? await api.loudnessStatus()
    }

    /// Measure the library (or stop): answers how it stands then.
    public func loudnessAnalyze(_ start: Bool) async -> LoudnessStatus? {
        try? await api.loudnessAnalyze(start)
        return await loudnessStatus()
    }

    /// Write the measured loudness into the files' tags (or stop): answers how it stands then.
    public func loudnessWriteTags(_ start: Bool) async -> LoudnessStatus? {
        try? await api.loudnessWriteTags(start)
        return await loudnessStatus()
    }

    // MARK: The equalizer's state

    /// An earlier version's EQ goes to the output picked at launch (on Android the saved uid says
    /// nothing after a replug: there to the output picked now), then the state is read.
    private func loadEq() async {
        let uid = !launchDevice.isEmpty && !launchDevice.hasPrefix("android:") ? launchDevice : selected
        if !uid.isEmpty, let adopted = try? await api.eqAdopt(uid) { eqState = adopted }
        if let read = try? await api.eqState() { eqState = read }
        eqAdopted = true
    }

    /// The EQ state read again (the equalizer changed it).
    public func refreshEq() async {
        if let read = try? await api.eqState() { eqState = read }
    }

    /// The equalizer changed something (+page.svelte's `onstate` and `eqSignal`): its state for
    /// the summaries (the header, the processing sheet), and the new signal path when what plays
    /// restarted with it or its name changed.
    public func eqChanged(_ changed: EqChanged) {
        eqState = changed.state
        guard let signal = changed.signal, !testing else { return }
        signalSeq += 1
        if var n = now {
            n.signal = signal
            now = n
        } else {
            nowStale = true
        }
        pollNow()
    }

    /// The picked output, when headphone profiles may be offered for it: in the list, on
    /// Bluetooth, its EQ never set up there (no binding, nothing it last played) and not
    /// declined. Only once the EQ state is in and adopted.
    public var eqHintFor: Device? {
        guard eqAdopted, let eq = eqState, let d = devices.first(where: { $0.uid == selected }), d.transport == "Bluetooth" else { return nil }
        if eq.devices[d.key] != nil || eq.last[d.key] != nil || eqHintDismissed.contains(d.key) { return nil }
        return d
    }

    /// What the notice offers: the model, while every condition holds, for the output asked about.
    public var eqHint: String? {
        guard let d = eqHintFor, let answer = eqHintAnswer, answer.key == d.key else { return nil }
        return answer.model
    }

    /// Ask the core which headphones the picked output is (whenever ``eqHintFor`` changes). A
    /// later question makes the earlier answer stale, whenever it comes.
    public func askEqHint() async {
        eqHintAsked += 1
        let seq = eqHintAsked
        guard let d = eqHintFor else { return }
        let model = (try? await api.eqSuggest(name: d.name, transport: d.transport)) ?? nil
        if seq == eqHintAsked { eqHintAnswer = (d.key, model) }
    }

    /// Not to offer headphone profiles for the output with settings key `key` again.
    public func dismissEqHint(_ key: String) {
        guard !eqHintDismissed.contains(key) else { return }
        eqHintDismissed.append(key)
        settings.put("eqHintDismissed", eqHintDismissed)
    }

    // MARK: The phone remote and the local API

    private func onRemote(_ c: RemoteCommand) async {
        // Out of sight the status is as old as the last look at it: look now. (The system may
        // also ask to resume just as the queue ends, before the last poll.)
        if !visible || c.kind == "resume" { try? await catchUp() }
        // The test's sound only pauses, resumes and seeks: a track started from outside would
        // take the player from it.
        if inBlindTest {
            switch c.kind {
            case "toggle": try? await api.setPaused(!status.paused)
            case "resume": try? await api.setPaused(false)
            case "pause", "stop": try? await api.setPaused(true)
            case "seek": if let secs = c.secs { try? await api.seek(secs) }
            default: break
            }
            pollNow()
            return
        }
        switch c.kind {
        case "toggle": await togglePauseNow()
        // (The API's own: play and pause that say which, and stop.)
        case "resume":
            // (A queue that has ended starts again as by the play key, whether the core still
            // holds the output or not.)
            if waiting != nil || !status.hasLiveSignal {
                if !loading { await togglePauseNow() }
            } else if status.paused {
                try? await api.setPaused(false)
            }
        case "pause":
            if status.active && !status.paused { try? await api.setPaused(true) }
        case "stop":
            // (Waiting to resume, nothing is loaded to stop: the place stays.)
            if waiting == nil {
                try? await api.stop()
                showNow(nil)
            }
        case "next": await nextNow()
        case "prev": await previousNow()
        case "shuffle": await setShuffleNow(c.on ?? !shuffle)
        case "repeat": pickRepeat(c.mode ?? nextRepeat(repeatMode))
        case "seek": if let secs = c.secs { await seekNow(secs) }
        case "jump": if let i = c.index { await playIndexNow(i) }
        case "play":
            if let paths = c.paths {
                playedFrom = nil
                await playPathsNow(paths, start: c.index ?? 0)
            }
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

/// What the queue knows of an entry no library lists (``PlayerStore/details``).
public struct EntryDetails: Sendable, Hashable {
    public var artist: String?
    public var album: String?
    /// Seconds; nil: not known.
    public var duration: Double?

    public init(artist: String? = nil, album: String? = nil, duration: Double? = nil) {
        self.artist = artist
        self.album = album
        self.duration = duration
    }
}

/// Whether a file is at `path` (not a folder: one may well be called "Album.zip").
private func isFile(_ path: String) -> Bool {
    var folder: ObjCBool = false
    return FileManager.default.fileExists(atPath: path, isDirectory: &folder) && !folder.boolValue
}
