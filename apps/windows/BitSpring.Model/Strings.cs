using System.Collections.Concurrent;
using System.Globalization;
using System.Text;
using System.Text.Json;

namespace BitSpring.Model;

/// <summary>
/// The translations every platform shares: apps/desktop/src/lib/locales/&lt;code&gt;.json, linked
/// into the app's output as the folder <c>locales</c> and read as they are. A value is a string
/// with {named} placeholders, or an object of CLDR plural forms ({ one, few, many, other, ... }).
/// </summary>
public sealed class Dictionaries(string folder)
{
    private readonly ConcurrentDictionary<string, IReadOnlyDictionary<string, Entry>> loaded = new();

    public string Folder { get; } = folder;

    /// <summary>The folder beside the app (<c>locales</c>, where the project files put the dictionaries).</summary>
    public static Dictionaries Locate() => new(Path.Join(AppContext.BaseDirectory, "locales"));

    /// <summary>The dictionary of <paramref name="code"/> (empty when the file is missing or unreadable).</summary>
    public IReadOnlyDictionary<string, Entry> Of(string code) => loaded.GetOrAdd(code, Load);

    private IReadOnlyDictionary<string, Entry> Load(string code)
    {
        var dict = new Dictionary<string, Entry>();
        try
        {
            using var document = JsonDocument.Parse(File.ReadAllBytes(Path.Join(Folder, code + ".json")));
            foreach (var item in document.RootElement.EnumerateObject())
            {
                if (item.Value.ValueKind == JsonValueKind.String)
                {
                    dict[item.Name] = new Entry(item.Value.GetString()!, null);
                }
                else if (item.Value.ValueKind == JsonValueKind.Object)
                {
                    var forms = new Dictionary<string, string>();
                    foreach (var form in item.Value.EnumerateObject())
                    {
                        if (form.Value.ValueKind == JsonValueKind.String)
                        {
                            forms[form.Name] = form.Value.GetString()!;
                        }
                    }
                    dict[item.Name] = new Entry(null, forms);
                }
            }
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or JsonException)
        {
            // Missing or unreadable: the language falls back to English, key by key.
        }
        return dict;
    }

    /// <summary>A translation: a text, or its plural forms by CLDR category.</summary>
    public sealed record Entry(string? Text, IReadOnlyDictionary<string, string>? Forms);
}

/// <summary>A UI language with its dictionary: what the screens translate with.</summary>
public sealed partial class Strings
{
    /// <summary>
    /// Strings only the native apps have, until they join the shared dictionaries: by key, then by
    /// language code (English, "en", always there; a language missing falls back to it). A key
    /// found in a dictionary wins over this table, so moving a string there needs no change here
    /// beyond deleting its lines.
    /// </summary>
    private static readonly Dictionary<string, Dictionary<string, string>> NativeStrings = new()
    {
        // How the signal card's header names the way to the DAC on Windows ("FiiO Q7, WASAPI
        // exclusive"): the web UI names the connection there (USB), the design the audio API's mode.
        ["native.wasapiExclusive"] = new() { ["en"] = "WASAPI exclusive" },
        ["native.wasapiShared"] = new() { ["en"] = "WASAPI shared" },
        // The small window the first start of the website's or the Store's build shows while it
        // takes the Tauri app's settings over, when that takes more than a moment (ImportWindow).
        ["native.importing"] = new()
        {
            ["en"] = "Bringing your settings over from the previous BitSpring…",
            ["de"] = "Deine Einstellungen werden aus dem bisherigen BitSpring übernommen…",
            ["fr"] = "Reprise de vos réglages depuis l’ancien BitSpring…",
            ["es"] = "Trayendo tus ajustes del BitSpring anterior…",
        },
        // The name of a "…" key that opens a menu of more actions (the album page's, a
        // playlist's), as the Apple app has it: read out by a screen reader, shown as its tip.
        ["native.more"] = new()
        {
            ["en"] = "More",
            ["de"] = "Mehr",
            ["fr"] = "Plus",
            ["es"] = "Más",
            ["it"] = "Altro",
            ["pt-br"] = "Mais",
            ["nl"] = "Meer",
            ["sv"] = "Mer",
            ["da"] = "Mere",
            ["nb"] = "Mer",
            ["fi"] = "Lisää",
            ["pl"] = "Więcej",
            ["cs"] = "Další",
            ["hu"] = "Továbbiak",
            ["ro"] = "Mai multe",
            ["el"] = "Περισσότερα",
            ["tr"] = "Daha fazla",
            ["uk"] = "Більше",
            ["ru"] = "Ещё",
            ["ar"] = "المزيد",
            ["zh-hans"] = "更多",
            ["zh-hant"] = "更多",
            ["ja"] = "その他",
            ["ko"] = "더보기",
        },
    };

    private readonly IReadOnlyDictionary<string, Dictionaries.Entry> dict;
    private readonly IReadOnlyDictionary<string, Dictionaries.Entry> english;
    private readonly CultureInfo numbers;
    private readonly string listSeparator;

    public Strings(UiLocale locale, Dictionaries dictionaries)
    {
        Locale = locale;
        dict = dictionaries.Of(locale.Code);
        english = dictionaries.Of(UiLocale.English.Code);
        numbers = locale.NumberCulture;
        listSeparator = Lookup("list.sep")?.Text ?? ", ";
    }

    public UiLocale Locale { get; }

    /// <summary>The language the system asks for (<see cref="UiLocale.SystemTags"/>), English when we have none of its languages.</summary>
    public static Strings ForSystem(Dictionaries dictionaries) => new(UiLocale.Pick(UiLocale.SystemTags()), dictionaries);

    /// <summary>Whether <paramref name="key"/> has a translation of its own in this language (not English, not the native table).</summary>
    public bool Has(string key) => dict.ContainsKey(key);

    private Dictionaries.Entry? Lookup(string key) =>
        dict.GetValueOrDefault(key)
        ?? Native(key, Locale.Code)
        ?? english.GetValueOrDefault(key)
        ?? Native(key, UiLocale.English.Code);

    private static Dictionaries.Entry? Native(string key, string code) =>
        NativeStrings.TryGetValue(key, out var byCode) && byCode.TryGetValue(code, out string? text)
            ? new Dictionaries.Entry(text, null)
            : NetworkStrings.TryGetValue(code, out var words) && words.TryGetValue(key, out string? word)
                ? new Dictionaries.Entry(word, null)
                : null;

    /// <summary>Translates <paramref name="key"/>, filling {placeholders}. Numbers go in as given: format them with <see cref="Num(double, int)"/>.</summary>
    public string T(string key, params ReadOnlySpan<(string Name, string? Value)> values)
    {
        var entry = Lookup(key);
        string? text = entry?.Text ?? entry?.Forms?.GetValueOrDefault("other");
        return text is null ? key : Fill(text, values);
    }

    /// <summary>A counted phrase: the plural form for <paramref name="n"/>, which also fills {n} (formatted).</summary>
    public string Tn(string key, double n, params ReadOnlySpan<(string Name, string? Value)> values)
    {
        (string, string?)[] all = [.. values, ("n", Num(n))];
        var entry = Lookup(key);
        if (entry?.Forms is not { } forms)
        {
            return T(key, all);
        }
        string? text = forms.GetValueOrDefault(PluralRules.Category(n, Locale.Code)) ?? forms.GetValueOrDefault("other");
        return text is null ? key : Fill(text, all);
    }

    /// <summary>A number in the UI language's style ("44.1", "44,1"), with at most <paramref name="maxFraction"/> decimals.</summary>
    public string Num(double n, int maxFraction = 1) =>
        n.ToString(maxFraction > 0 ? "#,##0." + new string('#', maxFraction) : "#,##0", numbers);

    public string Num(int n) => n.ToString("#,##0", numbers);

    /// <summary>List items joined the way the UI language does (", " / "、" / "، "), empty ones left out.</summary>
    /// <remarks>An array, not params IEnumerable: CsWinRT's AOT analyzers want a concrete type
    /// behind every collection the compiler makes, params included.</remarks>
    public string List(params string?[] items) =>
        string.Join(listSeparator, items.Where(i => !string.IsNullOrEmpty(i)));

    /// <summary>Sentences run together: with a space, except in Chinese and Japanese, which use none.</summary>
    public string Sentences(params string?[] items) =>
        string.Join(Locale.Code.StartsWith("zh", StringComparison.Ordinal) || Locale.Code == "ja" ? "" : " ", items.Where(i => !string.IsNullOrEmpty(i)));

    /// <summary>
    /// <paramref name="text"/> with each {name} that <paramref name="values"/> has replaced by its
    /// value (null: nothing). Braces around anything else are left as they are.
    /// </summary>
    private static string Fill(string text, ReadOnlySpan<(string Name, string? Value)> values)
    {
        if (values.IsEmpty || !text.Contains('{'))
        {
            return text;
        }
        var output = new StringBuilder(text.Length + 16);
        int at = 0;
        while (at < text.Length)
        {
            int open = text.IndexOf('{', at);
            if (open < 0)
            {
                break;
            }
            output.Append(text, at, open - at);
            int close = text.IndexOf('}', open + 1);
            string name = close > open + 1 ? text[(open + 1)..close] : "";
            if (name.Length > 0 && name.All(c => char.IsLetterOrDigit(c) || c == '_') && Find(values, name, out string? value))
            {
                output.Append(value);
                at = close + 1;
            }
            else
            {
                output.Append('{');
                at = open + 1;
            }
        }
        return output.Append(text, at, text.Length - at).ToString();
    }

    private static bool Find(ReadOnlySpan<(string Name, string? Value)> values, string name, out string? value)
    {
        foreach (var (n, v) in values)
        {
            if (n == name)
            {
                value = v;
                return true;
            }
        }
        value = null;
        return false;
    }
}
