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

    @Test func lossyFileDecodedUnchanged() async throws {
        let (now, status) = try await sceneState(.lossy)
        let r = Readout(now: now, status: status, deviceName: "FiiO Q7", strings: english)
        #expect(r.tone == .ok)
        #expect(r.lamp == "Unchanged")
        #expect(r.source == "File: 44.1 kHz, ?-bit, MP3")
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
