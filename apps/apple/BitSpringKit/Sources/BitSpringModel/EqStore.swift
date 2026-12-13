import Foundation
import Observation

/// What the equalizer just did, for the line under the editor (Equalizer.svelte's `note`):
/// worded by the screen, in whatever language is on then.
public enum EqNote: Sendable, Hashable {
    /// `eq.imported`: this many presets came in.
    case imported(Int)
    /// `eq.saved`: written there (a path, or a file's name).
    case saved(String)
    /// `eq.copied`
    case copied
}

/// An export asked for: the format, and the preset shown or every preset (the backup).
public struct EqExport: Sendable, Hashable {
    public var format: EqFormat
    public var all: Bool

    public init(format: EqFormat, all: Bool) {
        self.format = format
        self.all = all
    }
}

/// The Equalizer tab's brain (Equalizer.svelte's script; Android's EqualizerState): the preset
/// the picked output shows, the draft being edited with its undo history, every command, the
/// headphone picker and the paste sheet. Its own store beside ``PlayerStore`` rather than more of
/// it: the editor's state (the draft, the bands selected, the undo steps, a save in flight) is
/// the screen's business, but it must outlive the screen's layout (a fold of the Duo, a resized
/// window) and be there for the hint that opens the picker from any tab. The EQ state itself
/// stays the player's (``PlayerStore/eqState``), so the player's signal card, the header and the
/// processing sheet follow every change at once (``PlayerStore/eqChanged(_:)``).
///
/// Edits apply as they happen and are written when a gesture ends: ``edit(_:final:)`` with
/// `final` false sends `eq_save` without a write (the engine plays it, the disk is left alone);
/// `final` true writes it and makes an undo step. One save is in flight at a time: what comes
/// meanwhile waits, the latest only, so a dragged band never floods the core and the sound
/// follows the finger as fast as the core takes it (the web's throttle, which has no timer).
/// There is no unsaved state beyond a gesture in progress: a typed field commits when it is left
/// or submitted, a drag when the finger lifts, so switching output or preset loses nothing.
@MainActor
@Observable
public final class EqStore {
    public let player: PlayerStore
    @ObservationIgnored private let api: PlayerApi

    public init(api: PlayerApi, player: PlayerStore) {
        self.api = api
        self.player = player
    }

    // MARK: Whose EQ, which preset

    /// The core's EQ state (the player keeps it, for the summaries elsewhere).
    public var eqs: EqState? { player.eqState }

    /// The output picked: whose EQ the screen shows and sets. Empty: no output at all.
    public var device: String { player.selected }
    /// Its settings key: what its EQ is kept under.
    public var deviceKey: String { player.selectedKey }
    /// The uid to hand the core; nil when there is no output at all.
    var target: String? { device.isEmpty ? nil : device }

    /// The output's name as the list has it, else as last seen (nil: not known).
    public var deviceName: String? {
        player.devices.first { $0.uid == device }?.name ?? player.dspDeviceName ?? (device.isEmpty ? nil : device)
    }

    /// The preset the editor shows: the one this output plays, else the one it played last,
    /// else the one chosen last anywhere.
    public var editId: String? { eqs.flatMap { EqMath.editId($0, key: deviceKey) } }
    public var editing: StoredPreset? { eqs?.preset(editId) }
    /// The preset shown is this output's: the EQ switch, kept through its Bit-perfect mode.
    public var bound: Bool { eqs.map { EqMath.heard($0, key: deviceKey) } ?? false }
    /// The preset shown plays on this output (not in its Bit-perfect mode, which passes it by).
    public var heard: Bool { !player.bitPerfectMode && bound }
    /// The preset shown is this output's, passed by its Bit-perfect mode.
    public var bypassedByMode: Bool { player.bitPerfectMode && bound }
    /// Compare is on (and only means something while the preset is heard).
    public var bypass: Bool { eqs?.bypass ?? false }

    // MARK: The editor

    /// The preset as edited: shown at once, sent as it changes.
    public private(set) var draft: EqPreset?
    @ObservationIgnored private var draftOf: String?
    /// The undo and redo steps (each a whole preset, the newest last in `past`).
    public private(set) var past: [EqPreset] = []
    public private(set) var future: [EqPreset] = []
    /// The draft as of the last undo step.
    @ObservationIgnored private var base: EqPreset?

    public var selectedBand: Int?
    /// A dot of the curve is held (a drag going on): the band list brings the selected band's
    /// row into view once it is let go, not under the finger.
    public var dotHeld = false
    /// ± dB the curve shows.
    public var range = 12
    /// The last command's failure.
    public var error: EngineError?
    public private(set) var note: EqNote?

    /// Delete asks once ("Delete?") for 3 seconds.
    public private(set) var confirmDelete = false
    @ObservationIgnored private var confirmTimer: Task<Void, Never>?

    /// The paste sheet is open, with what has been typed.
    public var pasting = false
    public var pasteText = ""
    public var pasteName = ""

    /// The headphone picker is open, with this in its search at first (nil: closed).
    public var picking: String?

    /// The open panel (the document picker) is up for preset files, or for an impulse response.
    public var choosingFiles = false
    public var choosingIr = false
    /// An export asked for: the save panel (the document picker) is up for it.
    public var exporting: EqExport?

    // MARK: From the core

    /// The screen came up: the state as it is now (another screen, the remote or an earlier
    /// session may have changed it).
    @discardableResult
    public func open() -> Task<Void, Never> {
        Task {
            do {
                player.eqChanged(EqChanged(state: try await api.eqState()))
                syncDraft()
                error = nil
            } catch {
                self.error = engineError(error)
            }
        }
    }

    /// Another output was picked, or the state came in: show its preset.
    public func follow() {
        if eqs != nil && draftOf != editId { syncDraft() }
    }

    private func applyChanged(_ changed: EqChanged, sync: Bool = true) {
        player.eqChanged(changed)
        if sync { syncDraft() }
    }

    private func syncDraft() {
        guard let p = editing else {
            draft = nil
            draftOf = nil
            return
        }
        if draftOf != p.id {
            past = []
            future = []
            selectedBand = nil
        }
        draft = p.preset
        draftOf = p.id
        base = p.preset
    }

    @discardableResult
    private func run(_ command: @escaping @MainActor (PlayerApi) async throws -> EqChanged) -> Task<Void, Never> {
        let api = api
        return Task {
            do {
                applyChanged(try await command(api))
                error = nil
            } catch {
                self.error = engineError(error)
            }
        }
    }

    // MARK: Edits: applied as they happen, written when a gesture ends

    private struct Pending {
        var id: String?
        var preset: EqPreset
        var persist: Bool
    }

    @ObservationIgnored private var inflight = false
    @ObservationIgnored private var queued: Pending?
    @ObservationIgnored private var pushing: Task<Void, Never>?

    private func push(_ p: EqPreset, persist: Bool) {
        let next = Pending(id: editId, preset: p, persist: persist)
        if inflight {
            // The latest only; written if any of those it replaces was to be.
            queued = Pending(id: next.id, preset: p, persist: persist || (queued?.id == next.id && queued?.persist == true))
            return
        }
        inflight = true
        let api = api
        let target = target
        pushing = Task {
            var job: Pending? = next
            while let j = job {
                do {
                    applyChanged(try await api.eqSave(j.id, j.preset, persist: j.persist, deviceUid: target), sync: false)
                    error = nil
                } catch {
                    self.error = engineError(error)
                }
                job = queued
                queued = nil
            }
            inflight = false
        }
    }

    /// Every edit sent has been answered (tests).
    public func settled() async {
        while let task = pushing {
            await task.value
            if !inflight { break }
        }
    }

    /// A change to the draft: heard at once; `final` (the gesture has ended) writes it and makes
    /// an undo step.
    public func edit(_ p: EqPreset, final: Bool) {
        draft = p
        if final, let b = base {
            if b != p {
                past = Array(past.suffix(99)) + [b]
                future = []
            }
            base = p
        }
        push(p, persist: final)
    }

    public func patch(_ change: (inout EqPreset) -> Void) {
        guard var d = draft else { return }
        change(&d)
        edit(d, final: true)
    }

    public func patchBand(_ i: Int, _ change: (inout EqBand) -> Void) {
        guard var d = draft, d.bands.indices.contains(i) else { return }
        change(&d.bands[i])
        edit(d, final: true)
    }

    /// Band `i` moved by a drag still going on (`final` false), or ended (`final` true).
    public func dragBand(_ i: Int, freq: Double, gain: Double?, final: Bool) {
        guard var d = draft, d.bands.indices.contains(i) else { return }
        d.bands[i].freq = freq
        if let gain { d.bands[i].gain = gain }
        guard final || d != draft else { return }
        edit(d, final: final)
    }

    /// The draft as it stands, written (the end of a gesture that changed it).
    public func commit() {
        guard let d = draft else { return }
        edit(d, final: true)
    }

    public var canUndo: Bool { !past.isEmpty }
    public var canRedo: Bool { !future.isEmpty }

    public func undo() {
        guard let d = draft, let prev = past.last else { return }
        future = [d] + future
        past.removeLast()
        base = prev
        draft = prev
        push(prev, persist: true)
    }

    public func redo() {
        guard let d = draft, let next = future.first else { return }
        past.append(d)
        future.removeFirst()
        base = next
        draft = next
        push(next, persist: true)
    }

    /// A band in the widest gap between the others, selected.
    public func addBand() {
        guard let d = draft else { return }
        patch { $0.bands.append(EqMath.newBand(freq: EqMath.newBandFreq(d.bands), q: 1.41)) }
        selectedBand = d.bands.count
    }

    /// A band where the curve was double-tapped, selected.
    public func addBand(freq: Double, gain: Double) {
        guard let d = draft else { return }
        patch { $0.bands.append(EqMath.newBand(freq: freq, gain: gain, q: 1.41)) }
        selectedBand = d.bands.count
    }

    public func removeBand(_ i: Int) {
        guard let d = draft, d.bands.indices.contains(i) else { return }
        patch { $0.bands.remove(at: i) }
        selectedBand = nil
    }

    /// The preset's new name (an empty one keeps the old).
    public func rename(_ name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let d = draft, !trimmed.isEmpty, trimmed != d.name else { return }
        patch { $0.name = trimmed }
    }

    // MARK: Presets

    /// A preset picked in the list starts playing on this output.
    @discardableResult
    public func choose(_ id: String) -> Task<Void, Never> {
        let device = device
        return run { try await $0.eqBindDevice(device, .preset(id)) }
    }

    /// Make `preset`: it starts playing on this output, and only here.
    @discardableResult
    public func create(_ preset: EqPreset) -> Task<Void, Never> {
        let target = target
        return run { try await $0.eqSave(nil, preset, persist: true, deviceUid: target) }
    }

    /// `base`, or with a number after it, whichever no preset is called yet.
    public func freshName(_ base: String) -> String {
        EqMath.uniqueName(base, eqs?.presets.map(\.name) ?? [])
    }

    /// A copy of the draft as a new preset (`name`: "… copy" in the UI language), playing here.
    @discardableResult
    public func duplicate(named name: String) -> Task<Void, Never> {
        guard var d = draft else { return Task {} }
        d.name = freshName(name)
        return create(d)
    }

    /// The first press arms it ("Delete?" for 3 seconds), the second deletes; the outputs that
    /// played it go to off.
    @discardableResult
    public func remove() -> Task<Void, Never> {
        guard let id = editId else { return Task {} }
        confirmTimer?.cancel()
        guard confirmDelete else {
            confirmDelete = true
            confirmTimer = Task {
                try? await Task.sleep(for: .seconds(3))
                if !Task.isCancelled { confirmDelete = false }
            }
            return Task {}
        }
        confirmDelete = false
        return run { try await $0.eqDelete(id) }
    }

    /// This output's EQ on (the preset the editor shows) or off.
    @discardableResult
    public func toggleOn() -> Task<Void, Never> {
        guard eqs != nil, let id = editId, !device.isEmpty else { return Task {} }
        let device = device
        let binding: DeviceEq = bound ? .off : .preset(id)
        return run { try await $0.eqBindDevice(device, binding) }
    }

    /// Compare on or off.
    @discardableResult
    public func toggleCompare() -> Task<Void, Never> {
        guard let on = eqs?.bypass else { return Task {} }
        return run { try await $0.eqSetBypass(!on) }
    }

    // MARK: Import and export

    /// New presets came in; the core has the first playing on this output already.
    public func afterImport(_ res: EqImported) {
        applyChanged(res.changed)
        note = .imported(res.ids.count)
    }

    /// Files picked in the open panel (or the document picker): each read by the core in turn.
    /// (The caller holds a picked file's security scope until the task ends.)
    @discardableResult
    public func importFiles(_ paths: [String]) -> Task<Void, Never> {
        let api = api
        let target = target
        return Task {
            do {
                for path in paths { afterImport(try await api.eqImportFile(path, deviceUid: target)) }
                error = nil
            } catch {
                self.error = engineError(error)
            }
        }
    }

    /// The pasted text as presets; `defaultName` (in the UI language) names one the text
    /// doesn't. The sheet closes when it worked; on a refusal it stays, with the error.
    @discardableResult
    public func importText(defaultName: String) -> Task<Void, Never> {
        let api = api
        let target = target
        let text = pasteText
        let name = pasteName.trimmingCharacters(in: .whitespacesAndNewlines)
        return Task {
            do {
                afterImport(try await api.eqImportText(text, name: name.isEmpty ? defaultName : name, deviceUid: target))
                pasting = false
                pasteText = ""
                pasteName = ""
                error = nil
            } catch {
                self.error = engineError(error)
            }
        }
    }

    /// The ids an export takes: the preset shown, or every preset (`all`: the backup).
    public func exportIds(all: Bool) -> [String] {
        all ? (eqs?.presets.map(\.id) ?? []) : (editId.map { [$0] } ?? [])
    }

    /// The name a save panel proposes (the web's): the preset's, "BitSpring EQ" for them all.
    public func exportName(_ format: EqFormat, all: Bool) -> String {
        let name = all ? "BitSpring EQ" : (draft?.name ?? "EQ")
        return "\(name)\(format == .graphicEq ? " GraphicEQ" : "").\(format.ext)"
    }

    /// The preset(s) as the core writes them in `format`, for a save panel to write; nil (and
    /// the error shown) when the core refuses.
    public func exportText(_ format: EqFormat, all: Bool) async -> String? {
        let ids = exportIds(all: all)
        guard !ids.isEmpty else { return nil }
        do {
            let text = try await api.eqExportText(ids, format: format)
            error = nil
            return text
        } catch {
            self.error = engineError(error)
            return nil
        }
    }

    /// The core wrote the file where the listener said (`where`: its path, or its name).
    public func exported(to place: String) {
        note = .saved(place)
    }

    /// The preset(s) written by the core into `folder` (a file to share); its URL.
    public func exportFile(_ format: EqFormat, all: Bool, into folder: URL) async throws -> URL {
        let ids = exportIds(all: all)
        let file = folder.appending(path: exportName(format, all: all).replacingOccurrences(of: "/", with: "_"))
        let written = try await api.eqExport(ids, format: format, path: file.path(percentEncoded: false))
        return URL(filePath: written)
    }

    /// The preset as Equalizer APO text, handed to `copy` (the clipboard).
    @discardableResult
    public func copyText(_ copy: @escaping @MainActor (String) -> Void) -> Task<Void, Never> {
        guard let id = editId else { return Task {} }
        let api = api
        return Task {
            do {
                copy(try await api.eqExportText([id], format: .apo))
                note = .copied
                error = nil
            } catch {
                self.error = engineError(error)
            }
        }
    }

    public func dismissNote() {
        note = nil
    }

    /// A failure outside the core (a picked file that couldn't be read), said as one of its.
    public func failed(_ message: String) {
        error = EngineError(code: "other", message: message)
    }

    // MARK: The headphone picker

    public func headphones() async throws -> [HeadphoneProfile] { try await api.eqHeadphones() }

    /// The built-in profiles, or none and why: the picker goes on to the catalogue all the same
    /// (HeadphonePicker.svelte's `onMount` asks for it whether they came or not).
    public func builtInProfiles() async -> (profiles: [HeadphoneProfile], error: EngineError?) {
        do {
            return (try await api.eqHeadphones(), nil)
        } catch {
            return ([], engineError(error))
        }
    }

    public func catalog(refresh: Bool) async throws -> [CatalogEntry] { try await api.eqCatalog(refresh: refresh) }

    /// A profile becomes a preset, playing on this output: a catalogue entry by its index, else
    /// a built-in one by its name.
    public func addProfile(name: String, index: Int?, source: String) async throws {
        let res = if let index {
            try await api.eqAddCatalog(index, name: name, source: source, deviceUid: target)
        } else {
            try await api.eqAddHeadphone(name, deviceUid: target)
        }
        afterImport(res)
    }
}
