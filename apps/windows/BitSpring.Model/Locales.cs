using System.Globalization;

namespace BitSpring.Model;

/// <summary>
/// A UI language. Mirrors <c>Locale</c> in apps/desktop/src/lib/i18n.svelte.ts (and the Apple
/// app's and Android's <c>UiLocale</c>).
/// </summary>
/// <param name="Code">The dictionary's file name (locales/&lt;code&gt;.json), and the value kept for a manual choice.</param>
/// <param name="Tag">BCP 47 tag, for plural rules and the system's formatting.</param>
/// <param name="Name">The language's name in itself, for the picker.</param>
/// <param name="Rtl">Written right to left.</param>
/// <param name="Numbers">The culture numbers are written in: Arabic keeps Western digits, as spec sheets do.</param>
public sealed record UiLocale(string Code, string Tag, string Name, bool Rtl = false, string? Numbers = null)
{
    /// <summary>The same 24 languages as the website, the desktop app, Android and the Apple app, in the same order.</summary>
    public static readonly IReadOnlyList<UiLocale> All =
    [
        new("en", "en", "English"),
        new("de", "de", "Deutsch"),
        new("fr", "fr", "Français"),
        new("es", "es", "Español"),
        new("it", "it", "Italiano"),
        new("pt-br", "pt-BR", "Português"),
        new("nl", "nl", "Nederlands"),
        new("sv", "sv", "Svenska"),
        new("da", "da", "Dansk"),
        new("nb", "nb", "Norsk"),
        new("fi", "fi", "Suomi"),
        new("pl", "pl", "Polski"),
        new("cs", "cs", "Čeština"),
        new("hu", "hu", "Magyar"),
        new("ro", "ro", "Română"),
        new("el", "el", "Ελληνικά"),
        new("tr", "tr", "Türkçe"),
        new("uk", "uk", "Українська"),
        new("ru", "ru", "Русский"),
        new("ar", "ar", "العربية", Rtl: true, Numbers: "ar-u-nu-latn"),
        new("zh-hans", "zh-Hans", "简体中文"),
        new("zh-hant", "zh-Hant", "繁體中文"),
        new("ja", "ja", "日本語"),
        new("ko", "ko", "한국어"),
    ];

    public static UiLocale English => All[0];

    /// <summary>The value of the <c>language</c> setting that follows the system.</summary>
    public const string Auto = "auto";

    /// <summary>The culture numbers are formatted in.</summary>
    public CultureInfo NumberCulture => CultureInfo.GetCultureInfo(Numbers ?? Tag);

    /// <summary>The language with this code, if there is one.</summary>
    public static UiLocale? OfCode(string code) => All.FirstOrDefault(l => l.Code == code);

    /// <summary>
    /// The best locale for a system language tag such as "pt-PT", "zh-TW", "no" or "sr-Latn"
    /// (as i18n.svelte.ts's matchLocale does).
    /// </summary>
    public static UiLocale? Match(string tag)
    {
        string[] parts = tag.ToLowerInvariant().Replace('_', '-').Split('-', StringSplitOptions.RemoveEmptyEntries);
        if (parts.Length == 0)
        {
            return null;
        }
        string lang = parts[0];
        if (lang == "zh")
        {
            bool traditional = parts.Skip(1).Any(p => p is "hant" or "tw" or "hk" or "mo");
            return OfCode(traditional ? "zh-hant" : "zh-hans");
        }
        if (lang is "no" or "nn" or "nb")
        {
            return OfCode("nb");
        }
        return All.FirstOrDefault(l => l.Tag.ToLowerInvariant().Split('-')[0] == lang);
    }

    /// <summary>The first of the system's languages that we have, else English.</summary>
    public static UiLocale Pick(IEnumerable<string> tags) => tags.Select(Match).FirstOrDefault(l => l is not null) ?? English;

    /// <summary><see cref="Auto"/> (follow the system's languages, <paramref name="systemTags"/>) or a locale code.</summary>
    public static UiLocale Resolve(string preference, IEnumerable<string> systemTags) =>
        preference == Auto ? Pick(systemTags) : OfCode(preference) ?? English;

    /// <summary>
    /// The system's display language as .NET knows it, and the languages it falls back to
    /// ("pt-PT", then "pt"). The core's <c>system_locales</c> lists all the user's preferred
    /// languages: use that where it is at hand.
    /// </summary>
    public static IReadOnlyList<string> SystemTags()
    {
        var tags = new List<string>();
        for (var culture = CultureInfo.CurrentUICulture; culture.Name.Length > 0; culture = culture.Parent)
        {
            tags.Add(culture.Name);
        }
        return tags;
    }
}

/// <summary>
/// CLDR plural categories, for the 24 languages (what Intl.PluralRules gives the web UI). The
/// rules for whole numbers are short; a number with decimals gets the category CLDR gives such
/// numbers.
/// </summary>
public static class PluralRules
{
    public static string Category(double n, string languageCode)
    {
        string lang = languageCode.Split('-')[0];
        bool whole = Math.Truncate(n) == n;
        long i = (long)Math.Abs(Math.Truncate(n));
        long mod10 = i % 10;
        long mod100 = i % 100;
        switch (lang)
        {
            case "zh" or "ja" or "ko":
                return "other";
            case "fr" or "pt":
                if (i is 0 or 1) return "one";
                if (whole && i != 0 && i % 1_000_000 == 0) return "many";
                return "other";
            case "es" or "it":
                if (whole && i == 1) return "one";
                if (whole && i != 0 && i % 1_000_000 == 0) return "many";
                return "other";
            case "ro":
                if (whole && i == 1) return "one";
                if (!whole || i == 0 || mod100 is >= 1 and <= 19) return "few";
                return "other";
            case "pl":
                if (!whole) return "other";
                if (i == 1) return "one";
                if (mod10 is >= 2 and <= 4 && mod100 is not (>= 12 and <= 14)) return "few";
                return "many";
            case "cs":
                if (!whole) return "many";
                if (i == 1) return "one";
                if (i is >= 2 and <= 4) return "few";
                return "other";
            case "ru" or "uk":
                if (!whole) return "other";
                if (mod10 == 1 && mod100 != 11) return "one";
                if (mod10 is >= 2 and <= 4 && mod100 is not (>= 12 and <= 14)) return "few";
                return "many";
            case "ar":
                if (!whole) return "other";
                return i switch
                {
                    0 => "zero",
                    1 => "one",
                    2 => "two",
                    _ when mod100 is >= 3 and <= 10 => "few",
                    _ when mod100 is >= 11 and <= 99 => "many",
                    _ => "other",
                };
            default:
                // en, de, nl, sv, da, nb, fi, el, hu, tr
                return whole && i == 1 ? "one" : "other";
        }
    }
}
