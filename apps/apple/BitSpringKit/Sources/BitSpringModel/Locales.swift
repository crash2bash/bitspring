import Foundation

/// A UI language. Mirrors `Locale` in apps/desktop/src/lib/i18n.svelte.ts (and Android's
/// `UiLocale`).
public struct UiLocale: Sendable, Hashable, Identifiable {
    /// The dictionary's file name (locales/<code>.json), and the value kept for a manual choice.
    public let code: String
    /// BCP 47 tag, for plural rules and the system's formatting.
    public let tag: String
    /// The language's name in itself, for the picker.
    public let name: String
    public let rtl: Bool
    /// The locale numbers are written in: Arabic keeps Western digits, as spec sheets do.
    public let numbers: String

    public var id: String { code }

    init(_ code: String, _ tag: String, _ name: String, rtl: Bool = false, numbers: String? = nil) {
        self.code = code
        self.tag = tag
        self.name = name
        self.rtl = rtl
        self.numbers = numbers ?? tag
    }

    /// The same 24 languages as the website, the desktop app and Android, in the same order.
    public static let all: [UiLocale] = [
        UiLocale("en", "en", "English"),
        UiLocale("de", "de", "Deutsch"),
        UiLocale("fr", "fr", "Français"),
        UiLocale("es", "es", "Español"),
        UiLocale("it", "it", "Italiano"),
        UiLocale("pt-br", "pt-BR", "Português"),
        UiLocale("nl", "nl", "Nederlands"),
        UiLocale("sv", "sv", "Svenska"),
        UiLocale("da", "da", "Dansk"),
        UiLocale("nb", "nb", "Norsk"),
        UiLocale("fi", "fi", "Suomi"),
        UiLocale("pl", "pl", "Polski"),
        UiLocale("cs", "cs", "Čeština"),
        UiLocale("hu", "hu", "Magyar"),
        UiLocale("ro", "ro", "Română"),
        UiLocale("el", "el", "Ελληνικά"),
        UiLocale("tr", "tr", "Türkçe"),
        UiLocale("uk", "uk", "Українська"),
        UiLocale("ru", "ru", "Русский"),
        UiLocale("ar", "ar", "العربية", rtl: true, numbers: "ar@numbers=latn"),
        UiLocale("zh-hans", "zh-Hans", "简体中文"),
        UiLocale("zh-hant", "zh-Hant", "繁體中文"),
        UiLocale("ja", "ja", "日本語"),
        UiLocale("ko", "ko", "한국어"),
    ]

    public static let english = all[0]

    /// The value of the `language` setting that follows the system.
    public static let auto = "auto"

    /// The best locale for a system language tag such as "pt-PT", "zh-TW", "no" or "sr-Latn"
    /// (as i18n.svelte.ts's matchLocale does).
    public static func match(_ tag: String) -> UiLocale? {
        let parts = tag.lowercased().replacingOccurrences(of: "_", with: "-").split(separator: "-").map(String.init)
        guard let lang = parts.first else { return nil }
        let rest = parts.dropFirst()
        if lang == "zh" {
            let traditional = rest.contains { ["hant", "tw", "hk", "mo"].contains($0) }
            return all.first { $0.code == (traditional ? "zh-hant" : "zh-hans") }
        }
        if ["no", "nn", "nb"].contains(lang) { return all.first { $0.code == "nb" } }
        return all.first { $0.tag.lowercased().split(separator: "-").first.map(String.init) == lang }
    }

    /// The first of the system's languages that we have, else English.
    public static func pick(_ tags: [String]) -> UiLocale {
        tags.lazy.compactMap(match).first ?? english
    }

    /// `auto` (follow the system's languages, `systemTags`) or a locale code.
    public static func resolve(_ preference: String, systemTags: [String]) -> UiLocale {
        if preference == auto { return pick(systemTags) }
        return all.first { $0.code == preference } ?? english
    }
}
