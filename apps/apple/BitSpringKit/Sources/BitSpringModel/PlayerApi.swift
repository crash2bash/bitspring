import BitSpringCore
import Foundation

/// The commands the screens use, typed. Command and argument names are those of the web UI
/// (api.ts's `api` object and the Rust commands behind it), as Android's PlayerApi.kt has them.
/// Every call runs off the main actor (the backend's own business); an optional argument left
/// `nil` is left out, which the core reads as null.
public struct PlayerApi: Sendable {
    public let backend: any Backend

    public init(backend: any Backend) {
        self.backend = backend
    }

    public var events: AsyncStream<CoreEvent> { backend.events }

    public func status() async throws -> Status { try await backend.call("status") }
    public func nowPlaying() async throws -> NowPlaying? { try await backend.call("now_playing") }

    /// `search`: also look for network players (they answer a few seconds later).
    public func listDevices(search: Bool = false) async throws -> [Device] {
        try await backend.call("list_devices", ["search": search])
    }

    public func systemLocales() async throws -> [String] { try await backend.call("system_locales") }

    /// The loudest peak per channel (dBFS) since the last call.
    public func meter() async throws -> [Double] { try await backend.call("meter") }

    private struct SetQueue: Encodable {
        let paths: [String]
        let index: Int?
        let rev: Int64
    }

    /// The queue as the UI has it, and the entry playing: the core goes on from it by itself.
    public func setQueue(_ paths: [String], index: Int?, rev: Int64) async throws {
        try await backend.call("set_queue", SetQueue(paths: paths, index: index, rev: rev))
    }

    private struct PlayFile: Encodable {
        let path: String
        let deviceUid: String
        let exclusive: Bool
        let startAt: Double
        let dop: Bool
        let index: Int?
        let paused: Bool
        let ifRev: Int64?
    }

    /// `ifRev`: only while what is loaded is still what `now_rev` said then; else the core
    /// answers `playSuperseded` and what plays goes on.
    public func playFile(
        _ path: String, deviceUid: String, exclusive: Bool, startAt: Double = 0, dop: Bool = false,
        index: Int? = nil, paused: Bool = false, ifRev: Int64? = nil
    ) async throws -> NowPlaying {
        try await backend.call("play_file", PlayFile(path: path, deviceUid: deviceUid, exclusive: exclusive, startAt: startAt, dop: dop, index: index, paused: paused, ifRev: ifRev))
    }

    /// Fade over a few ms at pause, seek, stop and a change of track (applies at once).
    public func setFades(_ on: Bool) async throws { try await backend.call("set_fades", ["on": on]) }

    /// Crossfades between tracks of different albums, `secs` long; 0 = off.
    public func setCrossfade(_ secs: Double) async throws { try await backend.call("set_crossfade", ["secs": secs]) }

    public func setPaused(_ paused: Bool) async throws { try await backend.call("set_paused", ["paused": paused]) }
    public func seek(_ seconds: Double) async throws { try await backend.call("seek", ["seconds": seconds]) }
    public func stop() async throws { try await backend.call("stop") }

    private struct PlayModes: Encodable {
        let shuffle: Bool
        let `repeat`: String
    }

    /// How shuffle and repeat stand ("off" | "all" | "one"): the core goes by them when a track ends.
    public func setPlayModes(shuffle: Bool, repeat: String) async throws {
        try await backend.call("set_play_modes", PlayModes(shuffle: shuffle, repeat: `repeat`))
    }

    /// Dropped or picked files and folders as a flat list of audio files: folders walked, in
    /// path order (an album lands in track order), an album ripped to one file with a CUE sheet
    /// as its tracks.
    public func expandPaths(_ paths: [String]) async throws -> [ExpandedFile] {
        try await backend.call("expand_paths", ["paths": paths])
    }

    /// iPhone: copies of picked files, moved into the app's own music folder (Documents, which
    /// is the library there); answers the kept files, in the given order. The files given are
    /// deleted once copied: pass only copies the app made.
    public func importFiles(_ paths: [String]) async throws -> [String] {
        try await backend.call("import_files", ["paths": paths])
    }

    private struct SetDsp: Encodable {
        let deviceUid: String
        let settings: DspSettings
        let dop: Bool?

        func encode(to encoder: any Encoder) throws {
            try settings.encode(to: encoder)
            var c = encoder.container(keyedBy: Key.self)
            try c.encode(deviceUid, forKey: .deviceUid)
            try c.encodeIfPresent(dop, forKey: .dop)
        }

        enum Key: String, CodingKey { case deviceUid, dop }
    }

    /// The processing of output `deviceUid`: kept for it, and what plays there continues in
    /// place with it (only if it plays there).
    public func setDsp(_ deviceUid: String, _ settings: DspSettings, dop: Bool? = nil) async throws -> DspResult {
        try await backend.call("set_dsp", SetDsp(deviceUid: deviceUid, settings: settings, dop: dop))
    }

    private struct SetDsdWire: Encodable {
        let deviceUid: String
        let dop: Bool
        // (Native DSD is Android's own USB driver's.)
        let native = false
    }

    /// How DSD goes to output `deviceUid`, on which something plays that needn't start again for
    /// it (a PCM track): the queue's next DSD track goes that way.
    public func setDsdWire(_ deviceUid: String, dop: Bool) async throws {
        try await backend.call("set_dsd_wire", SetDsdWire(deviceUid: deviceUid, dop: dop))
    }

    private struct BitPerfectOutputs: Encodable {
        let keys: [String]
        let restart: Bool
    }

    /// The outputs (settings keys) in Bit-perfect mode, all of them: no processing, no EQ, no
    /// crossfade and no fades there, whatever is kept for them (kept as it is, for when the mode
    /// is off). What plays restarts in place if its output came in or left: its new signal path,
    /// else nil. `restart` false: what plays isn't restarted for it (the caller is about to
    /// restart it).
    @discardableResult
    public func setBitPerfectOutputs(_ keys: [String], restart: Bool = true) async throws -> Signal? {
        try await backend.call("set_bit_perfect_outputs", BitPerfectOutputs(keys: keys, restart: restart))
    }

    private struct StoreReads: Encodable {
        let name: String
        let text: String
    }

    /// `text` reads as the core's store `name` ("eq.json", "playlists.json") does at a start, by
    /// that store's own reader (a settings backup's file, before it replaces a working one).
    public func storeReads(_ name: String, _ text: String) async throws -> Bool {
        try await backend.call("store_reads", StoreReads(name: name, text: text))
    }

    /// A network player's own volume (0...100), or nil.
    public func outputVolume(_ uid: String) async throws -> OutputVolume? {
        try await backend.call("output_volume", ["uid": uid])
    }

    private struct SetVolume: Encodable {
        let uid: String
        let volume: Int
    }

    public func setOutputVolume(_ uid: String, _ volume: Int) async throws {
        try await backend.call("set_output_volume", SetVolume(uid: uid, volume: volume))
    }

    /// The outputs (settings keys) held at full volume while something plays on them, all of
    /// them: those not named are let go, and stay where they are. The Mac's own outputs only.
    public func setFixedVolumeOutputs(_ keys: [String]) async throws {
        try await backend.call("set_fixed_volume_outputs", ["keys": keys])
    }

    /// A low tone on the left, then a high one on the right, on output `deviceUid`, at a rate
    /// it runs at already, past every processing: answers the test's signal path.
    public func channelTest(_ deviceUid: String) async throws -> Signal {
        try await backend.call("channel_test", ["deviceUid": deviceUid])
    }

    // MARK: Volume levelling

    public func loudnessStatus() async throws -> LoudnessStatus { try await backend.call("loudness_status") }

    /// Measure every library track not measured yet, in the background (`start`), or stop.
    public func loudnessAnalyze(_ start: Bool) async throws { try await backend.call("loudness_analyze", ["start": start]) }

    /// Write what was measured into the library files' tags (ReplayGain), or stop doing so.
    public func loudnessWriteTags(_ start: Bool) async throws { try await backend.call("loudness_write_tags", ["start": start]) }

    private struct Rev: Encodable {
        let rev: Int64?
    }

    /// The dynamics measured so far (DR, loudness range) by track and by album; nothing in them
    /// when nothing changed since `rev` (nil: everything).
    public func dynamics(_ rev: Int64?) async throws -> DynamicsUpdate { try await backend.call("dynamics", Rev(rev: rev)) }

    // MARK: The quality check and the rip check

    /// What is known already of `paths` (nil where a file hasn't been checked, or changed).
    public func qualityCached(_ paths: [String]) async throws -> [QualityReport?] {
        try await backend.call("quality_cached", ["paths": paths])
    }

    /// Check one track (the whole file is decoded: seconds); the same pass measures its dynamics.
    public func qualityCheck(_ path: String) async throws -> QualityReport {
        try await backend.call("quality_check", ["path": path])
    }

    /// An earlier rip check of the album whose tracks are `paths` (in disc order), if its files
    /// are as they were.
    public func ripCached(_ paths: [String]) async throws -> RipResult? {
        try await backend.call("rip_cached", ["paths": paths])
    }

    /// (done, total) tracks read by the rip check that runs now; nil: none runs.
    public func ripProgress() async throws -> [Int]? { try await backend.call("rip_progress") }

    /// Read the album, then ask the CUETools Database once (the one thing that goes online).
    public func ripCheck(_ paths: [String]) async throws -> RipResult {
        try await backend.call("rip_check", ["paths": paths])
    }

    // MARK: The blind test

    private struct AbxStart: Encodable {
        let kind: String
        let a: String
        let b: String?
        let deviceUid: String
        let exclusive: Bool
        let trials: Int
    }

    /// Prepare a test on output `deviceUid` (seconds: both are decoded whole) and play A.
    public func abxStart(_ kind: AbxRequest.Kind, a: String, b: String?, deviceUid: String, exclusive: Bool, trials: Int) async throws -> AbxInfo {
        try await backend.call("abx_start", AbxStart(kind: kind.rawValue, a: a, b: b, deviceUid: deviceUid, exclusive: exclusive, trials: trials))
    }

    public func abxListen(_ which: AbxWhich) async throws { try await backend.call("abx_listen", ["which": which.rawValue]) }

    /// How many trials (before the first answer only): answers the count that holds.
    public func abxSetTrials(_ n: Int) async throws -> Int { try await backend.call("abx_set_trials", ["trials": n]) }

    public func abxAnswer(isA: Bool) async throws -> AbxProgress { try await backend.call("abx_answer", ["isA": isA]) }
    public func abxAgain() async throws { try await backend.call("abx_again") }
    /// The test's sound stops; the prepared tracks are let go.
    public func abxStop() async throws { try await backend.call("abx_stop") }

    // MARK: The equalizer

    public func eqState() async throws -> EqState { try await backend.call("eq_state") }

    /// Take over an earlier version's one EQ for every output (done once; later calls do
    /// nothing): it becomes the EQ of output `deviceUid`. Answers the state after it.
    public func eqAdopt(_ deviceUid: String) async throws -> EqState {
        let changed: EqChanged = try await backend.call("eq_adopt", ["deviceUid": deviceUid])
        return changed.state
    }

    private struct EqSave: Encodable {
        let id: String?
        let preset: EqPreset
        let persist: Bool
        let deviceUid: String?

        func encode(to encoder: any Encoder) throws {
            var c = encoder.container(keyedBy: Key.self)
            // (null: a new preset; no output at all.)
            try c.encode(id, forKey: .id)
            try c.encode(preset, forKey: .preset)
            try c.encode(persist, forKey: .persist)
            try c.encode(deviceUid, forKey: .deviceUid)
        }

        enum Key: String, CodingKey { case id, preset, persist, deviceUid }
    }

    /// Edits to preset `id`, heard at once; written to disk only with `persist` (a gesture has
    /// ended). No id, or one that isn't there: a new preset, playing on output `deviceUid` and
    /// only there.
    public func eqSave(_ id: String?, _ preset: EqPreset, persist: Bool, deviceUid: String?) async throws -> EqChanged {
        try await backend.call("eq_save", EqSave(id: id, preset: preset, persist: persist, deviceUid: deviceUid))
    }

    /// The outputs that played it go to off.
    public func eqDelete(_ id: String) async throws -> EqChanged { try await backend.call("eq_delete", ["id": id]) }

    /// Compare: the music without the EQ, at its average loudness.
    public func eqSetBypass(_ bypass: Bool) async throws -> EqChanged { try await backend.call("eq_set_bypass", ["bypass": bypass]) }

    private struct BindDevice: Encodable {
        let deviceUid: String
        let binding: DeviceEq
    }

    /// What output `deviceUid` plays: off, or a preset.
    public func eqBindDevice(_ deviceUid: String, _ binding: DeviceEq) async throws -> EqChanged {
        try await backend.call("eq_bind_device", BindDevice(deviceUid: deviceUid, binding: binding))
    }

    private struct ImportFile: Encodable {
        let path: String
        let deviceUid: String?

        func encode(to encoder: any Encoder) throws {
            var c = encoder.container(keyedBy: Key.self)
            try c.encode(path, forKey: .path)
            try c.encode(deviceUid, forKey: .deviceUid)
        }

        enum Key: String, CodingKey { case path, deviceUid }
    }

    /// Presets from a file in any format the core reads; the first plays on output `deviceUid`.
    public func eqImportFile(_ path: String, deviceUid: String?) async throws -> EqImported {
        try await backend.call("eq_import_file", ImportFile(path: path, deviceUid: deviceUid))
    }

    private struct ImportText: Encodable {
        let text: String
        let name: String
        let deviceUid: String?

        func encode(to encoder: any Encoder) throws {
            var c = encoder.container(keyedBy: Key.self)
            try c.encode(text, forKey: .text)
            try c.encode(name, forKey: .name)
            try c.encode(deviceUid, forKey: .deviceUid)
        }

        enum Key: String, CodingKey { case text, name, deviceUid }
    }

    /// Presets from pasted text; `name` names one the text doesn't name.
    public func eqImportText(_ text: String, name: String, deviceUid: String?) async throws -> EqImported {
        try await backend.call("eq_import_text", ImportText(text: text, name: name, deviceUid: deviceUid))
    }

    /// The headphone profiles built into the core.
    public func eqHeadphones() async throws -> [HeadphoneProfile] { try await backend.call("eq_headphones") }

    private struct AddHeadphone: Encodable {
        let name: String
        let deviceUid: String?

        func encode(to encoder: any Encoder) throws {
            var c = encoder.container(keyedBy: Key.self)
            try c.encode(name, forKey: .name)
            try c.encode(deviceUid, forKey: .deviceUid)
        }

        enum Key: String, CodingKey { case name, deviceUid }
    }

    /// A built-in profile as a preset, playing on output `deviceUid`.
    public func eqAddHeadphone(_ name: String, deviceUid: String?) async throws -> EqImported {
        try await backend.call("eq_add_headphone", AddHeadphone(name: name, deviceUid: deviceUid))
    }

    /// AutoEQ's whole catalogue (thousands of entries), downloaded by the core once a month and
    /// kept; `refresh` fetches it again now.
    public func eqCatalog(refresh: Bool) async throws -> [CatalogEntry] { try await backend.call("eq_catalog", ["refresh": refresh]) }

    private struct AddCatalog: Encodable {
        let index: Int
        let name: String
        let source: String
        let deviceUid: String?

        func encode(to encoder: any Encoder) throws {
            var c = encoder.container(keyedBy: Key.self)
            try c.encode(index, forKey: .index)
            try c.encode(name, forKey: .name)
            try c.encode(source, forKey: .source)
            try c.encode(deviceUid, forKey: .deviceUid)
        }

        enum Key: String, CodingKey { case index, name, source, deviceUid }
    }

    /// Catalogue entry `index` as ``eqCatalog(refresh:)`` listed it (`name` and `source` check it
    /// is still that one) as a preset, playing on output `deviceUid`.
    public func eqAddCatalog(_ index: Int, name: String, source: String, deviceUid: String?) async throws -> EqImported {
        try await backend.call("eq_add_catalog", AddCatalog(index: index, name: name, source: source, deviceUid: deviceUid))
    }

    /// The headphones a Bluetooth output looks like, as the correction profiles name them; nil
    /// when its name says nothing (or it isn't Bluetooth).
    public func eqSuggest(name: String, transport: String) async throws -> String? {
        try await backend.call("eq_suggest", ["name": name, "transport": transport])
    }

    private struct Export: Encodable {
        let ids: [String]
        let format: EqFormat
        let path: String?

        func encode(to encoder: any Encoder) throws {
            var c = encoder.container(keyedBy: Key.self)
            try c.encode(ids, forKey: .ids)
            try c.encode(format, forKey: .format)
            try c.encode(path, forKey: .path)
        }

        enum Key: String, CodingKey { case ids, format, path }
    }

    /// The presets `ids` written to `path` in `format` (nil: the app's export folder); answers
    /// where the file went.
    public func eqExport(_ ids: [String], format: EqFormat, path: String?) async throws -> String {
        try await backend.call("eq_export", Export(ids: ids, format: format, path: path))
    }

    private struct ExportText: Encodable {
        let ids: [String]
        let format: EqFormat
    }

    /// The presets `ids` as text in `format` (for the clipboard).
    public func eqExportText(_ ids: [String], format: EqFormat) async throws -> String {
        try await backend.call("eq_export_text", ExportText(ids: ids, format: format))
    }

    // MARK: Settings

    public func remoteStatus() async throws -> RemoteStatus { try await backend.call("remote_status") }
    public func remoteEnable(_ enabled: Bool) async throws -> RemoteStatus { try await backend.call("remote_enable", ["enabled": enabled]) }
    /// A new token: the old address stops working.
    public func remoteNewAddress() async throws -> RemoteStatus { try await backend.call("remote_new_address") }

    /// The crash reports of earlier runs, kept on this device; nil: none.
    public func crashReport() async throws -> String? { try await backend.call("crash_report") }
    public func crashDismiss() async throws { try await backend.call("crash_dismiss") }

    public func updateCheck() async throws -> UpdateCheck { try await backend.call("update_check") }

    public func marks() async throws -> Marks { try await backend.call("marks") }

    private struct MarkFavorite: Encodable {
        let path: String
        let on: Bool
    }

    /// Answers with the marks' new `rev`.
    public func markFavorite(_ path: String, on: Bool) async throws -> Int64 {
        try await backend.call("mark_favorite", MarkFavorite(path: path, on: on))
    }

    private struct MarkRating: Encodable {
        let path: String
        let rating: Int
    }

    /// `rating`: 1 to 5; 0 takes the stars away. Answers with the marks' new `rev`.
    public func markRating(_ path: String, rating: Int) async throws -> Int64 {
        try await backend.call("mark_rating", MarkRating(path: path, rating: rating))
    }

    private struct MarkAlbum: Encodable {
        let id: String
        let on: Bool
    }

    /// The heart on an album (by its library id). Answers with the marks' new `rev`.
    public func markAlbum(_ id: String, on: Bool) async throws -> Int64 {
        try await backend.call("mark_album", MarkAlbum(id: id, on: on))
    }

    // MARK: The library

    public func libraryStatus() async throws -> LibraryStatus { try await backend.call("library_status") }
    public func libraryAlbums() async throws -> [Album] { try await backend.call("library_albums") }
    public func libraryTracks() async throws -> [LibTrack] { try await backend.call("library_tracks") }

    /// A folder into the library (the Mac; the sandbox's bookmark for it is made by the core).
    public func libraryAddFolder(_ path: String) async throws -> LibraryStatus {
        try await backend.call("library_add_folder", ["path": path])
    }

    public func libraryRemoveFolder(_ path: String) async throws -> LibraryStatus {
        try await backend.call("library_remove_folder", ["path": path])
    }

    /// Leave a folder, with everything in it, out of the library.
    public func librarySkipFolder(_ path: String) async throws -> LibraryStatus {
        try await backend.call("library_skip_folder", ["path": path])
    }

    public func libraryUnskipFolder(_ path: String) async throws -> LibraryStatus {
        try await backend.call("library_unskip_folder", ["path": path])
    }

    private struct Subfolders: Encodable {
        let path: String?

        func encode(to encoder: any Encoder) throws {
            var c = encoder.container(keyedBy: Key.self)
            // (null: the library's own folders.)
            try c.encode(path, forKey: .path)
        }

        enum Key: String, CodingKey { case path }
    }

    /// The folders holding library tracks right inside `path`; nil: the library's own folders.
    public func librarySubfolders(_ path: String?) async throws -> [LibrarySubfolder] {
        try await backend.call("library_subfolders", Subfolders(path: path))
    }

    public func libraryRescan() async throws -> LibraryStatus { try await backend.call("library_rescan") }

    private struct CoverPath: Encodable {
        let id: String
        let small: Bool
    }

    /// The file of an album's artwork (`small`: the grid's copy, at most 512 px a side, made
    /// now if it isn't yet), or nil for an album without one. What the web UI's
    /// `cover://localhost/<id>[/small]` served.
    public func coverPath(_ id: String, small: Bool) async throws -> String? {
        try await backend.call("cover_path", CoverPath(id: id, small: small))
    }

    private struct EditPair: Encodable {
        let path: String
        let edit: TagEdit

        // A tuple on the Rust side: `[path, edit]`.
        func encode(to encoder: any Encoder) throws {
            var c = encoder.unkeyedContainer()
            try c.encode(path)
            try c.encode(edit)
        }
    }

    /// Tags written into library files, each its own change, then a rescan (the library's
    /// `library` event follows). Answers the files that failed and why: those are left as they
    /// were.
    public func editTags(_ edits: [(String, TagEdit)]) async throws -> [TagFailure] {
        try await backend.call("edit_tags", ["edits": edits.map { EditPair(path: $0.0, edit: $0.1) }])
    }

    // MARK: Lyrics

    private struct LyricsArgs: Encodable {
        let path: String
        let title: String
        let artist: String?
        let album: String?
        let duration: Double?
        let online: Bool

        func encode(to encoder: any Encoder) throws {
            var c = encoder.container(keyedBy: Key.self)
            try c.encode(path, forKey: .path)
            try c.encode(title, forKey: .title)
            try c.encode(artist, forKey: .artist)
            try c.encode(album, forKey: .album)
            try c.encode(duration, forKey: .duration)
            try c.encode(online, forKey: .online)
        }

        enum Key: String, CodingKey { case path, title, artist, album, duration, online }
    }

    /// The track's lyrics: an .lrc beside it, else its tags, else (with `online`) LRCLIB's for
    /// its title, artist, album and length. Nil: none (or a song without words).
    public func lyrics(path: String, title: String, artist: String?, album: String?, duration: Double?, online: Bool) async throws -> Lyrics? {
        try await backend.call("lyrics", LyricsArgs(path: path, title: title, artist: artist, album: album, duration: duration, online: online))
    }

    // MARK: Playlists

    /// Every playlist, the one changed last first.
    public func playlists() async throws -> [PlaylistSummary] { try await backend.call("playlists_list") }

    /// A playlist's entries, each found or not (missing ones looked for again in the library
    /// first); a smart one's picked now.
    public func playlist(_ id: String) async throws -> PlaylistDetail { try await backend.call("playlist_get", ["id": id]) }

    private struct Create: Encodable {
        let name: String
        let entries: [PlaylistEntry]
        let smart: SmartRules?

        func encode(to encoder: any Encoder) throws {
            var c = encoder.container(keyedBy: Key.self)
            try c.encode(name, forKey: .name)
            try c.encode(entries, forKey: .entries)
            try c.encode(smart, forKey: .smart)
        }

        enum Key: String, CodingKey { case name, entries, smart }
    }

    /// A new playlist (its name made unique by the core: "Jazz 2"); with `smart`, its rules.
    @discardableResult
    public func playlistCreate(_ name: String, entries: [PlaylistEntry], smart: SmartRules? = nil) async throws -> PlaylistSummary {
        try await backend.call("playlist_create", Create(name: name, entries: entries, smart: smart))
    }

    private struct Update: Encodable {
        let id: String
        let name: String?
        let entries: [PlaylistEntry]?
        let smart: SmartRules?

        func encode(to encoder: any Encoder) throws {
            var c = encoder.container(keyedBy: Key.self)
            try c.encode(id, forKey: .id)
            try c.encode(name, forKey: .name)
            try c.encode(entries, forKey: .entries)
            try c.encode(smart, forKey: .smart)
        }

        enum Key: String, CodingKey { case id, name, entries, smart }
    }

    /// Rename, replace the entries (a reorder, a removal) or a smart playlist's rules; nil
    /// leaves that as it is.
    @discardableResult
    public func playlistUpdate(_ id: String, name: String? = nil, entries: [PlaylistEntry]? = nil, smart: SmartRules? = nil) async throws -> PlaylistSummary {
        try await backend.call("playlist_update", Update(id: id, name: name, entries: entries, smart: smart))
    }

    private struct Add: Encodable {
        let id: String
        let entries: [PlaylistEntry]
    }

    /// Adds what the playlist doesn't hold yet (a track is in a playlist once).
    @discardableResult
    public func playlistAdd(_ id: String, entries: [PlaylistEntry]) async throws -> PlaylistSummary {
        try await backend.call("playlist_add", Add(id: id, entries: entries))
    }

    /// The ids of the playlists (not smart ones) that hold this file or stream.
    public func playlistsWith(_ uri: String) async throws -> [String] { try await backend.call("playlists_with", ["uri": uri]) }

    private struct RemoveUri: Encodable {
        let id: String
        let uri: String
    }

    /// Takes `uri` out of a playlist (every time it is there).
    @discardableResult
    public func playlistRemoveUri(_ id: String, uri: String) async throws -> PlaylistSummary {
        try await backend.call("playlist_remove_uri", RemoveUri(id: id, uri: uri))
    }

    public func playlistDelete(_ id: String) async throws { try await backend.call("playlist_delete", ["id": id]) }

    /// A playlist file of any kind the core reads (M3U, PLS, XSPF, WPL, iTunes XML, CSV, Apple
    /// Music text…): one playlist, or several from an iTunes library.
    public func playlistImportFile(_ path: String) async throws -> [Imported] {
        try await backend.call("playlist_import_file", ["path": path])
    }

    private struct ImportPasted: Encodable {
        let text: String
        let name: String
    }

    /// Pasted text: "Artist - Title" lines, file paths, or a playlist file's contents; `name`
    /// for one the text doesn't name.
    public func playlistImportText(_ text: String, name: String) async throws -> [Imported] {
        try await backend.call("playlist_import_text", ImportPasted(text: text, name: name))
    }

    private struct ExportArgs: Encodable {
        let id: String
        let path: String?
        let format: String?

        func encode(to encoder: any Encoder) throws {
            var c = encoder.container(keyedBy: Key.self)
            try c.encode(id, forKey: .id)
            try c.encode(path, forKey: .path)
            try c.encode(format, forKey: .format)
        }

        enum Key: String, CodingKey { case id, path, format }
    }

    /// The playlist written to `path` (its extension is the format), or with no path in
    /// `format` to the app's export folder (iPhone: the folder Files shows; a computer:
    /// Downloads). Answers where it went.
    public func playlistExport(_ id: String, path: String?, format: PlaylistFormat? = nil) async throws -> String {
        try await backend.call("playlist_export", ExportArgs(id: id, path: path, format: format?.rawValue))
    }
}

/// What a command's failure was, as the core says it (`{"code": ...}`), else its text.
public func engineError(_ error: any Error) -> EngineError {
    if let core = error as? CoreError {
        if let e = try? core.decode(as: EngineError.self) { return e }
        return EngineError(code: "other", message: core.message ?? core.code)
    }
    return EngineError(code: "other", message: String(describing: error))
}
