import BitSpringCore
import Foundation

// The stand-in core's equalizer (FakeBackend's `eq_*` commands): the presets and bindings as
// apps/desktop/src-tauri/src/eq.rs keeps them, a few dozen built-in headphone profiles and a
// catalogue of a few thousand made-up measurements to search, and import and export of
// Equalizer APO text and the app's own JSON. It plays nothing: the curve is the Swift one.

struct FakeEq: Sendable {
    var state: EqState
    /// The next new preset's number.
    var next = 1

    init(state: EqState = EqState(perDevice: true)) {
        self.state = state
        next = state.presets.count + 1
    }

    mutating func newId() -> String {
        defer { next += 1 }
        return "eq\(next)"
    }

    /// `preset` kept (sanitised as the core does), with a fresh id.
    mutating func add(_ preset: EqPreset) -> String {
        var p = Self.sanitized(preset)
        if p.name.trimmingCharacters(in: .whitespaces).isEmpty { p.name = "EQ" }
        let id = newId()
        state.presets.append(StoredPreset(id: id, preset: p, updated: Int64(Date().timeIntervalSince1970)))
        return id
    }

    /// Output `key` plays `binding` from now on (eq.rs's `bind`).
    mutating func bind(_ key: String, _ binding: DeviceEq) throws {
        if binding.mode == "preset" {
            guard let id = binding.id, state.preset(id) != nil else { throw Self.error("eqNotFound") }
            state.last[key] = id
            state.activeId = id
        }
        state.devices[key] = binding
    }

    /// New presets `ids`: the first plays on output `key` and only there (eq.rs's `place_new`).
    mutating func placeNew(_ ids: [String], key: String?) throws {
        guard let first = ids.first else { return }
        if let key { try bind(key, .preset(first)) } else { state.activeId = first }
    }

    mutating func delete(_ id: String) {
        state.presets.removeAll { $0.id == id }
        if state.activeId == id { state.activeId = state.presets.first?.id }
        state.devices = state.devices.filter { $0.value != .preset(id) }
        state.last = state.last.filter { $0.value != id }
    }

    /// The core's error `{"code": code}`.
    static func error(_ code: String, detail: String? = nil) -> CoreError {
        var json: [String: String] = ["code": code]
        if let detail { json["detail"] = detail }
        return CoreError(json: (try? JSONEncoder().encode(json)) ?? Data())
    }

    static func sanitized(_ preset: EqPreset) -> EqPreset {
        var p = preset
        func fin(_ v: Double, _ d: Double) -> Double { v.isFinite ? v : d }
        p.preamp = min(30, max(-60, fin(p.preamp, 0)))
        p.balance = min(24, max(-24, fin(p.balance, 0)))
        for i in p.bands.indices {
            p.bands[i].freq = min(40000, max(10, fin(p.bands[i].freq, 1000)))
            p.bands[i].gain = min(30, max(-30, fin(p.bands[i].gain, 0)))
            p.bands[i].q = min(50, max(0.05, fin(p.bands[i].q, 0.707)))
            p.bands[i].slope = min(48, max(6, p.bands[i].slope)) / 6 * 6
        }
        p.curve = p.curve.filter { $0.hz.isFinite && $0.db.isFinite && $0.hz > 0 }.sorted { $0.hz < $1.hz }
        return p
    }

    // MARK: Import and export (Equalizer APO and the app's JSON; the core reads many more)

    /// Presets from `text` named `name` where it doesn't say; the core's refusals as its own.
    static func importText(_ text: String, name: String) throws -> [EqPreset] {
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var presets: [EqPreset]
        if body.hasPrefix("{") {
            guard let data = body.data(using: .utf8), let any = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw error("eqFormat") }
            if any["format"] as? String == "hifi-eq" {
                struct File: Decodable { var presets: [EqPreset] }
                guard let file = try? JSONDecoder().decode(File.self, from: data) else { throw error("eqFormat") }
                presets = file.presets
            } else if any["bands"] != nil {
                guard var p = try? JSONDecoder().decode(EqPreset.self, from: data) else { throw error("eqFormat") }
                if p.name.isEmpty { p.name = name }
                presets = [p]
            } else {
                throw error("eqFormat")
            }
        } else if body.lowercased().split(separator: "\n").contains(where: { $0.trimmingCharacters(in: .whitespaces).hasPrefix("filter") || $0.trimmingCharacters(in: .whitespaces).hasPrefix("preamp:") }) {
            presets = [apo(body, name: name)]
        } else {
            throw error("eqFormat")
        }
        presets = presets.map(sanitized)
        if presets.isEmpty || presets.allSatisfy({ $0.bands.isEmpty && $0.curve.isEmpty && $0.preamp == 0 }) { throw error("eqEmpty") }
        return presets
    }

    /// "Preamp: -6.4 dB" and "Filter 1: ON PK Fc 105 Hz Gain 6.0 dB Q 0.70" lines.
    static func apo(_ text: String, name: String) -> EqPreset {
        var p = EqPreset(name: name)
        let kinds: [String: FilterKind] = ["PK": .peak, "PEQ": .peak, "LSC": .lowShelf, "LS": .lowShelf, "HSC": .highShelf, "HS": .highShelf, "LP": .lowPass, "LPQ": .lowPass, "HP": .highPass, "HPQ": .highPass, "BP": .bandPass, "NO": .notch, "AP": .allPass]
        for raw in text.split(separator: "\n") {
            let line = raw.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init)?.trimmingCharacters(in: .whitespaces) ?? ""
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].lowercased()
            let words = line[line.index(after: colon)...].split(separator: " ").map(String.init)
            if key == "preamp" {
                p.preamp += words.first.flatMap { Double($0.replacingOccurrences(of: ",", with: ".")) } ?? 0
            } else if key.hasPrefix("filter"), words.count >= 2, let kind = kinds[words[1].uppercased()] {
                var b = EqBand(enabled: words[0].uppercased() == "ON", kind: kind)
                func value(after label: String) -> Double? {
                    guard let i = words.firstIndex(where: { $0.caseInsensitiveCompare(label) == .orderedSame }), i + 1 < words.count else { return nil }
                    return Double(words[i + 1].replacingOccurrences(of: ",", with: "."))
                }
                b.freq = value(after: "Fc") ?? 1000
                b.gain = value(after: "Gain") ?? 0
                b.q = value(after: "Q") ?? 0.707
                p.bands.append(b)
            }
        }
        return p
    }

    static func fmt(_ v: Double, _ dp: Int) -> String {
        var s = String(format: "%.\(dp)f", v)
        if s.contains(".") {
            while s.hasSuffix("0") { s.removeLast() }
            if s.hasSuffix(".") { s.removeLast() }
        }
        return s == "-0" ? "0" : s
    }

    static func export(_ presets: [EqPreset], _ format: EqFormat) -> String {
        guard let p = presets.first else { return "" }
        switch format {
        case .hifi:
            struct File: Encodable {
                let format = "hifi-eq"
                let version = 1
                let presets: [EqPreset]
            }
            let e = JSONEncoder()
            e.outputFormatting = [.prettyPrinted, .sortedKeys]
            return String(decoding: (try? e.encode(File(presets: presets))) ?? Data(), as: UTF8.self) + "\n"
        case .apo:
            let codes: [FilterKind: String] = [.peak: "PK", .lowShelf: "LSC", .highShelf: "HSC", .lowPass: "LPQ", .highPass: "HPQ", .bandPass: "BP", .notch: "NO", .allPass: "AP"]
            var out = "# \(p.name)\n# Exported from BitSpring\nPreamp: \(fmt(EqMath.effectivePreamp(p), 1)) dB\n"
            for (i, b) in p.bands.enumerated() {
                out += "Filter \(i + 1): \(b.enabled ? "ON" : "OFF") \(codes[b.kind] ?? "PK") Fc \(fmt(b.freq, 1)) Hz Gain \(fmt(b.gain, 1)) dB Q \(fmt(b.q, 3))\n"
            }
            return out
        case .graphicEq, .csv, .easyEffects:
            let freqs = EqMath.logspace(20, 20000, 32)
            let pts = freqs.map { (f: $0, db: EqMath.responseDb(p, $0, 0)) }
            switch format {
            case .graphicEq: return "GraphicEQ: " + pts.map { "\(fmt($0.f, 1)) \(fmt($0.db, 1))" }.joined(separator: "; ") + "\n"
            case .csv: return "frequency,raw\n" + pts.map { "\(fmt($0.f, 2)),\(fmt($0.db, 2))" }.joined(separator: "\n") + "\n"
            default: return "{\"output\":{\"equalizer#0\":{\"num-bands\":\(p.bands.count)}}}\n"
            }
        }
    }

    // MARK: Headphones

    /// A profile's preset, worked out from its name and source (the same every time): a bass
    /// shelf, a few peaks, a treble shelf, the preamp that keeps it from clipping.
    static func profilePreset(name: String, source: String) -> EqPreset {
        var hash: UInt64 = 1469598103934665603
        for b in "\(name)|\(source)".utf8 { hash = (hash ^ UInt64(b)) &* 1099511628211 }
        var random = SeededRandom(seed: hash)
        func pick(_ range: ClosedRange<Double>) -> Double { (Double.random(in: range, using: &random) * 10).rounded() / 10 }
        var p = EqPreset(name: name)
        p.bands = [
            EqBand(kind: .lowShelf, freq: 105, gain: pick(-2...7), q: 0.7),
            EqBand(kind: .peak, freq: (Double.random(in: 150...400, using: &random)).rounded(), gain: pick(-4...2), q: pick(0.6...1.4)),
            EqBand(kind: .peak, freq: (Double.random(in: 1500...3500, using: &random) / 10).rounded() * 10, gain: pick(-5...4), q: pick(1...3)),
            EqBand(kind: .peak, freq: (Double.random(in: 5000...7500, using: &random) / 10).rounded() * 10, gain: pick(-6...5), q: pick(2...5)),
            EqBand(kind: .peak, freq: (Double.random(in: 8000...9500, using: &random) / 10).rounded() * 10, gain: pick(-4...3), q: pick(2...6)),
            EqBand(kind: .highShelf, freq: 10000, gain: pick(-4...4), q: 0.7),
        ]
        p.preamp = -(EqMath.maxBoostDb(p) * 10).rounded(.up) / 10
        return p
    }

    /// The built-in profiles' models (popular headphones).
    static let builtIn: [HeadphoneProfile] = [
        "AirPods Pro", "AirPods Pro 2", "AirPods Max", "AKG K371", "AKG K702", "Audeze LCD-2",
        "Audio-Technica ATH-M50x", "Beyerdynamic DT 770 PRO 80 Ohm", "Beyerdynamic DT 990 PRO",
        "Bose QuietComfort 45", "Focal Clear", "HiFiMAN Ananda", "HiFiMAN Sundara", "Koss Porta Pro",
        "Moondrop Blessing 2", "Philips SHP9500", "Samsung Galaxy Buds2 Pro", "Sennheiser HD 560S",
        "Sennheiser HD 600", "Sennheiser HD 650", "Sennheiser HD 800 S", "Sennheiser Momentum 4 Wireless",
        "Sony WH-1000XM4", "Sony WH-1000XM5", "Sony WF-1000XM5",
    ].map { HeadphoneProfile(name: $0, source: "oratory1990") }

    /// A catalogue of a few thousand measurements: the built-in models, measured again by
    /// others, and made-up models of the same makers.
    static let catalog: [CatalogEntry] = {
        let sources: [(String, String?)] = [("oratory1990", "GRAS 43AG-7"), ("crinacle", "EARS + 711"), ("Rtings", "HMS II.3"), ("Innerfidelity", nil), ("Super Review", "B&K 5128")]
        var out: [CatalogEntry] = []
        for (i, b) in builtIn.enumerated() {
            for k in 0..<(1 + i % 3) { out.append(CatalogEntry(name: b.name, source: sources[k].0, rig: sources[k].1)) }
        }
        let makers: [(String, [String])] = [
            ("Sennheiser", ["HD", "IE", "Momentum", "PXC"]), ("Sony", ["MDR-", "WH-", "WF-", "IER-"]),
            ("Beyerdynamic", ["DT ", "T", "Amiron ", "Xelento "]), ("Audio-Technica", ["ATH-M", "ATH-R", "ATH-AD", "ATH-W"]),
            ("AKG", ["K", "N", "K-"]), ("HiFiMAN", ["HE", "Edition ", "Arya ", "Deva "]),
            ("Audeze", ["LCD-", "MM-", "Euclid "]), ("Focal", ["Utopia ", "Elex ", "Bathys ", "Stellia "]),
            ("Moondrop", ["Aria ", "Kato ", "Variations ", "Starfield "]), ("Shure", ["SRH", "SE", "Aonic "]),
            ("Grado", ["SR", "RS", "GS"]), ("Philips", ["SHP", "Fidelio X", "TAH"]),
            ("Bose", ["QuietComfort ", "NC ", "SoundLink "]), ("Beats", ["Studio ", "Solo ", "Powerbeats "]),
            ("Samsung", ["Galaxy Buds ", "Level "]), ("Etymotic", ["ER", "ER4"]), ("Koss", ["KPH", "ESP", "UR"]),
            ("Denon", ["AH-D", "AH-C"]), ("Fostex", ["TH", "T50RP Mk", "TR-"]), ("Meze", ["99 ", "Empyrean ", "Liric "]),
            ("Final", ["E", "A", "D"]), ("Campfire Audio", ["Andromeda ", "Solaris ", "Ara "]),
            ("Dan Clark Audio", ["Aeon ", "Ether ", "Stealth "]), ("Stax", ["SR-L", "SR-00", "SR-X"]),
            ("JBL", ["Tune ", "Live ", "Club "]), ("Jabra", ["Elite ", "Evolve "]), ("Anker", ["Soundcore Life Q", "Soundcore Liberty "]),
            ("Tin HiFi", ["T", "P"]), ("Thieaudio", ["Monarch ", "Oracle ", "Clairvoyance "]), ("7Hz", ["Timeless ", "Salnotes Zero ", "Sonus "]),
        ]
        var random = SeededRandom(seed: 42)
        for (maker, series) in makers {
            for s in series {
                for n in 0..<14 {
                    let number = s.hasSuffix(" ") ? "\(n + 1)" : "\(100 + n * 50 + Int.random(in: 0..<40, using: &random))"
                    let name = "\(maker) \(s)\(number)"
                    let count = 1 + Int.random(in: 0..<3, using: &random)
                    for k in 0..<count {
                        let src = sources[(n + k) % sources.count]
                        out.append(CatalogEntry(name: name, source: src.0, rig: src.1))
                    }
                }
            }
        }
        return out
    }()
}
