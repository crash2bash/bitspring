import Foundation

// The headphone picker's search (HeadphonePicker.svelte; Android's HeadphonePicker.kt): the
// models of the built-in profiles and of AutoEQ's whole catalogue, each with its measurements,
// found by every word typed. Pure and Sendable: the picker runs it off the main actor (the
// catalogue has thousands of models).

/// One measurement of a model: from the catalogue (`index`, as `eq_catalog` listed it), or
/// built in (`index` nil).
public struct HeadphoneMeasure: Sendable, Hashable {
    public var source: String
    public var rig: String?
    public var index: Int?

    public init(source: String, rig: String? = nil, index: Int? = nil) {
        self.source = source
        self.rig = rig
        self.index = index
    }
}

/// A model, with what the search compares and its measurements, the most careful first.
public struct HeadphoneModel: Sendable, Hashable, Identifiable {
    public let name: String
    /// Lower case, accents dropped, punctuation as spaces: "sennheiser hd 600".
    let key: String
    /// The same without spaces, so "hd600" finds "HD 600".
    let compact: String
    /// One of the built-in profiles' models (listed before anyone types).
    public let popular: Bool
    public let measures: [HeadphoneMeasure]

    public var id: String { name }

    init(name: String, popular: Bool, measures: [HeadphoneMeasure]) {
        self.name = name
        key = HeadphoneIndex.words(name).joined(separator: " ")
        compact = key.replacingOccurrences(of: " ", with: "")
        self.popular = popular
        self.measures = measures.sorted { HeadphoneIndex.rank($0) < HeadphoneIndex.rank($1) }
    }
}

public struct HeadphoneIndex: Sendable {
    public let models: [HeadphoneModel]

    /// At most this many matches are listed (the web's `LIMIT`).
    public static let limit = 60

    /// Whose measurements to suggest first: the most careful rigs, then the biggest databases.
    static let prefer = ["oratory1990", "crinacle", "Rtings", "Innerfidelity", "Headphone.com Legacy", "HypetheSonics", "Super Review", "Kuulokenurkka"]

    static func rank(_ m: HeadphoneMeasure) -> Int {
        prefer.firstIndex(of: m.source) ?? prefer.count
    }

    /// Lower case, accents dropped.
    static func fold(_ s: String) -> String {
        let scalars = s.lowercased().decomposedStringWithCompatibilityMapping.unicodeScalars.filter { !(0x300...0x36F).contains($0.value) }
        return String(String.UnicodeScalarView(scalars))
    }

    /// The words of `s`, folded: letters and digits, anything else a gap.
    static func words(_ s: String) -> [String] {
        fold(s).split { !($0.isLetter || $0.isNumber) }.map(String.init)
    }

    public init(models: [HeadphoneModel]) {
        self.models = models
    }

    /// The built-in profiles alone, until the catalogue is in.
    public init(builtIn: [HeadphoneProfile]) {
        models = builtIn.map { HeadphoneModel(name: $0.name, popular: true, measures: [HeadphoneMeasure(source: $0.source)]) }
    }

    /// The catalogue's models (each with every measurement of it); a built-in model the
    /// catalogue has dropped stays.
    public init(builtIn: [HeadphoneProfile], catalog: [CatalogEntry]) {
        var order: [String] = []
        var byName: [String: [HeadphoneMeasure]] = [:]
        for (i, e) in catalog.enumerated() {
            if byName[e.name] == nil { order.append(e.name) }
            byName[e.name, default: []].append(HeadphoneMeasure(source: e.source, rig: e.rig, index: i))
        }
        let popular = Set(builtIn.map(\.name))
        for b in builtIn where byName[b.name] == nil {
            order.append(b.name)
            byName[b.name] = [HeadphoneMeasure(source: b.source)]
        }
        models = order.map { HeadphoneModel(name: $0, popular: popular.contains($0), measures: byName[$0] ?? []) }
    }

    /// The models matching `query`, best first: every word typed must be in the name. With
    /// nothing typed, the popular ones by name.
    public func search(_ query: String) -> [HeadphoneModel] {
        let q = Self.words(query)
        guard let first = q.first else {
            return models.filter(\.popular).sorted { $0.name.localizedCompare($1.name) == .orderedAscending }
        }
        let joined = q.joined()
        var scored: [(Int, HeadphoneModel)] = []
        for m in models where q.allSatisfy({ m.compact.contains($0) }) {
            // Starts with what was typed; a word starts with it; anywhere.
            let score = m.compact.hasPrefix(joined) ? 0 : (" " + m.key).contains(" " + first) ? 1 : 2
            scored.append((score * 2 + (m.popular ? 0 : 1), m))
        }
        return scored.sorted { a, b in
            if a.0 != b.0 { return a.0 < b.0 }
            if a.1.name.count != b.1.name.count { return a.1.name.count < b.1.name.count }
            return a.1.name.localizedCompare(b.1.name) == .orderedAscending
        }.map(\.1)
    }

    /// `name` in pieces, the parts matching a word of `query` marked: "hd600" marks "HD 600".
    public static func pieces(_ name: String, query: String) -> [(text: String, hit: Bool)] {
        let q = words(query)
        let chars = Array(name)
        guard !q.isEmpty, !chars.isEmpty else { return [(name, false)] }
        // Letters and digits only, each remembering where it is in the name.
        var compact: [Character] = []
        var at: [Int] = []
        for (i, ch) in chars.enumerated() {
            for c in fold(String(ch)) where c.isLetter || c.isNumber {
                compact.append(c)
                at.append(i)
            }
        }
        var hit = [Bool](repeating: false, count: chars.count)
        for w in q {
            let wc = Array(w)
            guard !wc.isEmpty, wc.count <= compact.count else { continue }
            var i = 0
            while i + wc.count <= compact.count {
                if Array(compact[i..<(i + wc.count)]) == wc {
                    for k in i..<(i + wc.count) { hit[at[k]] = true }
                    i += wc.count
                } else {
                    i += 1
                }
            }
        }
        // The spaces inside a marked run belong to it.
        if chars.count > 2 {
            for i in 1..<(chars.count - 1) where !hit[i] && hit[i - 1] && hit[i + 1] { hit[i] = true }
        }
        var out: [(text: String, hit: Bool)] = []
        for (i, ch) in chars.enumerated() {
            if let last = out.last, last.hit == hit[i] {
                out[out.count - 1].text.append(ch)
            } else {
                out.append((String(ch), hit[i]))
            }
        }
        return out
    }
}
