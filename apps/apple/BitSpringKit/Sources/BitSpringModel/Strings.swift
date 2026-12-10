import Foundation
import os

/// The translations every platform shares: apps/desktop/src/lib/locales/<code>.json, bundled
/// into the apps as the folder `locales` and read as they are. A value is a string with
/// {named} placeholders, or an object of CLDR plural forms ({ one, few, many, other, ... }).
public final class Dictionaries: Sendable {
    public let folder: URL
    private let loaded = OSAllocatedUnfairLock<[String: [String: JSONValue]]>(initialState: [:])

    public init(folder: URL) {
        self.folder = folder
    }

    /// The dictionary of `code` (empty when the file is missing or unreadable).
    public func of(_ code: String) -> [String: JSONValue] {
        if let done = loaded.withLock({ $0[code] }) { return done }
        let url = folder.appending(path: "\(code).json")
        let dict = (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode([String: JSONValue].self, from: $0) } ?? [:]
        loaded.withLock { $0[code] = dict }
        return dict
    }

    /// The folder in the app (`locales`, a folder reference in the app's resources), else the
    /// repository's own, found from this source file: previews and tests read it there (a
    /// simulator reads the Mac's files).
    public static func locate(in bundle: Bundle = .main) -> Dictionaries {
        if let url = bundle.url(forResource: "locales", withExtension: nil) {
            return Dictionaries(folder: url)
        }
        return Dictionaries(folder: repositoryLocales)
    }

    /// apps/desktop/src/lib/locales, from apps/apple/BitSpringKit/Sources/BitSpringModel.
    public static var repositoryLocales: URL {
        URL(filePath: #filePath)
            .deletingLastPathComponent() // .../Sources/BitSpringModel
            .deletingLastPathComponent() // .../BitSpringKit/Sources
            .deletingLastPathComponent() // .../apple/BitSpringKit
            .deletingLastPathComponent() // .../apps/apple
            .deletingLastPathComponent() // .../apps
            .appending(path: "desktop/src/lib/locales", directoryHint: .isDirectory)
    }
}

/// Strings only the native apps have, until they join the shared dictionaries. A key found in a
/// dictionary wins over this table, so moving a string there needs no change here beyond
/// deleting its line.
let nativeStrings: [String: String] = [
    // The library: a disc's heading on a two-disc album's page; where the album goes beside
    // the lists, before one is chosen; the menus of the lists' orders and filters.
    "native.libDisc": "Disc {n}",
    "native.libPickAlbum": "Choose an album to see its tracks.",
    "native.libSortTracks": "Sort tracks",
    "native.libSortFilter": "Sort and filter",
    // Settings: the licences page (the web UI has none) and what it says.
    "native.licences": "Licences",
    "native.licenceApp": "BitSpring is open source, under the GNU General Public License, version 3.",
    "native.licenceFonts": "The app's type is Barlow and Barlow Semi Condensed by the Barlow Project Authors, under the SIL Open Font License.",
    // The Equalizer tab: the help that says how to work the curve by touch (the web UI's says
    // double-click, scroll and keys), and the share sheet in the Export menu.
    "native.eqNoBandsTouch": "No bands yet. Double-tap the graph where you want one, or add one below.",
    "native.eqEditorHelpTouch": "Drag a point to change its frequency and gain; pinch to change the selected band's Q. Double-tap the graph to add a band.",
    "native.eqShare": "Share…",
    // The playlists: a playlist's file in the share sheet (the web UI saves it to a folder).
    "native.share": "Share…",
    // An album's page: the menu with Add to playlist and Edit tags (the web UI has room for both
    // as keys of their own).
    "native.more": "More",
]

/// A UI language with its dictionary: what the screens translate with.
public final class Strings: Sendable {
    public let locale: UiLocale
    private let dict: [String: JSONValue]
    private let english: [String: JSONValue]
    private let numberLocale: Locale
    private let listSeparator: String

    public init(locale: UiLocale, dictionaries: Dictionaries) {
        self.locale = locale
        self.dict = dictionaries.of(locale.code)
        self.english = dictionaries.of(UiLocale.english.code)
        self.numberLocale = Locale(identifier: locale.numbers)
        if case .string(let sep) = dict["list.sep"] ?? english["list.sep"] {
            listSeparator = sep
        } else {
            listSeparator = ", "
        }
    }

    /// The system locale the language stands for (for the system's own formatting and views).
    public var systemLocale: Locale { Locale(identifier: locale.tag) }

    /// Whether `key` has a translation of its own in this language (not English, not the native table).
    public func has(_ key: String) -> Bool { dict[key] != nil }

    /// The language's own dictionary, then the native words in it (``nativeWords``), then
    /// English: the shared dictionary's, the native tables'.
    private func lookup(_ key: String) -> JSONValue? {
        if let own = dict[key] { return own }
        if let native = nativeWords[locale.code]?[key] { return .string(native) }
        return english[key] ?? (nativeStrings[key] ?? nativeWords[UiLocale.english.code]?[key]).map(JSONValue.string)
    }

    /// Translate `key`, filling {placeholders}. Numbers go in as given: format them with ``num(_:maxFraction:)``.
    public func t(_ key: String, _ params: [String: String?] = [:]) -> String {
        switch lookup(key) {
        case .string(let s):
            return fill(s, params)
        case .object(let forms):
            if case .string(let s) = forms["other"] { return fill(s, params) }
            return key
        default:
            return key
        }
    }

    /// A counted phrase: the plural form for `n`, which also fills {n} (formatted).
    public func tn(_ key: String, _ n: Double, _ params: [String: String?] = [:]) -> String {
        var all = params
        all["n"] = num(n)
        guard case .object(let forms) = lookup(key) else { return t(key, all) }
        let category = PluralRules.category(of: n, language: locale.code)
        if case .string(let s) = forms[category] ?? forms["other"] { return fill(s, all) }
        return key
    }

    /// A number in the UI language's style ("44.1", "44,1"), with at most `maxFraction` decimals.
    public func num(_ n: Double, maxFraction: Int = 1) -> String {
        n.formatted(.number.precision(.fractionLength(0...maxFraction)).locale(numberLocale))
    }

    /// The same without the thousands' separator ("2230", "2230,5"): a number in a field to type
    /// over, which reads back as itself.
    public func plainNum(_ n: Double, maxFraction: Int = 1) -> String {
        n.formatted(.number.precision(.fractionLength(0...maxFraction)).grouping(.never).locale(numberLocale))
    }

    public func num(_ n: Int) -> String {
        n.formatted(.number.locale(numberLocale))
    }

    /// List items joined the way the UI language does (", " / "、" / "، "), empty ones left out.
    public func list(_ items: String?...) -> String { list(items) }

    public func list(_ items: [String?]) -> String {
        items.compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: listSeparator)
    }

    /// Sentences run together: with a space, except in Chinese and Japanese, which use none.
    public func sentences(_ items: String?...) -> String {
        let glue = locale.code.hasPrefix("zh") || locale.code == "ja" ? "" : " "
        return items.compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: glue)
    }

    private func fill(_ s: String, _ params: [String: String?]) -> String {
        guard !params.isEmpty, s.contains("{") else { return s }
        var out = ""
        var rest = Substring(s)
        while let open = rest.firstIndex(of: "{") {
            out += rest[..<open]
            let after = rest[rest.index(after: open)...]
            if let close = after.firstIndex(of: "}"),
               case let name = String(after[..<close]),
               !name.isEmpty, name.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" }),
               let value = params[name] {
                out += value ?? ""
                rest = after[after.index(after: close)...]
            } else {
                out += "{"
                rest = after
            }
        }
        return out + rest
    }
}

/// CLDR plural categories, for the 24 languages (what Intl.PluralRules gives the web UI and
/// ICU the Android app). Foundation has no public way to ask for them, and the rules for whole
/// numbers are short; a number with decimals gets the category CLDR gives such numbers.
enum PluralRules {
    static func category(of n: Double, language code: String) -> String {
        let lang = code.split(separator: "-").first.map(String.init) ?? code
        let whole = n.rounded(.towardZero) == n
        let i = Int(abs(n).rounded(.towardZero))
        let mod10 = i % 10
        let mod100 = i % 100
        switch lang {
        case "zh", "ja", "ko":
            return "other"
        case "fr", "pt":
            if i == 0 || i == 1 { return "one" }
            if whole && i != 0 && i % 1_000_000 == 0 { return "many" }
            return "other"
        case "es", "it":
            if whole && i == 1 { return "one" }
            if whole && i != 0 && i % 1_000_000 == 0 { return "many" }
            return "other"
        case "ro":
            if whole && i == 1 { return "one" }
            if !whole || i == 0 || (1...19).contains(mod100) { return "few" }
            return "other"
        case "pl":
            guard whole else { return "other" }
            if i == 1 { return "one" }
            if (2...4).contains(mod10) && !(12...14).contains(mod100) { return "few" }
            return "many"
        case "cs":
            guard whole else { return "many" }
            if i == 1 { return "one" }
            if (2...4).contains(i) { return "few" }
            return "other"
        case "ru", "uk":
            guard whole else { return "other" }
            if mod10 == 1 && mod100 != 11 { return "one" }
            if (2...4).contains(mod10) && !(12...14).contains(mod100) { return "few" }
            return "many"
        case "ar":
            guard whole else { return "other" }
            switch i {
            case 0: return "zero"
            case 1: return "one"
            case 2: return "two"
            default:
                if (3...10).contains(mod100) { return "few" }
                if (11...99).contains(mod100) { return "many" }
                return "other"
            }
        default:
            // en, de, nl, sv, da, nb, fi, el, hu, tr
            return whole && i == 1 ? "one" : "other"
        }
    }
}
