// The player's store on the stand-in core, as the real one is driven: the queue follows what the
// core plays by itself, each output's processing is kept and sent as the web UI does it, and
// opened files and folders become queue entries.

import BitSpringCore
import Foundation
import Testing

@testable import BitSpringModel

@MainActor
@Suite struct QueueFollowsTheCoreTests {
    /// At the end of a track the core starts the next one itself (gapless): the store follows
    /// its `nowRev` and `queueIndex` and never starts a track of its own.
    @Test func theCoreGoesOnByItself() async {
        let (store, backend) = await makeStore()
        await store.playIndex(3).value
        #expect(store.now?.title == "IV. Finale")
        let started = backend.playFileCalls
        await store.seek(store.duration - 0.05).value
        try? await Task.sleep(for: .milliseconds(150))
        await store.refresh()
        #expect(store.index == 4)
        #expect(store.now?.title == "V. Coda")
        #expect(backend.playFileCalls == started)
        // Its title, from the core, names its row from now on.
        #expect(store.label(of: store.queue[4]) == "V. Coda")
    }

    /// The last track ends and nothing follows: the queue stays on it, finished.
    @Test func theEndOfTheQueue() async {
        let (store, backend) = await makeStore()
        await store.playIndex(4).value
        let started = backend.playFileCalls
        await store.seek(store.duration - 0.05).value
        try? await Task.sleep(for: .milliseconds(150))
        await store.refresh()
        #expect(store.index == 4)
        #expect(store.status.finished)
        #expect(!store.playing)
        #expect(store.now?.title == "V. Coda")
        #expect(store.liveNow == nil)
        #expect(store.signal == .none)
        #expect(backend.playFileCalls == started)

        await store.togglePause().value
        #expect(store.playing)
        #expect(store.index == 4)
        #expect(store.position() < 1)
        #expect(backend.playFileCalls == started + 1)
    }

    /// With the queue on repeat, the core goes back to the first track by itself.
    @Test func repeatAllComesRound() async {
        let (store, _) = await makeStore()
        store.cycleRepeat()
        #expect(store.repeatMode == "all")
        // (The mirror to the core runs on its own: let it arrive.)
        try? await Task.sleep(for: .milliseconds(50))
        await store.playIndex(4).value
        await store.seek(store.duration - 0.05).value
        try? await Task.sleep(for: .milliseconds(150))
        await store.refresh()
        #expect(store.index == 0)
        #expect(store.now?.title == "I. Allegro")
    }

    /// A file the core can't open: the store says so in the web UI's words, on that entry.
    @Test func anUnreadableFile() async throws {
        let dir = try TestFolder()
        let good = try dir.file("01 Good.flac")
        let bad = try dir.file("02 Broken.flac")
        let (store, _) = await makeStore(.none)
        await store.addPaths([good, bad]).value
        #expect(store.now?.path == good)
        await store.playIndex(1).value
        #expect(store.index == 1)
        #expect(store.error?.key == "err.play")
        #expect(store.error?.name == "Broken")
        let line = english.errorLine(store.error!)
        #expect(line.hasPrefix("Couldn't play “Broken”: "))
        // The next track that starts clears it.
        await store.playIndex(0).value
        #expect(store.error == nil)
    }
}

@MainActor
@Suite struct OpeningFilesTests {
    @Test func foldersAndFilesBecomeQueueEntries() async throws {
        let dir = try TestFolder()
        let a = try dir.file("Album/01 One.flac")
        let b = try dir.file("Album/CD2/01 Two.wav")
        _ = try dir.file("Album/cover.jpg")
        _ = try dir.file("Album/.hidden.flac")
        let single = try dir.file("Single.dsf")
        let (store, _) = await makeStore(.none)
        #expect(store.queue.isEmpty)
        // Nothing plays: the first file added starts.
        await store.addPaths([dir.path("Album"), single]).value
        #expect(store.queue == [a, b, single])
        #expect(store.index == 0)
        #expect(store.now?.path == a)
        #expect(store.label(of: b) == "Two")
        // Something plays: more is only appended.
        await store.addPaths([single]).value
        #expect(store.queue == [a, b, single, single])
        #expect(store.index == 0)
    }

    @Test func openingReplacesTheQueueAndPlaysFromTheFirst() async throws {
        let dir = try TestFolder()
        let a = try dir.file("a.flac")
        let b = try dir.file("b.flac")
        let (store, _) = await makeStore()
        await store.openPaths([b, a]).value
        #expect(store.queue == [b, a])
        #expect(store.index == 0)
        #expect(store.now?.path == b)
    }

    @Test func nothingToPlay() async throws {
        let dir = try TestFolder()
        let text = try dir.file("notes.txt")
        let (store, _) = await makeStore(.none)
        await store.addPaths([text]).value
        #expect(store.queue.isEmpty)
        #expect(store.error?.key == "err.noAudio")
        #expect(english.errorLine(store.error!).hasPrefix("There are no audio files"))
    }

    @Test func importedFilesAreAdded() async throws {
        let dir = try TestFolder()
        let a = try dir.file("Imported.flac")
        let (store, _) = await makeStore(.none)
        await store.importFiles([a]).value
        #expect(store.queue == [a])
        #expect(store.now?.path == a)
    }
}

@MainActor
@Suite struct ProcessingPerOutputTests {
    /// At the start the picked output's processing goes to the core; an output without settings
    /// of its own gets the defaults, and no entry is made for it.
    @Test func defaultsAtTheStart() async {
        let settings = UiSettings(values: [:])
        let (store, backend) = await makeStore(settings: settings)
        #expect(backend.dspSent.map(\.uid) == ["usb:fiio-q7"])
        #expect(backend.dspSent.first?.settings == .defaults)
        #expect(store.dspByDevice.isEmpty)
        #expect(settings["dspByDevice"] == nil)
    }

    /// Settings kept for an output (the web UI's `dspByDevice`) are what it gets.
    @Test func keptSettingsAreSent() async {
        var upsampled = DspSettings()
        upsampled.upsampleKhz = 192
        upsampled.upsampleFilter = "minimum"
        upsampled.level = "album"
        let kept: [String: DspEntry] = ["usb:fiio-q7": DspEntry(name: "FiiO Q7", settings: upsampled)]
        let settings = UiSettings(values: [:])
        settings.put("dspByDevice", encoding: kept)
        let (store, backend) = await makeStore(settings: settings)
        #expect(backend.dspSent.last?.uid == "usb:fiio-q7")
        #expect(backend.dspSent.last?.settings == upsampled)
        #expect(store.dsp == upsampled)
    }

    /// The web UI's JSON, as it keeps it: missing keys are the defaults, `null` is off.
    @Test func readsTheWebShape() throws {
        let json = #"{"usb:fiio-q7":{"name":"FiiO Q7","settings":{"upsampleKhz":null,"crossfeed":"light","dsdOut":128,"headroom":false}}}"#
        let entries = try JSONDecoder().decode([String: DspEntry].self, from: Data(json.utf8))
        let s = try #require(entries["usb:fiio-q7"]?.settings)
        #expect(s.crossfeed == "light")
        #expect(s.dsdOut == 128)
        #expect(s.headroom == false)
        #expect(s.peakHeadroom == true)
        #expect(s.upsampleTaps == 65536)
        #expect(s.dsdOrder == 7)
        // Written back with every key, nulls included.
        let written = String(decoding: try JSONEncoder().encode(s), as: UTF8.self)
        #expect(written.contains(#""upsampleKhz":null"#))
        #expect(written.contains(#""dsdOrder":7"#))
    }

    /// Switching outputs sends the new output's own settings first, then the track continues
    /// there from where it was.
    @Test func switchingSendsTheNewOutputsSettings() async {
        var crossfed = DspSettings()
        crossfed.crossfeed = "medium"
        let settings = UiSettings(values: [:])
        settings.put("dspByDevice", encoding: ["builtin:speaker": DspEntry(name: "Speaker", settings: crossfed)])
        let (store, backend) = await makeStore(settings: settings)
        let at = store.position()
        let started = backend.playFileCalls
        store.pickDevice("builtin:speaker")
        try? await Task.sleep(for: .milliseconds(100))
        #expect(backend.dspSent.last?.uid == "builtin:speaker")
        #expect(backend.dspSent.last?.settings == crossfed)
        #expect(backend.playFileCalls == started + 1)
        #expect(store.position() >= at)
        #expect(store.dsp == crossfed)
        // And back: the Q7 has no settings of its own, so the defaults.
        store.pickDevice("usb:fiio-q7")
        try? await Task.sleep(for: .milliseconds(100))
        #expect(backend.dspSent.last?.uid == "usb:fiio-q7")
        #expect(backend.dspSent.last?.settings == .defaults)
    }

    /// Settings applied are kept as the output's own, under its key and with its name.
    @Test func applyKeepsThem() async {
        let settings = UiSettings(values: [:])
        let (store, _) = await makeStore(settings: settings)
        var next = DspSettings()
        next.level = "track"
        await store.applyDsp(next)
        #expect(store.dspByDevice["usb:fiio-q7"] == DspEntry(name: "FiiO Q7", settings: next))
        let saved = settings.decoded("dspByDevice", as: [String: DspEntry].self)
        #expect(saved?["usb:fiio-q7"]?.settings.level == "track")
    }

    /// The core stepped down to a cheaper filter by itself: taken into the output's settings,
    /// not sent back.
    @Test func adoptsTheCoresSteps() async {
        let settings = UiSettings(values: [:])
        let (store, backend) = await makeStore(settings: settings)
        let sent = backend.dspSent.count
        backend.stepDown(
            filter: FilterStep(seq: 1, filter: "linear", taps: 65536, deviceKey: "usb:fiio-q7"),
            dsd: DsdStep(seq: 1, dsdOut: 64, order: 7, deviceKey: "usb:fiio-q7")
        )
        await store.refresh()
        #expect(store.dsp.upsampleFilter == "linear")
        #expect(store.dsp.dsdOut == 64)
        #expect(store.filterStepped == FilterStepped(filter: "linear", taps: 65536))
        #expect(store.dsdStepped?.kind == "rate")
        #expect(backend.dspSent.count == sent)
        // The same step seen again changes nothing.
        await store.applyDsp(.defaults)
        await store.refresh()
        #expect(store.dsp == .defaults)
    }

    /// An earlier version's one set of settings (`dsp`) becomes the picked output's.
    @Test func earlierVersionsSettings() async {
        let settings = UiSettings(values: ["device": .string("usb:fiio-q7")])
        var old = DspSettings()
        old.upsampleKhz = 96
        settings.put("dsp", encoding: old)
        let (store, backend) = await makeStore(settings: settings)
        #expect(store.dsp.upsampleKhz == 96)
        #expect(backend.dspSent.last?.settings.upsampleKhz == 96)
        // Settings nobody changed are nobody's.
        let plain = UiSettings(values: ["device": .string("usb:fiio-q7")])
        plain.put("dsp", encoding: DspSettings.defaults)
        let (other, _) = await makeStore(settings: plain)
        #expect(other.dspByDevice.isEmpty)
    }

    /// A kept output's name follows the list's.
    @Test func namesFollowTheList() async {
        let settings = UiSettings(values: [:])
        var s = DspSettings()
        s.crossfeed = "light"
        settings.put("dspByDevice", encoding: ["usb:fiio-q7": DspEntry(name: "usb:fiio-q7", settings: s)])
        let (store, _) = await makeStore(settings: settings)
        #expect(store.dspByDevice["usb:fiio-q7"]?.name == "FiiO Q7")
    }

    /// DoP is switched per output, by its settings key, and kept.
    @Test func dopPerOutput() async {
        let settings = UiSettings(values: [:])
        let (store, _) = await makeStore(settings: settings)
        store.setDop(true)
        #expect(store.dop)
        #expect(settings.stringList("dopDevices") == ["usb:fiio-q7"])
        store.pickDevice("builtin:speaker")
        #expect(!store.dop)
        store.setDop(false)
        #expect(settings.stringList("dopDevices") == ["usb:fiio-q7"])
    }

    @Test func applyingDsdOutputUsesTheLatestDoPPreference() async {
        let (store, backend) = await makeStore()
        #expect(store.now?.signal.dsdRate == nil)
        #expect(backend.dspSent.last?.dop == false)
        let started = backend.playFileCalls
        store.setDop(true)
        var next = store.dsp
        next.dsdOut = 64
        await store.applyDsp(next)
        #expect(backend.dspSent.last?.settings.dsdOut == 64)
        #expect(backend.dspSent.last?.dop == true)
        #expect(backend.playFileCalls == started)

        await store.applyDsp(next, uid: "builtin:speaker")
        #expect(backend.dspSent.last?.uid == "builtin:speaker")
        #expect(backend.dspSent.last?.dop == false)
    }
}

/// A folder of empty files under the temporary folder, removed when the test is done.
final class TestFolder {
    let root: URL

    init() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "bitspring-open-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    func path(_ relative: String) -> String {
        root.appending(path: relative).path(percentEncoded: false)
    }

    /// An empty file at `relative` (its folders made); its path.
    func file(_ relative: String) throws -> String {
        let url = root.appending(path: relative)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: url)
        return url.path(percentEncoded: false)
    }

    deinit {
        try? FileManager.default.removeItem(at: root)
    }
}
