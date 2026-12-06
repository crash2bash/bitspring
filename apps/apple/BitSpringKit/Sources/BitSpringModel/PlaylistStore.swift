import BitSpringCore
import Foundation
import Observation

/// What a playlist command just did, for the line over the page (Playlists.svelte's `note`):
/// worded by the screen, in whatever language is on then.
public enum PlaylistNote: Sendable, Hashable {
    /// `pl.saved`: written there (a path).
    case saved(String)
    /// `pl.savedFiles`: written to the app's folder in Files (a file's name).
    case savedFiles(String)
}

/// What "Find missing on {service}" found (Playlists.svelte's note after `findMissing`): worded
/// by the screen, `pl.foundOn` (so many of the missing entries, on that service) or
/// `pl.foundNone` (none).
public struct FoundOnService: Sendable, Hashable {
    public var service: String
    public var found: Int
    /// How many entries were missing before.
    public var missing: Int

    public init(service: String, found: Int, missing: Int) {
        self.service = service
        self.found = found
        self.missing = missing
    }
}

/// The short line the picker leaves behind for a moment (picker.svelte.ts's `say`).
public enum PlaylistSaid: Sendable, Hashable {
    case added(String)
    case created(String)
    case removedFrom(String)
    case alreadyIn(String)

    /// Its key and the playlist's name.
    public var words: (key: String, name: String) {
        switch self {
        case .added(let n): ("pl.added", n)
        case .created(let n): ("pl.created", n)
        case .removedFrom(let n): ("pl.removedFrom", n)
        case .alreadyIn(let n): ("pl.alreadyIn", n)
        }
    }
}

/// What the picker is to add: one track (its ticks say which playlists hold it, and a tick
/// takes it out again), an album, the queue.
public struct PlaylistPick: Sendable, Hashable, Identifiable {
    public let id = UUID()
    public var entries: [PlaylistEntry]
    /// What is being added, in words: a track's title, an album's.
    public var title: String
    /// Under it: the artist, or how many tracks.
    public var subtitle: String?

    public init(entries: [PlaylistEntry], title: String, subtitle: String? = nil) {
        self.entries = entries
        self.title = title
        self.subtitle = subtitle
    }

    /// The one track's file (or stream), when one track is added.
    public var single: String? { entries.count == 1 ? entries[0].uri : nil }
}

/// A smart playlist being set up (SmartEditor.svelte's state): kept above the sheet, so a fold or
/// a resize keeps a half-filled rule.
public struct SmartDraft: Sendable, Hashable, Identifiable {
    /// A rule with an identity of its own, so a row and the field being typed in stay together
    /// when another rule is taken out.
    public struct Row: Sendable, Hashable, Identifiable {
        public let id: UUID
        public var rule: SmartRule

        public init(_ rule: SmartRule) {
            id = UUID()
            self.rule = rule
        }
    }

    /// The playlist's id; nil: a new one.
    public var id: String?
    public var name: String
    public var matchAll: Bool
    public var rows: [Row]
    public var sort: String
    public var limited: Bool
    /// The limit as typed.
    public var limit: String

    public init(id: String?, name: String, rules: SmartRules?) {
        self.id = id
        self.name = name
        matchAll = rules?.matchAll ?? true
        rows = (rules?.rules ?? [Smart.newRule]).map(Row.init)
        sort = rules?.sort ?? "album"
        limited = rules?.limit != nil
        limit = String(rules?.limit ?? 100)
    }

    public mutating func setField(_ row: Row.ID, _ field: String) {
        guard let i = rows.firstIndex(where: { $0.id == row }) else { return }
        rows[i].rule = Smart.withField(rows[i].rule, field)
    }

    public mutating func add() {
        rows.append(Row(Smart.newRule))
    }

    /// The rules to save.
    public var rules: SmartRules {
        Smart.toSave(matchAll: matchAll, rules: rows.map(\.rule), sort: sort, limited: limited, limit: Double(limit.trimmingCharacters(in: .whitespaces)))
    }
}

/// The playlists (Playlists.svelte, PlaylistPicker.svelte, AddToPlaylist.svelte; Android's
/// PlaylistsState): the list, the playlist open with its entries as the core finds them, every
/// command, the smart playlists' editor, the picker that adds to a playlist from anywhere, and
/// import and export. Its own store, held by the app above the screens: what is open, a name
/// being typed, a rule half filled in, the picker and its search outlive a fold or a resize.
///
/// The core sends no event of its own for playlists (the web UI asks again after each change,
/// and when the page opens); a smart playlist's tracks follow the library and the marks, so the
/// lists are asked for again on a `library` event and when the core has a change of the marks.
@MainActor
@Observable
public final class PlaylistStore {
    public private(set) var lists: [PlaylistSummary] = []
    /// The list has been fetched once (until then nothing is said about there being none).
    public private(set) var loaded = false

    /// The playlist open (its id): beside the list where there is room, pushed over it where not.
    public var openId: String? {
        didSet {
            guard openId != oldValue else { return }
            renaming = false
            editing = false
            foundOn = nil
            undo = nil
            confirmDelete = false
            if detail?.id != openId { detail = nil }
            if openId != nil { refreshDetail() }
        }
    }

    /// The open playlist's entries, as the core last said them.
    public private(set) var detail: PlaylistDetail?

    /// The last command's failure.
    public var error: EngineError?
    public var note: PlaylistNote?
    /// What the last "Find missing on {service}" found, until hidden or another playlist opens.
    public var foundOn: FoundOnService?
    /// What the last import found.
    public var report: [Imported]?
    /// Something to say over the page: an import's report, a failure, where an export went.
    public var hasMessages: Bool { report != nil || error != nil || note != nil }
    /// The entry just removed, until it is put back or another playlist opens.
    public private(set) var undo: RemovedEntry?
    /// Delete asks once ("Really delete?") for 4 seconds.
    public private(set) var confirmDelete = false
    @ObservationIgnored private var confirmTimer: Task<Void, Never>?

    /// The page's entries can be moved and taken out (the phone's Edit; the web UI's edit mode).
    public var editing = false
    /// The name is being typed over.
    public var renaming = false
    public var newName = ""

    /// The paste sheet is open, with what has been typed.
    public var pasting = false
    public var pasteText = ""
    public var pasteName = ""
    /// An import is running.
    public private(set) var busy = false
    /// The picker's choice is on its way (a second tap would add twice, or make two playlists).
    public private(set) var pickingBusy = false

    /// A smart playlist being set up (nil: the editor is closed).
    public var smartEdit: SmartDraft?

    /// The open panel (the document picker) is up for playlist files.
    public var choosingFiles = false
    /// An export asked for: the save panel (the document picker) is up for it.
    public var exporting: PlaylistFormat?

    // MARK: The picker

    /// What the picker is adding (nil: closed).
    public var picking: PlaylistPick? {
        didSet {
            guard picking?.id != oldValue?.id else { return }
            pickLists = nil
            having = []
            pickNaming = false
            pickName = ""
            pickQuery = ""
            pickError = nil
            if let picking { loadPicker(picking) }
        }
    }
    /// The playlists a track can go into (not smart ones), once fetched.
    public private(set) var pickLists: [PlaylistSummary]?
    /// Those that hold the one track being added already.
    public private(set) var having: Set<String> = []
    public var pickNaming = false
    public var pickName = ""
    public var pickQuery = ""
    public private(set) var pickError: EngineError?
    /// What the picker did, shown for a moment.
    public private(set) var said: PlaylistSaid?
    @ObservationIgnored private var saidTimer: Task<Void, Never>?

    public let player: PlayerStore
    @ObservationIgnored private let api: PlayerApi

    public init(api: PlayerApi, player: PlayerStore) {
        self.api = api
        self.player = player
    }

    // MARK: Fetching

    @ObservationIgnored private var events: Task<Void, Never>?

    /// From now on the core's `library` events and the marks it confirms bring the lists up to
    /// date (a smart playlist's tracks follow both). Once, at the start.
    public func load() {
        guard events == nil else { return }
        events = Task { [weak self, api] in
            for await event in api.events where event.name == "library" || event.name == "marks" {
                self?.followCore()
            }
        }
        watchMarks()
    }

    private func watchMarks() {
        withObservationTracking {
            _ = player.marks.confirmed
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.followCore()
                self?.watchMarks()
            }
        }
    }

    /// The library or the marks changed: the lists again (once they have been asked for), and the
    /// playlist open (its missing entries looked for again, a smart one's picked anew).
    private func followCore() {
        guard loaded else { return }
        Task { await refresh() }
    }

    @ObservationIgnored private var listSeq = 0
    @ObservationIgnored private var detailSeq = 0

    /// The list, and the playlist open, as the core has them now. A playlist open that is gone
    /// closes.
    public func refresh() async {
        listSeq += 1
        let seq = listSeq
        do {
            let all = try await api.playlists()
            guard seq == listSeq else { return }
            lists = all
            loaded = true
            if let id = openId, !all.contains(where: { $0.id == id }) {
                openId = nil
            } else if openId != nil {
                await fetchDetail()
            }
        } catch {
            if seq == listSeq { self.error = engineError(error) }
        }
    }

    @ObservationIgnored private var detailTask: Task<Void, Never>?

    private func refreshDetail() {
        detailTask = Task { await fetchDetail() }
    }

    private func fetchDetail() async {
        guard let id = openId else { return }
        detailSeq += 1
        let seq = detailSeq
        do {
            let d = try await api.playlist(id)
            guard seq == detailSeq, openId == id else { return }
            detail = d
        } catch {
            guard seq == detailSeq else { return }
            let e = engineError(error)
            // Deleted meanwhile (on another device of the remote, by another window): closed.
            if e.code == "playlistNotFound" { openId = nil } else { self.error = e }
        }
    }

    /// Waits until the playlist open is fetched (tests).
    public func detailSettled() async {
        await detailTask?.value
        if detail?.id != openId { await fetchDetail() }
    }

    // MARK: Playing

    private func remember(_ entries: [DetailEntry]) {
        player.remember(labels: Dictionary(entries.compactMap { e in e.uri.map { ($0, e.title) } }) { _, new in new })
    }

    /// The playlist open from entry `from` on (only what can play now: the queue skips nothing
    /// it is given).
    @discardableResult
    public func play(from: Int = 0) -> Task<Void, Never> {
        guard let detail else { return Task {} }
        let (ok, start) = playableFrom(detail.entries, from: from)
        guard !ok.isEmpty else { return Task {} }
        remember(ok)
        return player.playPaths(ok.compactMap(\.uri), start: start, from: PlayedFrom(.playlist, detail.id))
    }

    @discardableResult
    public func shuffle() -> Task<Void, Never> {
        guard let detail else { return Task {} }
        let ok = playableFrom(detail.entries).entries
        guard !ok.isEmpty else { return Task {} }
        remember(ok)
        return player.playShuffled(ok.compactMap(\.uri), from: PlayedFrom(.playlist, detail.id))
    }

    @discardableResult
    public func enqueue() -> Task<Void, Never> {
        guard let detail else { return Task {} }
        let ok = playableFrom(detail.entries).entries
        guard !ok.isEmpty else { return Task {} }
        remember(ok)
        return player.enqueue(ok.compactMap(\.uri))
    }

    // MARK: Editing

    /// Run a command; its failure is kept in ``error``. Then the list and the page again.
    @discardableResult
    private func run(_ command: @escaping @Sendable (PlayerApi) async throws -> Void) -> Task<Void, Never> {
        let api = api
        return Task {
            do {
                try await command(api)
                error = nil
            } catch {
                self.error = engineError(error)
            }
            await refresh()
        }
    }

    /// The open playlist's entries replaced (a reorder, a removal): shown at once, then saved.
    @discardableResult
    private func save(_ entries: [PlaylistEntry], shown: [DetailEntry]) -> Task<Void, Never> {
        guard let id = detail?.id else { return Task {} }
        detail?.entries = shown
        return run { try await $0.playlistUpdate(id, entries: entries) }
    }

    /// The entries dragged to another place (a plain playlist; a smart one picks its own order).
    @discardableResult
    public func move(from: IndexSet, to: Int) -> Task<Void, Never> {
        guard let detail, detail.smart == nil else { return Task {} }
        let shown = movedEntries(detail.entries, from: from, to: to)
        undo = nil
        return save(shown.map(\.entry), shown: shown)
    }

    /// Entry `i` taken out; "Undo" puts it back.
    @discardableResult
    public func remove(at i: Int) -> Task<Void, Never> {
        guard let detail, detail.smart == nil, detail.entries.indices.contains(i) else { return Task {} }
        var shown = detail.entries
        let gone = shown.remove(at: i)
        undo = RemovedEntry(id: detail.id, at: i, entry: gone.entry)
        return save(shown.map(\.entry), shown: shown)
    }

    /// Puts the entry just removed back where it was.
    @discardableResult
    public func putBack() -> Task<Void, Never> {
        guard let u = undo, let detail, detail.id == u.id else { return Task {} }
        undo = nil
        var shown = detail.entries
        shown.insert(DetailEntry(u.entry, available: true), at: min(u.at, shown.count))
        return save(u.putBack(into: detail.entries.map(\.entry)), shown: shown)
    }

    /// A new, empty playlist, open with its name ready to type over.
    @discardableResult
    public func create(name: String) -> Task<Void, Never> {
        let api = api
        return Task {
            do {
                let s = try await api.playlistCreate(name, entries: [])
                error = nil
                await refresh()
                openId = s.id
                newName = s.name
                renaming = true
            } catch {
                self.error = engineError(error)
            }
        }
    }

    /// The name typed over: saved (the core makes it unique), or left as it was when empty.
    @discardableResult
    public func rename() -> Task<Void, Never> {
        let name = newName.trimmingCharacters(in: .whitespaces)
        renaming = false
        guard let id = detail?.id ?? openId, !name.isEmpty, name != detail?.name else { return Task {} }
        detail?.name = name
        return run { try await $0.playlistUpdate(id, name: name) }
    }

    /// Delete: the first press asks ("Really delete?") for 4 seconds, the second deletes.
    @discardableResult
    public func delete() -> Task<Void, Never> {
        guard let id = openId else { return Task {} }
        confirmTimer?.cancel()
        guard confirmDelete else {
            confirmDelete = true
            confirmTimer = Task {
                try? await Task.sleep(for: .seconds(4))
                if !Task.isCancelled { confirmDelete = false }
            }
            return Task {}
        }
        return deleteNow()
    }

    /// Delete the open playlist now: for a place that asks first itself (the iPhone's menu,
    /// which closes on the first press, so the timed second press of `delete()` can't be seen).
    @discardableResult
    public func deleteNow() -> Task<Void, Never> {
        guard let id = openId else { return Task {} }
        confirmTimer?.cancel()
        confirmDelete = false
        openId = nil
        return run { try await $0.playlistDelete(id) }
    }

    /// A smart playlist's editor, for a new one or the one open.
    /// A new smart playlist's editor, whatever is open (the list's "New smart playlist": with a
    /// smart one open beside the list it would have edited that one).
    public func newSmart(defaultName: String) {
        smartEdit = SmartDraft(id: nil, name: defaultName, rules: nil)
    }

    public func editSmart(defaultName: String) {
        if let detail, let rules = detail.smart {
            smartEdit = SmartDraft(id: detail.id, name: detail.name, rules: rules)
        } else {
            smartEdit = SmartDraft(id: nil, name: defaultName, rules: nil)
        }
    }

    /// The editor's rules saved: a new smart playlist (opened), or the one edited.
    @discardableResult
    public func saveSmart(defaultName: String) -> Task<Void, Never> {
        guard let draft = smartEdit else { return Task {} }
        smartEdit = nil
        let name = draft.name.trimmingCharacters(in: .whitespaces).isEmpty ? defaultName : draft.name.trimmingCharacters(in: .whitespaces)
        let rules = draft.rules
        let api = api
        return Task {
            do {
                if let id = draft.id {
                    _ = try await api.playlistUpdate(id, name: name, smart: rules)
                    await refresh()
                } else {
                    let s = try await api.playlistCreate(name, entries: [], smart: rules)
                    await refresh()
                    openId = s.id
                }
                error = nil
            } catch {
                self.error = engineError(error)
            }
        }
    }

    // MARK: Import and export

    private func imported(_ made: [Imported]) async {
        report = made
        error = nil
        await refresh()
        if let first = made.first {
            openId = first.id
            await detailTask?.value
        }
    }

    /// Playlist files picked in the open panel, read by the core one after another.
    public func importFiles(_ paths: [String]) async {
        guard !paths.isEmpty else { return }
        busy = true
        defer { busy = false }
        var made: [Imported] = []
        do {
            for p in paths { made += try await api.playlistImportFile(p) }
            await imported(made)
        } catch {
            if !made.isEmpty { await imported(made) }
            self.error = engineError(error)
        }
    }

    /// The pasted list: a playlist (or several) named as typed, else `defaultName`. The sheet
    /// closes when it worked.
    public func importText(defaultName: String) async {
        let name = pasteName.trimmingCharacters(in: .whitespaces)
        busy = true
        defer { busy = false }
        do {
            let made = try await api.playlistImportText(pasteText, name: name.isEmpty ? defaultName : name)
            pasting = false
            pasteText = ""
            pasteName = ""
            await imported(made)
        } catch {
            self.error = engineError(error)
        }
    }

    /// A file name for the open playlist (the core's way: `/\:*?"<>|` made `_`).
    public func exportName(_ format: PlaylistFormat) -> String {
        let name = detail?.name ?? ""
        let safe = String(name.map { #"/\:*?"<>|"#.contains($0) ? "_" : $0 })
        return "\(safe).\(format.rawValue)"
    }

    /// The open playlist written by the core into `folder` (the app's own, to hand on), in
    /// `format`; the file's address.
    public func exportFile(_ format: PlaylistFormat, into folder: URL) async throws -> URL {
        guard let id = openId else { throw CoreError.other("no playlist open") }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: exportName(format))
        let at = try await api.playlistExport(id, path: url.path(percentEncoded: false))
        return URL(filePath: at)
    }

    /// The open playlist written by the core to `path` (where the save panel put it: written
    /// again by the core, which writes the paths of files below it relative to it).
    public func export(to path: String) async {
        guard let id = openId else { return }
        do {
            let at = try await api.playlistExport(id, path: path)
            note = .saved(at)
            error = nil
        } catch {
            self.error = engineError(error)
        }
    }

    /// iPhone: the open playlist written by the core into the app's folder in Files (where the
    /// web UI's iPhone export goes), said with its name.
    public func exportToFiles(_ format: PlaylistFormat) async {
        guard let id = openId else { return }
        do {
            let at = try await api.playlistExport(id, path: nil, format: format)
            note = .savedFiles(URL(filePath: at).lastPathComponent)
            error = nil
        } catch {
            self.error = engineError(error)
        }
    }

    /// "Find missing on {service}" (Playlists.svelte's `findMissing`): the open playlist's
    /// entries that can't play looked up on a streaming service signed in to, those found put in
    /// their place; then the page again.
    @discardableResult
    public func findMissing(on service: String) -> Task<Void, Never> {
        guard let detail, !busy else { return Task {} }
        let missing = detail.entries.filter { !$0.available }.count
        busy = true
        let id = detail.id
        return Task {
            defer { busy = false }
            do {
                let n = try await api.streamingFindMissing(playlist: id, service: service)
                if openId == id {
                    foundOn = FoundOnService(service: service, found: n, missing: missing)
                    error = nil
                }
                await refresh()
            } catch {
                if openId == id { self.error = engineError(error) }
            }
        }
    }

    public func failed(_ message: String) {
        error = EngineError(code: "other", message: message)
    }

    // MARK: Adding from anywhere

    /// Open the picker for `entries`.
    public func pick(_ entries: [PlaylistEntry], title: String, subtitle: String? = nil) {
        guard !entries.isEmpty else { return }
        picking = PlaylistPick(entries: entries, title: title, subtitle: subtitle)
    }

    private func loadPicker(_ pick: PlaylistPick) {
        let api = api
        Task {
            do {
                async let all = api.playlists()
                async let with = Self.holding(pick.single, api)
                let (lists, holding) = try await (all, with)
                guard picking?.id == pick.id else { return }
                // A smart playlist picks its own tracks.
                pickLists = lists.filter { !$0.smart }
                having = Set(holding)
                if pickLists?.isEmpty == true { pickNaming = true }
            } catch {
                guard picking?.id == pick.id else { return }
                pickError = engineError(error)
                pickLists = []
            }
        }
    }

    nonisolated private static func holding(_ uri: String?, _ api: PlayerApi) async throws -> [String] {
        guard let uri else { return [] }
        return try await api.playlistsWith(uri)
    }

    /// The playlists the picker lists: those whose names hold what is typed in its search.
    public var pickShown: [PlaylistSummary] {
        let q = pickQuery.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return pickLists ?? [] }
        return (pickLists ?? []).filter { $0.name.localizedStandardContains(q) }
    }

    /// The one track is in `p`: it holds it already (it comes out again by the same tick).
    public func holds(_ p: PlaylistSummary) -> Bool {
        picking?.single != nil && having.contains(p.id)
    }

    /// A playlist picked: what is being added goes in (or the one track comes out of a playlist
    /// that holds it); the picker closes and says what it did.
    @discardableResult
    public func pickInto(_ p: PlaylistSummary) -> Task<Void, Never> {
        guard let pick = picking, !pickingBusy else { return Task {} }
        let api = api
        let out = holds(p)
        pickingBusy = true
        return Task {
            defer { pickingBusy = false }
            do {
                if out, let uri = pick.single {
                    _ = try await api.playlistRemoveUri(p.id, uri: uri)
                    say(.removedFrom(p.name))
                } else {
                    let s = try await api.playlistAdd(p.id, entries: pick.entries)
                    // Everything was there already (an album added twice): nothing new went in.
                    say(s.count == p.count ? .alreadyIn(p.name) : .added(p.name))
                }
                picking = nil
                await refresh()
            } catch {
                pickError = engineError(error)
            }
        }
    }

    /// A new playlist made of what is being added, named as typed (else `defaultName`).
    @discardableResult
    public func pickCreate(defaultName: String) -> Task<Void, Never> {
        guard let pick = picking, !pickingBusy else { return Task {} }
        let typed = pickName.trimmingCharacters(in: .whitespaces)
        let api = api
        pickingBusy = true
        return Task {
            defer { pickingBusy = false }
            do {
                let s = try await api.playlistCreate(typed.isEmpty ? defaultName : typed, entries: pick.entries)
                say(.created(s.name))
                picking = nil
                await refresh()
            } catch {
                pickError = engineError(error)
            }
        }
    }

    private func say(_ what: PlaylistSaid) {
        said = what
        saidTimer?.cancel()
        saidTimer = Task {
            try? await Task.sleep(for: .seconds(2.6))
            if !Task.isCancelled { said = nil }
        }
    }
}
