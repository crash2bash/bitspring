// The signal readout in words for each stand-in scene: what the Android app's screenshots
// (apps/android/design/shots) and the web UI's Display.svelte say for the same signals.

import BitSpringCore
import Foundation
import Testing

@testable import BitSpringModel

let dictionaries = Dictionaries(folder: Dictionaries.repositoryLocales)
let english = Strings(locale: .english, dictionaries: dictionaries)

/// The scene's track and status, read from the stand-in as the player reads them.
func sceneState(_ scene: DemoScene, platform: Platform = .iPhone) async throws -> (NowPlaying?, Status) {
    let api = PlayerApi(backend: FakeBackend(scene: scene, platform: platform))
    return (try await api.nowPlaying(), try await api.status())
}

@Suite struct ReadoutTests {
    @Test func bitPerfectFlacToAUsbDac() async throws {
        let (now, status) = try await sceneState(.bitPerfect)
        let r = Readout(now: now, status: status, deviceName: "FiiO Q7", strings: english)
        #expect(r.tone == .ok)
        #expect(r.lamp == "Bit-perfect")
        #expect(r.place == "FiiO Q7, USB")
        #expect(r.rate == "192")
        #expect(r.bits == "32")
        #expect(r.dsd == nil)
        #expect(r.source == "File: 192 kHz, 24-bit, FLAC")
        #expect(r.chain == [
            ChainNode(name: "File", detail: "FLAC"),
            ChainNode(name: "Engine", detail: "unchanged"),
            ChainNode(name: "FiiO Q7", detail: "integer, direct"),
            ChainNode(name: "Headphones", detail: "lossless"),
        ])
        #expect(r.links == [nil, nil, nil])
        #expect(r.verdict == "The DAC gets exactly the samples stored in the file.")
        #expect(r.rates == "FLAC 192/24 → 192/32")
        #expect(SignalState(now: now, status: status) == .bitPerfect)
    }

    @Test func retainedTrackHasNoLiveSignalAfterFinishing() async throws {
        let (now, loaded) = try await sceneState(.bitPerfect)
        var status = loaded
        status.paused = true
        #expect(SignalState(now: now, status: status) == .bitPerfect)
        status.finished = true
        // The core returns idle status once it releases the DAC.
        for ended in [status, Status()] {
            let readout = Readout(now: now, status: ended, deviceName: "FiiO Q7", strings: english)
            #expect(readout.tone == .off)
            #expect(readout.rate == nil)
            #expect(readout.chain == nil)
            #expect(SignalState(now: now, status: ended) == .none)
        }
    }

    /// A place waits to be resumed, with nothing loaded: that, not "no signal".
    @Test func aTrackWaitingToResumeIsReady() async throws {
        let (now, _) = try await sceneState(.bitPerfect)
        let r = Readout(now: now, status: Status(), deviceName: "", restoredTitle: "I. Allegro", strings: english)
        #expect(r.tone == .off)
        #expect(r.lamp == "Ready to resume")
        #expect(r.verdict == "Press play to resume from your saved position.")
        #expect(r.source == "I. Allegro")
        #expect(r.restored)
        #expect(r.chain == nil)
        #expect(r.rate == nil)
        #expect(r.rates == nil)
        // A track that didn't start says why first.
        let failed = Readout(now: now, status: Status(), deviceName: "", playerError: "no", restoredTitle: "I. Allegro", strings: english)
        #expect(failed.tone == .alarm)
        #expect(failed.verdict == "no")
        let empty = Readout(now: nil, status: Status(), deviceName: "", strings: english)
        #expect(empty.lamp == "No signal")
        #expect(!empty.restored)
    }

    @Test func processedUpsampledAndEqualised() async throws {
        let (now, status) = try await sceneState(.processed)
        let r = Readout(now: now, status: status, deviceName: "FiiO Q7", strings: english)
        #expect(r.tone == .dsp)
        #expect(r.lamp == "Processing")
        #expect(r.rate == "192")
        #expect(r.source == "File: 44.1 kHz, 16-bit, FLAC")
        #expect(r.chain?[1] == ChainNode(name: "Engine", detail: "processing"))
        #expect(r.links[1] != nil)
        #expect(r.verdict == "Processed: 44.1 → 192 kHz, minimum phase, 64k, equalizer “HD 650”.")
        #expect(r.rates == "FLAC 44.1/16 → 192/32")
        #expect(SignalState(now: now, status: status) == .processed)
    }

    @Test func dsdAsDoP() async throws {
        let (now, status) = try await sceneState(.dsd)
        let r = Readout(now: now, status: status, deviceName: "FiiO Q7", strings: english)
        #expect(r.tone == .ok)
        #expect(r.rate == nil)
        #expect(r.bits == nil)
        #expect(r.dsd == "DSD128")
        #expect(r.source == "File: DSD128, 5.64 MHz, DSF")
        #expect(r.verdict == "The DAC gets the file's DSD stream bit for bit, packed as DoP.")
        #expect(r.rates == "DSF DSD128 DoP")
    }

    /// A track of a DSD image with a CUE sheet reads as its image file.
    @Test func dsdImageTrackAsDoP() async throws {
        let (scene, status) = try await sceneState(.dsd)
        var now = try #require(scene)
        now.path = "/Music/Album/Image.dff#cue:4537-9801"
        let r = Readout(now: now, status: status, deviceName: "FiiO Q7", strings: english)
        #expect(r.dsd == "DSD128")
        #expect(r.source == "File: DSD128, 5.64 MHz, DFF")
        #expect(r.rates == "DFF DSD128 DoP")
    }

    @Test func lossyFileDecodedUnchanged() async throws {
        let (now, status) = try await sceneState(.lossy)
        let r = Readout(now: now, status: status, deviceName: "FiiO Q7", strings: english)
        #expect(r.tone == .ok)
        #expect(r.lamp == "Unchanged")
        #expect(r.source == "File: 44.1 kHz, MP3")
        #expect(r.verdict == "The file is lossy-compressed. The DAC gets the decoded signal unchanged.")
    }

    @Test func nothingPlaying() async throws {
        let (now, status) = try await sceneState(.none)
        let r = Readout(now: now, status: status, deviceName: "FiiO Q7", strings: english)
        #expect(now == nil)
        #expect(r.tone == .off)
        #expect(r.lamp == "No signal")
        #expect(r.rate == nil && r.bits == nil && r.chain == nil && r.rates == nil && r.place == nil)
        #expect(r.source == "Waiting for a track")
        #expect(r.verdict == "Add music to the queue and the signal path to your headphones will appear here.")
    }

    @Test func outputError() async throws {
        let (now, status) = try await sceneState(.error)
        let r = Readout(now: now, status: status, deviceName: "FiiO Q7", strings: english)
        #expect(r.tone == .alarm)
        #expect(r.lamp == "Error")
        #expect(r.verdict == "the device was disconnected")
        // The numbers still say what the track was going to the DAC as.
        #expect(r.rate == "192")
    }

    @Test func sharedModeGoesThroughTheSystemMixer() async throws {
        var (now, status) = try await sceneState(.bitPerfect)
        now?.signal.exclusive = false
        now?.signal.bitPerfect = false
        now?.signal.integerMode = false
        let mac = Readout(now: now, status: status, deviceName: "FiiO Q7", strings: english, platform: .mac)
        #expect(mac.verdict == "Changed: macOS shared mixer.")
        #expect(mac.chain?[2].detail == "via HAL")
        let phone = Readout(now: now, status: status, deviceName: "FiiO Q7", strings: english, platform: .iPhone)
        #expect(phone.verdict == "Changed: iOS mixer.")
        // The iPhone's volume below full: the samples may be scaled.
        now?.signal.bitPerfect = true
        status.systemVolume = 0.5
        let quiet = Readout(now: now, status: status, deviceName: "FiiO Q7", strings: english, platform: .iPhone)
        #expect(quiet.verdict.hasPrefix("The DAC gets the file's samples, but the iPhone volume is below maximum"))
        #expect(quiet.lamp != "Bit-perfect")
    }

    @Test func iPhoneBitPerfectNeedsFullVolumeAndNoCrossfade() async throws {
        let (now, loaded) = try await sceneState(.bitPerfect)
        var status = loaded
        status.systemVolume = 1
        #expect(SignalState(now: now, status: status, platform: .iPhone) == .bitPerfect)
        #expect(Readout(now: now, status: status, deviceName: "FiiO Q7", strings: english, platform: .iPhone).lamp == "Bit-perfect")
        // The slider's float a hair under 1 still counts as full, as the engine has it.
        status.systemVolume = 0.9995
        #expect(SignalState(now: now, status: status, platform: .iPhone) == .bitPerfect)
        status.systemVolume = 0.9375
        #expect(SignalState(now: now, status: status, platform: .iPhone) == .processed)
        // None from the core: a wired DAC, where iOS doesn't scale with the volume (the Q7 locks it).
        status.systemVolume = nil
        #expect(SignalState(now: now, status: status, platform: .iPhone) == .bitPerfect)
        #expect(Readout(now: now, status: status, deviceName: "FiiO Q7", strings: english, platform: .iPhone).lamp == "Bit-perfect")
        #expect(SignalState(now: now, status: status, platform: .mac) == .bitPerfect)
        // A wired DAC with the slider below maximum: still bit-perfect, with the reminder.
        status.wiredVolume = 0.5
        let wired = Readout(now: now, status: status, deviceName: "FiiO Q7", strings: english, platform: .iPhone)
        #expect(wired.lamp == "Bit-perfect")
        #expect(wired.verdict.contains("If the iPhone's volume buttons change this DAC's volume"))
        status.wiredVolume = 1
        #expect(!Readout(now: now, status: status, deviceName: "FiiO Q7", strings: english, platform: .iPhone).verdict.contains("volume buttons"))
        status.wiredVolume = nil
        status.systemVolume = 1
        status.crossfading = true
        #expect(SignalState(now: now, status: status, platform: .iPhone) == .processed)
    }

    /// "Truncated to 24" goes by what the core says the samples carry, not the stored width: a
    /// 32-bit float file, or 24 bits padded out to 32, loses nothing. A padded file's status can
    /// settle a moment after the start.
    /// "To the DAC" over the big numbers only where they are the DAC's own format: a Mac's
    /// device, not an iPhone's (iOS tells only the stream handed to it), nor Bluetooth.
    @Test func theDacCaptionOnlyWhereTheDacsFormatIsKnown() async throws {
        let (loaded, status) = try await sceneState(.bitPerfect)
        var now = try #require(loaded)
        #expect(Readout(now: now, status: status, deviceName: "FiiO Q7", strings: english, platform: .mac).atDac)
        #expect(!Readout(now: now, status: status, deviceName: "FiiO Q7", strings: english, platform: .iPhone).atDac)
        now.signal.transport = "Bluetooth"
        #expect(!Readout(now: now, status: status, deviceName: "AirPods", strings: english, platform: .mac).atDac)
        // A virtual device (a loopback, a recorder) has no DAC to speak for.
        now.signal.transport = "Virtual"
        #expect(!Readout(now: now, status: status, deviceName: "BlackHole", strings: english, platform: .mac).atDac)
    }

    /// A DTS-CD reads as what the core says it is, not as the FLAC it hides in; a codec with no
    /// bit depth (DTS, MP3) shows none rather than "?".
    @Test func aDtsCdIsNamedAndShowsNoBitDepth() async throws {
        let (loaded, status) = try await sceneState(.bitPerfect)
        var now = try #require(loaded)
        now.signal.sourceBits = nil
        now.signal.sourceLossy = true
        now.signal.sourceFormat = "DTS-CD"
        now.signal.layout = "5.1"
        let r = Readout(now: now, status: status, deviceName: "FiiO Q7", strings: english)
        #expect(r.source == "File: 192 kHz, DTS-CD, 5.1")
        #expect(r.chain?.first?.detail == "DTS-CD")
        #expect(r.rates?.hasPrefix("DTS-CD 192 → ") == true, "\(r.rates ?? "nil")")
        #expect(r.rates?.contains("?") == false)
        // Without the core's word: the file's own type.
        now.signal.sourceFormat = nil
        #expect(Readout(now: now, status: status, deviceName: "FiiO Q7", strings: english).source == "File: 192 kHz, FLAC, 5.1")
    }

    @Test func thirtyTwoBitFilesAreCutOnlyWhenTheCoreSaysSo() async throws {
        let (loaded, loadedStatus) = try await sceneState(.bitPerfect)
        var now = try #require(loaded)
        var status = loadedStatus
        now.signal.sourceBits = 32
        status.nowRev = now.rev
        let float = Readout(now: now, status: status, deviceName: "FiiO Q7", strings: english)
        #expect(float.lamp == "Bit-perfect")
        #expect(float.links == [nil, nil, nil])
        #expect(float.source == "File: 192 kHz, 32-bit, FLAC")
        // At the start, nothing decided yet: cut, as the signal says.
        now.signal.sourceTruncated = true
        now.signal.bitPerfect = false
        let cut = Readout(now: now, status: status, deviceName: "FiiO Q7", strings: english)
        #expect(cut.links[0] == "32 bits truncated to 24")
        #expect(cut.verdict == "Changed: 32 bits truncated to 24.")
        // A 64-bit float file: the note says its own width.
        var wide = now
        wide.signal.sourceBits = 64
        #expect(Readout(now: wide, status: status, deviceName: "FiiO Q7", strings: english).links[0] == "64 bits truncated to 24")
        // A float file is rounded, not cut, and to what the core says: a 32-bit integer DAC's 32.
        var rounded = now
        rounded.signal.sourceFloat = true
        rounded.signal.sourceKeptBits = 32
        #expect(Readout(now: rounded, status: status, deviceName: "FiiO Q7", strings: english).links[0] == "32-bit float rounded to 32 bits, a difference below −192 dB")
        // A 64-bit float file is rounded twice (to our f32 samples, then to 24 bits): −140 dB, not −144.
        var double = now
        double.signal.sourceBits = 64
        double.signal.sourceFloat = true
        double.signal.sourceKeptBits = 24
        #expect(Readout(now: double, status: status, deviceName: "FiiO Q7", strings: english).links[0] == "64-bit float rounded to 24 bits, a difference below −140 dB")
        #expect(Format.roundingFloorDb(sourceBits: 32, to: 24) == 144)
        // A 32-bit integer file on a 16-bit DAC: cut to 16.
        var narrow = now
        narrow.signal.sourceKeptBits = 16
        #expect(Readout(now: narrow, status: status, deviceName: "FiiO Q7", strings: english).links[0] == "32 bits truncated to 16")
        #expect(SignalState(now: now, status: status) == .processed)
        // Then the status says the file was 24 bits padded out.
        status.bitPerfect = true
        status.sourceTruncated = false
        let settled = Readout(now: now, status: status, deviceName: "FiiO Q7", strings: english)
        #expect(settled.lamp == "Bit-perfect")
        #expect(settled.links[0] == nil)
        #expect(SignalState(now: now, status: status) == .bitPerfect)
        // A status of another track says nothing of this one.
        status.nowRev = now.rev + 1
        #expect(Readout(now: now, status: status, deviceName: "FiiO Q7", strings: english).links[0] != nil)
        // An older core sends no such field: nothing cut.
        let old = try JSONDecoder().decode(Signal.self, from: Data(#"{"sourceRate":44100,"sourceBits":32,"deviceRate":44100.0,"transport":"Usb","bitPerfect":true}"#.utf8))
        #expect(!old.sourceTruncated)
        let oldStatus = try JSONDecoder().decode(Status.self, from: Data(#"{"active":true,"nowRev":3}"#.utf8))
        #expect(oldStatus.bitPerfect == nil && oldStatus.sourceTruncated == nil)
    }

    @Test func inRussianAndArabic() async throws {
        let (now, status) = try await sceneState(.processed)
        let ru = Strings(locale: UiLocale.all.first { $0.code == "ru" }!, dictionaries: dictionaries)
        let r = Readout(now: now, status: status, deviceName: "FiiO Q7", strings: ru)
        #expect(r.source == "Файл: 44,1 кГц, 16 бит, FLAC")
        #expect(r.chain?[0].name == "Файл")
        let ar = Strings(locale: UiLocale.all.first { $0.code == "ar" }!, dictionaries: dictionaries)
        let a = Readout(now: now, status: status, deviceName: "FiiO Q7", strings: ar)
        // Spec-sheet digits: Western, as the web UI and Android write them.
        #expect(a.rate == "192")
        #expect(a.source.contains("44.1"))
        #expect(a.source.hasPrefix("الملف"))
    }
}

/// The output's key and the mini player's tag (+page.svelte's `liveRate` and `mini-sig`).
@Suite struct LiveRateTests {
    @Test func theRateTheOutputRunsAt() async throws {
        let (bp, _) = try await sceneState(.bitPerfect)
        #expect(english.liveRate(bp, testing: false) == "192 kHz")
        #expect(english.liveRate(bp, testing: true) == nil)
        #expect(english.liveRate(nil, testing: false) == nil)
        let (dsd, _) = try await sceneState(.dsd)
        #expect(english.liveRate(dsd, testing: false) == "DSD128")
        var encoded = try #require(bp)
        encoded.signal.dsdOut = 256
        #expect(english.liveRate(encoded, testing: false) == "DSD256")
    }

    @Test func theMiniPlayersTag() async throws {
        let (bp, bpStatus) = try await sceneState(.bitPerfect)
        let now = try #require(bp)
        #expect(english.miniSignal(now, exact: SignalState(now: now, status: bpStatus) == .bitPerfect) == "Bit-perfect, 192 kHz")
        let (dsd, _) = try await sceneState(.dsd)
        #expect(english.miniSignal(try #require(dsd), exact: true) == "Bit-perfect, DSD128 DoP")
        let (lossy, lossyStatus) = try await sceneState(.processed)
        let processed = try #require(lossy)
        #expect(english.miniSignal(processed, exact: SignalState(now: processed, status: lossyStatus) == .bitPerfect) == "Processing, 192 kHz")
    }
}
