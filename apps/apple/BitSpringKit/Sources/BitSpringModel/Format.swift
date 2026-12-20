import Foundation

// Wording helpers shared by the screens: the Swift side of api.ts's khz(), clock(),
// deviceLabel()... (Android: core/Format.kt).

/// The platform the app runs on, where the wording differs (the system mixer, the hints).
public enum Platform: Sendable {
    case mac
    case iPhone

    public static var current: Platform {
        #if os(macOS)
        .mac
        #else
        .iPhone
        #endif
    }
}

extension Strings {
    /// "44.1", "192" from Hz.
    public func khz(_ hz: Double) -> String { num(hz / 1000) }
    public func khz(_ hz: Int) -> String { khz(Double(hz)) }

    /// What the output runs at for the loaded track, as the display has it (+page.svelte's
    /// `liveRate`, which the output's key shows: the device list's own rate is as old as the
    /// list): "96 kHz", "DSD256". Nil with nothing loaded or during the channel test.
    public func liveRate(_ now: NowPlaying?, testing: Bool) -> String? {
        guard let signal = now?.signal, !testing else { return nil }
        if signal.dop, let dsd = signal.dsdRate { return Format.dsdName(dsd) }
        if let out = signal.dsdOut { return "DSD\(out)" }
        return signal.deviceRate > 0 ? "\(khz(signal.deviceRate)) \(t("unit.khz"))" : nil
    }

    /// The mini player's signal tag (+page.svelte's `mini-sig`): "Bit-perfect, 192 kHz",
    /// "Processing, DSD128 DoP". `exact`: the DAC gets the file's own samples.
    public func miniSignal(_ now: NowPlaying, exact: Bool) -> String {
        let signal = now.signal
        let rate = if signal.dop, let dsd = signal.dsdRate {
            "\(Format.dsdName(dsd)) DoP"
        } else if let out = signal.dsdOut {
            "DSD\(out) DoP"
        } else {
            "\(khz(signal.deviceRate)) \(t("unit.khz"))"
        }
        return t(exact ? "signal.bitPerfect" : "signal.processing") + t("list.sep") + rate
    }

    /// A device name as shown: the built-in outputs the phone cores name themselves are translated.
    public func deviceLabel(_ name: String) -> String {
        let keys = ["Speaker": "dev.speaker", "Headphones": "dev.headphones", "Dock": "dev.dock", "Audio output": "dev.output"]
        return keys[name.trimmingCharacters(in: .whitespaces)].map { t($0) } ?? name
    }

    public func transportLabel(_ transport: String) -> String {
        let names = ["Usb": "USB", "Bluetooth": "Bluetooth", "Hdmi": "HDMI", "DisplayPort": "DisplayPort", "Thunderbolt": "Thunderbolt", "AirPlay": "AirPlay"]
        if let name = names[transport] { return name }
        if ["BuiltIn", "Aggregate", "Virtual", "Network"].contains(transport) { return t("transport.\(transport)") }
        return transport
    }

    public func layoutName(_ layout: String) -> String {
        switch layout {
        case "Stereo": return t("layout.stereo")
        case "Mono": return t("layout.mono")
        default:
            if layout.hasSuffix(" ch"), let n = Int(layout.dropLast(3)) {
                return tn("layout.channels", Double(n))
            }
            return layout
        }
    }

    public func dsdNoteText(_ n: DsdNote) -> String {
        switch n.kind {
        case "rate": t("dsd.rate", ["device": deviceLabel(n.device ?? ""), "rate": num(n.khz ?? 0), "dsd": n.dsd])
        case "channels": t("dsd.channels", ["n": num(n.channels ?? 0)])
        default: t("dsd.\(n.kind)")
        }
    }

    public func dsdOutNoteText(_ n: DsdOutNote) -> String {
        switch n.kind {
        case "rate", "refused": t("dsdOutNote.\(n.kind)", ["device": deviceLabel(n.device ?? ""), "rate": num(n.khz ?? 0), "dsd": n.dsd])
        default: t("dsdOutNote.\(n.kind)")
        }
    }

    /// What a cut source loses: a float one is rounded to `sourceKeptBits` bits (with how far
    /// below full scale the difference lies, ~6 dB a bit), an integer one shorn down to them.
    public func truncation(_ signal: Signal?) -> String {
        let bits = String(signal?.sourceBits ?? 32)
        let to = signal?.sourceKeptBits ?? 24
        if signal?.sourceFloat == true {
            return t("step.roundFloat", ["bits": bits, "to": String(to), "db": String(Format.roundingFloorDb(sourceBits: signal?.sourceBits, to: to))])
        }
        return t("step.truncate", ["bits": bits, "to": String(to)])
    }

    /// The system mixer that shared mode goes through.
    public func osMixer(_ platform: Platform) -> String {
        t(platform == .mac ? "mixer.mac" : "mixer.ios")
    }

    /// An engine error in the UI language (api.ts's errorText).
    public func errorText(_ e: EngineError) -> String {
        let device = deviceLabel(e.device ?? "")
        switch e.code {
        case "other": return e.message ?? ""
        case "rateRefused": return t("error.rateRefused", ["rate": num(e.khz ?? 0)])
        case "rateStuck": return t("error.rateStuck", ["rate": num(e.khz ?? 0), "current": num(e.current ?? 0)])
        case "resample", "abxFilterRate":
            return t("error.\(e.code)", ["from": e.from.map { String(Int64($0)) }, "to": e.to.map { String(Int64($0)) }])
        case "dopRefused": return t("error.dopRefused", ["device": device, "dsd": e.dsd, "rate": num(e.khz ?? 0)])
        case "otherFormat": return t("error.otherFormat", ["device": device, "rate": num(e.khz ?? 0)])
        case "noRates": return t("error.noRates", ["device": device])
        case "openFailed": return t("error.openFailed", ["device": device, "detail": e.detail])
        case "copyFailed": return t("error.copyFailed", ["name": e.name, "detail": e.detail])
        case "rendererUnreachable", "rendererSilent": return t("error.\(e.code)", ["device": e.device])
        case "rendererRefused": return t("error.rendererRefused", ["device": e.device, "detail": e.detail])
        case "irChannels": return t("error.irChannels", ["channels": num(e.channels ?? 0)])
        case "irTooLong": return t("error.irTooLong", ["seconds": num(e.seconds ?? 0)])
        case "serviceUnreachable": return t("error.serviceUnreachable", ["service": e.service, "detail": e.detail])
        case "networkLogin": return t("error.networkLogin", ["server": e.server])
        case "networkUnreachable": return t("error.networkUnreachable", ["server": e.server, "detail": e.detail])
        default: return t("error.\(e.code)", ["detail": e.detail, "service": e.service])
        }
    }

    /// A player error in the UI language: "Couldn't play “Hurt”: …" (err.play, err.devices).
    public func errorLine(_ e: UiError) -> String {
        t(e.key, ["name": e.name, "error": errorText(e.cause)])
    }
}

public enum Format {
    /// "4:11"
    public static func clock(_ secs: Double) -> String {
        let s = max(0, Int(secs.rounded(.down)))
        return "\(s / 60):" + String(format: "%02d", s % 60)
    }

    /// The file a path reads: a CUE track's path names its album's image file and its part of it.
    public static func filePath(_ p: String) -> String {
        p.replacing(/#cue:\d+-\d*$/, with: "").replacing(/#sacd:\d+$/, with: "")
    }

    /// The archives a path leads through, the outermost first: a file in a zip or rar archive has
    /// the archive's own path, then its place in it ("/Music/Album.zip/CD1/01.flac"). A folder may
    /// have such a name too: whether it is a file is for the caller to ask.
    public static func archivesOf(_ p: String) -> [String] {
        let file = filePath(p)
        return file.matches(of: /\.(zip|rar)(?=\/)/.ignoresCase()).map { String(file[..<$0.range.upperBound]) }
    }

    /// "FLAC" from a path.
    public static func formatOf(_ path: String) -> String? {
        let file = filePath(path)
        guard let dot = file.lastIndex(of: "."), !file[dot...].contains("/") else { return nil }
        let ext = file[file.index(after: dot)...].uppercased()
        return ext.isEmpty ? nil : ext
    }

    /// How far below full scale a float source's rounding to `to` bits lies, floored so the claim
    /// holds: at most half the last bit, 2^-to (−6.02 dB a bit; 32 bits: −192.66 dB). A 64-bit
    /// float is rounded twice, to our f32 samples (half their last bit at most, 2^-25 below 1)
    /// and then to `to` bits: 24 bits are then −140.97 dB, not −144.49.
    public static func roundingFloorDb(sourceBits: Int?, to: Int) -> Int {
        let error = pow(2.0, -Double(to)) + ((sourceBits ?? 32) > 32 ? pow(2.0, -25.0) : 0)
        return Int((-20 * log10(error)).rounded(.down))
    }

    /// "DSD64", "DSD256" from a 1-bit rate (Hz).
    public static func dsdName(_ rate: Int) -> String {
        let base = rate % 44100 == 0 ? 44100.0 : 48000.0
        return "DSD\(Int((Double(rate) / base).rounded()))"
    }

    /// A file's name without its folder and extension.
    public static func fileName(_ p: String) -> String {
        let name = filePath(p).split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? p
        if let dot = name.lastIndex(of: "."), dot > name.startIndex { return String(name[..<dot]) }
        return name
    }

    /// The file name without a leading track number ("01 So What" → "So What").
    public static func trackName(_ p: String) -> String {
        let name = fileName(p)
        let trimmed = name.replacing(/^\d{1,3}(?:[\s._-]+|$)/, with: "")
        return trimmed.isEmpty ? name : trimmed
    }
}
