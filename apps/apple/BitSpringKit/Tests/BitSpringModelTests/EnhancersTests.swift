// The processing sheet's rules (Enhancers.svelte): what it offers on each platform, what it says
// when the core stepped down, what is left of bit-perfect; the settings it keeps, in the web UI's
// JSON; and the stand-in's processing scenes, as the screens see them.

import BitSpringCore
import CoreImage
import Foundation
import Testing

@testable import BitSpringModel

let russian = Strings(locale: UiLocale.all.first { $0.code == "ru" }!, dictionaries: dictionaries)

/// A store on the stand-in in `scene`, with the scene's own settings (as `-demo` starts it).
@MainActor
func makeSceneStore(_ scene: DemoScene, platform: Platform = .iPhone, settings extra: [String: JSONValue] = [:]) async -> (PlayerStore, FakeBackend, UiSettings) {
    let backend = FakeBackend(scene: scene, platform: platform)
    let settings = UiSettings(values: extra.merging(scene.uiSettings(platform: platform)) { given, _ in given })
    let store = PlayerStore(api: PlayerApi(backend: backend), settings: settings, platform: platform)
    store.adoptQueue(backend.sampleQueue, at: backend.startIndex)
    await store.load().value
    await store.refresh()
    return (store, backend, settings)
}

@Suite struct EnhancerRulesTests {
    @Test func whatEachPlatformOffers() {
        let phone = EnhancerOptions(platform: .iPhone)
        let mac = EnhancerOptions(platform: .mac)
        // An iPhone takes DSD64 only; a higher rate kept in its settings plays as DSD64.
        #expect(phone.dsdOut == [nil, 64])
        #expect(mac.dsdOut == [nil, 64, 128, 256])
        var s = DspSettings()
        s.dsdOut = 128
        #expect(phone.dsdChosen(s) == 64)
        #expect(mac.dsdChosen(s) == 128)
        // The length of the long filters is a computer's to choose, for linear and minimum phase.
        s.upsampleFilter = "linear"
        #expect(mac.hasLength(s))
        #expect(!phone.hasLength(s))
        s.upsampleFilter = "apodizing"
        #expect(!mac.hasLength(s))
        s.upsampleFilter = nil
        #expect(!mac.hasLength(s))
        // The filter block shows with upsampling or DSD output, which upsamples too.
        #expect(EnhancerOptions.showsFilter(s))
        s.dsdOut = nil
        #expect(!EnhancerOptions.showsFilter(s))
        s.upsampleKhz = 192
        #expect(EnhancerOptions.showsFilter(s))
        // The phone remote and exclusive access are the Mac's.
        #expect(mac.hasRemote && !phone.hasRemote)
        #expect(mac.hasExclusive && !phone.hasExclusive)
    }

    @Test func whatBreaksBitPerfect() {
        var s = DspSettings()
        // The defaults: the two headroom switches, which leave lossless files alone.
        #expect(activeProcessing(s, eqName: nil).isEmpty)
        #expect(footerKey(s, eqName: nil) == "enh.footerLossy")
        #expect(triggerStateKeys(s, eqName: nil) == ["enh.lossyOnly"])
        s.headroom = false
        #expect(footerKey(s, eqName: nil) == "enh.footerPure")
        #expect(triggerStateKeys(s, eqName: nil) == ["enh.off"])
        s.upsampleKhz = 192
        s.dsdOut = 64
        s.convolution = "/x/room.wav"
        s.crossfeed = "light"
        s.level = "track"
        #expect(activeProcessing(s, eqName: "HD 650") == ["enh.on.upsampling", "enh.on.dsd", "enh.on.eq", "enh.on.convolution", "enh.on.crossfeed", "enh.on.level"])
        #expect(footerKey(s, eqName: nil) == "enh.footerOn")
        #expect(english.t("enh.footerOn", ["what": english.enhancerList(["enh.on.upsampling", "enh.on.eq"])]).contains("upsampling, equalizer"))
        // The peak headroom alone breaks nothing.
        var peak = DspSettings()
        peak.peakHeadroom = false
        #expect(activeProcessing(peak, eqName: nil).isEmpty)
    }

    @Test func theLoadIsShownForALongFilterOrDsd() {
        var sig = Signal(sourceRate: 44100, sourceBits: 16, deviceRate: 352_800, dacBits: 32, transport: "Usb", bitPerfect: false)
        #expect(loadPercent(sig, load: 0.2) == nil)
        sig.upsampleFilter = "linear"
        #expect(loadPercent(sig, load: 0.083) == 8.3)
        #expect(loadPercent(sig, load: nil) == nil)
        #expect(english.loadText(8.34) == "Processor load: 8.3% of one core")
        #expect(english.loadText(31.4) == "Processor load: 31% of one core")
    }

    @Test func theFiltersStepDown() {
        var s = DspSettings()
        s.upsampleFilter = "linear"
        // Shown while the filter it left on is still the one chosen.
        #expect(FilterNotice(FilterStepped(filter: "linear", taps: 65536), settings: s) == .shorter(taps: 65536))
        #expect(FilterNotice(FilterStepped(filter: "minimum", taps: 65536), settings: s) == nil)
        #expect(FilterNotice(nil, settings: s) == nil)
        s.upsampleFilter = nil
        #expect(FilterNotice(FilterStepped(filter: nil, taps: nil), settings: s) == .standard)
        #expect(english.filterNoticeText(.shorter(taps: 65536)) == "The processor could not keep up: the filter length was reduced to 64k.")
        #expect(english.filterNoticeText(.standard) == "The processor could not keep up: the standard filter is on.")
        // A length written with an abbreviation's dot ends the sentence with it, not a second one.
        let ru = russian.filterNoticeText(.shorter(taps: 65536))
        #expect(ru.hasSuffix("64\u{A0}тыс."))
        #expect(!ru.hasSuffix(".."))
    }

    @Test func theDsdOutputSaysWhy() {
        let mac = EnhancerOptions(platform: .mac)
        var s = DspSettings()
        s.dsdOut = 128
        s.dsdOrder = 5
        #expect(DsdNotice(DsdStepped(dsdOut: 128, order: 5, kind: "order"), settings: s, signal: nil, options: mac) == .stepOrder)
        #expect(DsdNotice(DsdStepped(dsdOut: 128, order: 5, kind: "rate"), settings: s, signal: nil, options: mac) == .stepRate(dsd: 128))
        s.dsdOut = nil
        #expect(DsdNotice(DsdStepped(dsdOut: nil, order: nil, kind: "off"), settings: s, signal: nil, options: mac) == .stepOff)
        // The core plays PCM, and says why.
        s.dsdOut = 128
        var sig = Signal(sourceRate: 44100, sourceBits: 16, deviceRate: 44100, dacBits: 32, transport: "Usb", bitPerfect: false)
        sig.dsdOutNote = DsdOutNote(kind: "device")
        let off = DsdNotice(nil, settings: s, signal: sig, options: mac)
        #expect(off == .off(DsdOutNote(kind: "device")))
        #expect(english.dsdNoticeText(off!) == "PCM is playing now: DoP is not switched on for this device.")
        // It runs lower than chosen: the device goes no higher.
        sig.dsdOutNote = nil
        sig.dsdOut = 64
        #expect(DsdNotice(nil, settings: s, signal: sig, options: mac) == .limited(dsd: 64))
        // An iPhone plays DSD64 whatever is kept: that's no limit of the device.
        #expect(DsdNotice(nil, settings: s, signal: sig, options: EnhancerOptions(platform: .iPhone)) == nil)
        #expect(english.dsdNoticeText(.stepOrder) == "The processor could not keep up: switched to the 5th-order modulator.")
    }

    @Test func storedNamesAndTheOutputsToCopyFrom() {
        #expect(storedOutputName(key: "usb:q7", name: "FiiO Q7") == "FiiO Q7")
        // An earlier version's settings: no name but the key, a Mac's USB uid carries the product.
        #expect(storedOutputName(key: "AppleUSBAudioEngine:FiiO:FiiO Q7:1234:1", name: "AppleUSBAudioEngine:FiiO:FiiO Q7:1234:1") == "FiiO Q7")
        #expect(storedOutputName(key: "BuiltInSpeakerDevice", name: "BuiltInSpeakerDevice") == nil)
        let entries = [
            "a": DspEntry(name: "Zebra DAC", settings: DspSettings()),
            "b": DspEntry(name: "b", settings: DspSettings()),
            "c": DspEntry(name: "Alpha", settings: DspSettings()),
            "me": DspEntry(name: "Mine", settings: DspSettings()),
        ]
        let others = otherOutputs(entries, selectedKey: "me", earlier: "Output used before")
        #expect(others.map(\.key) == ["c", "b", "a"])
        #expect(others[1].name == nil)
    }

    @Test func crossfadeLengths() {
        #expect(Crossfade.lengths == [2, 4, 6, 8, 12])
        // The switch brings back the length kept, or 6 when it is none of those offered.
        #expect(Crossfade.length(kept: 8) == 8)
        #expect(Crossfade.length(kept: 0) == 6)
        #expect(Crossfade.length(kept: 5) == 6)
    }
}

/// The settings in the web UI's own JSON: +page.svelte's DSP_DEFAULTS and what it keeps under
/// `dspByDevice`, read and written back the same.
@Suite struct DspSettingsJSONTests {
    static let webDefaults = #"{"upsampleKhz":null,"upsampleFilter":null,"upsampleTaps":65536,"crossfeed":null,"convolution":null,"headroom":true,"restoreHighs":false,"level":null,"peakHeadroom":true,"dsdOut":null,"dsdOrder":7}"#

    @Test func theDefaultsAreTheWebUIs() throws {
        let read = try JSONDecoder().decode(DspSettings.self, from: Data(Self.webDefaults.utf8))
        #expect(read == .defaults)
        let written = try JSONSerialization.jsonObject(with: JSONEncoder().encode(DspSettings.defaults)) as! NSDictionary
        let web = try JSONSerialization.jsonObject(with: Data(Self.webDefaults.utf8)) as! NSDictionary
        #expect(written == web)
    }

    @Test func aKeptEntryRoundTrips() throws {
        let json = #"{"usb:fiio-q7":{"name":"FiiO Q7","settings":{"upsampleKhz":384,"upsampleFilter":"linear","upsampleTaps":1048576,"crossfeed":"medium","convolution":"/Users/me/REW/Room correction 48k.wav","headroom":false,"restoreHighs":true,"level":"album","peakHeadroom":true,"dsdOut":128,"dsdOrder":5}}}"#
        let read = try JSONDecoder().decode([String: DspEntry].self, from: Data(json.utf8))
        let s = read["usb:fiio-q7"]!.settings
        #expect(s.upsampleKhz == 384 && s.upsampleFilter == "linear" && s.upsampleTaps == 1_048_576)
        #expect(s.crossfeed == "medium" && s.convolution == "/Users/me/REW/Room correction 48k.wav")
        #expect(!s.headroom && s.restoreHighs && s.level == "album" && s.dsdOut == 128 && s.dsdOrder == 5)
        let back = try JSONSerialization.jsonObject(with: JSONEncoder().encode(read)) as! NSDictionary
        #expect(back == (try JSONSerialization.jsonObject(with: Data(json.utf8)) as! NSDictionary))
        // An older entry missing keys reads them as the defaults (the web UI spreads it over them).
        let old = try JSONDecoder().decode(DspSettings.self, from: Data(#"{"upsampleKhz":192,"crossfeed":"light"}"#.utf8))
        #expect(old.upsampleTaps == 65536 && old.headroom && old.peakHeadroom && old.dsdOrder == 7)
    }
}

@MainActor
@Suite struct EnhancerScenesTests {
    /// Each setting changes what the core reports at once: the signal path the store shows.
    @Test func settingsChangeTheSignalAtOnce() async {
        let (store, backend, _) = await makeSceneStore(.upsampled)
        #expect(store.signal == .processed)
        #expect(store.now?.signal.deviceRate == 352_800)
        #expect(store.now?.signal.upsampleFilter == "linear")
        // A phone plays the shorter filter.
        #expect(store.now?.signal.upsampleTaps == 65536)
        #expect(loadPercent(store.now?.signal, load: store.status.load) != nil)
        var s = store.dsp
        s.upsampleKhz = nil
        await store.applyDsp(s)
        #expect(store.now?.signal.resampled == false)
        #expect(store.signal == .bitPerfect)
        s.crossfeed = "strong"
        await store.applyDsp(s)
        #expect(store.now?.signal.crossfeed == "strong")
        #expect(store.signal == .processed)
        #expect(backend.dspSent.last?.settings.crossfeed == "strong")
    }

    @Test func dsdOutputSteppedDown() async {
        let (store, _, settings) = await makeSceneStore(.dsdOut, platform: .mac)
        // The core's step to the 5th order is taken into the kept settings, and said.
        #expect(store.dsp.dsdOut == 128 && store.dsp.dsdOrder == 5)
        #expect(store.dsdStepped?.kind == "order")
        let notice = DsdNotice(store.dsdStepped, settings: store.dsp, signal: store.now?.signal, options: EnhancerOptions(platform: .mac))
        #expect(notice == .stepOrder)
        #expect(store.now?.signal.dsdOut == 128 && store.now?.signal.dsdOutOrder == 5)
        let kept = settings.decoded("dspByDevice", as: [String: DspEntry].self)
        #expect(kept?["usb:fiio-q7"]?.settings.dsdOrder == 5)
        // Picking the order again: no longer the core's step.
        var s = store.dsp
        s.dsdOrder = 7
        await store.applyDsp(s)
        #expect(store.dsdStepped == nil)
        #expect(store.now?.signal.dsdOutOrder == 7)
    }

    @Test func anImpulseResponseLoadsOrIsRefused() async {
        let (store, _, _) = await makeSceneStore(.convolution)
        #expect(store.ir?.name == "Room correction 48k.wav")
        #expect(store.now?.signal.convolution == "Room correction 48k.wav")
        #expect(store.now?.signal.crossfeed == "medium")
        var s = store.dsp
        s.convolution = "/tmp/broken.wav"
        await store.applyDsp(s)
        // The core's refusal, in the web UI's words; the settings stay as they were.
        #expect(store.error?.key == "err.dsp")
        #expect(english.errorLine(store.error!) == "Couldn't apply processing: couldn't read the impulse response: not a WAV, FLAC or AIFF file")
        #expect(store.dsp.convolution == FakeBackend.irPath(.iPhone))
    }

    @Test func copyingAnotherOutputsSettings() async {
        var other = DspSettings()
        other.crossfeed = "light"
        other.level = "track"
        let kept = try! JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(["builtin:speaker": DspEntry(name: "Speaker", settings: other)]))
        let (store, backend, _) = await makeSceneStore(.bitPerfect, settings: ["dspByDevice": kept])
        #expect(store.dspOthers(earlier: "?").map(\.key) == ["builtin:speaker"])
        await store.copyDsp(from: "builtin:speaker").value
        #expect(store.dsp == other)
        #expect(backend.dspSent.last?.uid == "usb:fiio-q7")
        #expect(store.dspOthers(earlier: "?").map(\.key) == ["builtin:speaker"])
    }

    @Test func levellingMeasuresTheLibrary() async {
        let (store, _, _) = await makeSceneStore(.levelling)
        #expect(store.dsp.level == "album")
        #expect(store.now?.signal.levelBasis == "album")
        let status = await store.loudnessStatus()
        #expect(status?.running != nil)
        #expect(status?.pollEvery == .milliseconds(700))
        let stopped = await store.loudnessAnalyze(false)
        #expect(stopped?.running == nil)
        #expect(stopped?.pollEvery == .seconds(4))
        let again = await store.loudnessAnalyze(true)
        #expect(again?.running?.last == again?.tracks)
    }

    @Test func fadesAndCrossfadeAreSentAndKept() async {
        let settings = UiSettings(values: ["fades": .bool(false), "crossfade": .number(8)])
        let backend = FakeBackend(scene: .bitPerfect, platform: .iPhone)
        let store = PlayerStore(api: PlayerApi(backend: backend), settings: settings)
        await store.load().value
        try? await Task.sleep(for: .milliseconds(50))
        // At the start, what isn't the core's default.
        #expect(backend.fadesSent == [false])
        #expect(backend.crossfadeSent == [8])
        #expect(!store.fades && store.crossfade == 8)
        store.setFades(true)
        store.setCrossfade(0)
        try? await Task.sleep(for: .milliseconds(50))
        #expect(backend.fadesSent == [false, true])
        #expect(backend.crossfadeSent == [8, 0])
        #expect(settings.bool("fades", false) && settings.double("crossfade", -1) == 0)
    }

    @Test func theChannelTestPlaysThenTheTrackAgain() async {
        let (store, backend, _) = await makeSceneStore(.bitPerfect)
        let index = store.index
        await store.channelTest(title: "Channel check", subtitle: "Left, then right").value
        #expect(backend.channelTests == 1)
        #expect(store.testing)
        #expect(store.now?.title == "Channel check")
        #expect(!store.canMark)
        let r = Readout(now: store.now, status: store.status, deviceName: store.deviceName, testing: store.testing, strings: english)
        #expect(r.lamp == "Channel check")
        #expect(r.source == "Test signal")
        #expect(r.rates == nil)
        // Three seconds of it; then the queue's track plays again from its start.
        try? await Task.sleep(for: .seconds(3.2))
        await store.refresh()
        store.pollNow()
        try? await Task.sleep(for: .milliseconds(300))
        #expect(!store.testing)
        #expect(store.index == index)
        #expect(store.now?.title == "I. Allegro")
    }

    @Test func theHeadphoneHint() async {
        let (store, _, settings) = await makeSceneStore(.headphones)
        #expect(store.eqHintFor?.name == "AirPods Pro")
        await store.askEqHint()
        #expect(store.eqHint == "AirPods Pro")
        store.dismissEqHint(store.selectedKey)
        #expect(store.eqHint == nil)
        #expect(settings.stringList("eqHintDismissed") == ["bt:airpods-pro"])
        // A USB DAC is no headphones.
        let (usb, _, _) = await makeSceneStore(.bitPerfect)
        #expect(usb.eqHintFor == nil)
    }

    @Test func theEqualizerPlayingOnAnOutput() {
        let state = EqState(presets: [StoredPreset(id: "p1", preset: EqPreset(name: "HD 650"))], activeId: "p1", enabled: true, perDevice: false, devices: ["usb:q7": DeviceEq(mode: "off")])
        // An earlier version's one EQ plays on outputs without a binding of their own.
        #expect(state.presetName(on: "speaker") == "HD 650")
        #expect(state.presetName(on: "usb:q7") == nil)
        var adopted = state
        adopted.perDevice = true
        #expect(adopted.presetName(on: "speaker") == nil)
        adopted.devices["speaker"] = DeviceEq(mode: "preset", id: "p1")
        #expect(adopted.presetName(on: "speaker") == "HD 650")
    }
}

@MainActor
@Suite struct SettingsStoreTests {
    @Test func theRemoteCrashAndUpdates() async {
        let backend = FakeBackend(scene: .crash, platform: .mac)
        let settings = UiSettings(values: [:])
        let store = SettingsStore(api: PlayerApi(backend: backend), settings: settings, platform: .mac)
        await store.load().value
        // A report waits; dealt with, it's gone for good.
        #expect(store.crashReport?.contains("error report") == true)
        store.dismissCrash()
        try? await Task.sleep(for: .milliseconds(50))
        #expect(store.crashReport == nil)
        #expect(((try? await PlayerApi(backend: backend).crashReport()) ?? nil) == nil)
        // No updates on Apple's builds: nothing about them shows.
        #expect(store.updates?.enabled == false)
        #expect(!store.updatesEnabled)
        // The remote: off, then on with an address and its code, fresh; a new address.
        #expect(store.remote?.enabled == false)
        #expect(store.remoteAddress == nil)
        await store.setRemote(true).value
        #expect(store.remoteFresh)
        let first = store.remoteAddress
        #expect(first?.url.hasPrefix("http://") == true)
        #expect(first?.qr != nil)
        await store.newRemoteAddress().value
        #expect(store.remoteAddress?.url != first?.url)
        await store.setRemote(false).value
        #expect(store.remoteAddress == nil && !store.remoteFresh)
        // The online lyrics switch, under the web UI's key.
        #expect(!store.lyricsOnline)
        store.lyricsOnline = true
        #expect(settings.bool("lyricsOnline", false))
    }

    @Test func aPhoneHasNoRemote() async {
        let backend = FakeBackend(scene: .remote, platform: .iPhone)
        let store = SettingsStore(api: PlayerApi(backend: backend), settings: UiSettings(values: [:]), platform: .iPhone)
        await store.load().value
        #expect(store.remote == nil)
    }
}

@Suite struct QrCodeTests {
    /// The crate's markup as remote.rs makes it (qrcode 0.14's SVG renderer).
    @Test func readsTheCoresMarkup() {
        let svg = ##"<?xml version="1.0" standalone="yes"?><svg xmlns="http://www.w3.org/2000/svg" version="1.1" width="232" height="232" viewBox="0 0 232 232" shape-rendering="crispEdges"><rect x="0" y="0" width="232" height="232" fill="#fff"/><path fill="#000" d="M32 32h8v8H32V32M40 32h8v8H40V32M200 192h8v8H200V192"/></svg>"##
        let code = QrCode(svg: svg)
        #expect(code?.size == 232)
        #expect(code?.dark.count == 3)
        #expect(code?.dark.last == QrCode.Module(x: 200, y: 192, width: 8, height: 8))
        #expect(QrCode(svg: "<svg></svg>") == nil)
    }

    #if os(macOS)
    /// The stand-in's code is a real one: drawn from its modules, a detector reads the address.
    @Test func theStandInsCodeScans() throws {
        let url = "http://192.168.1.20:48173/?t=3f9c2a7be41d08c65a1f7e2d9b0c4a83"
        let code = try #require(QrCode.svg(for: url).flatMap { QrCode(svg: $0) })
        let side = code.size
        let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: side, height: side))
        context.setFillColor(gray: 0, alpha: 1)
        for m in code.dark {
            // (CoreGraphics counts y from the bottom.)
            context.fill(CGRect(x: m.x, y: side - m.y - m.height, width: m.width, height: m.height))
        }
        let image = CIImage(cgImage: context.makeImage()!)
        let detector = CIDetector(ofType: CIDetectorTypeQRCode, context: nil, options: [CIDetectorAccuracy: CIDetectorAccuracyHigh])
        let found = detector?.features(in: image).compactMap { ($0 as? CIQRCodeFeature)?.messageString }
        #expect(found == [url])
    }
    #endif
}
