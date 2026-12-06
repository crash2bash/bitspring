using System.Globalization;
using System.Text;

namespace BitSpring.Model;

// The headphone picker's search (HeadphonePicker.svelte; the Apple app's HeadphoneSearch.swift):
// the models of the built-in profiles and of AutoEQ's whole catalogue, each with its
// measurements, found by every word typed. Pure: the picker may run it off the UI thread (the
// catalogue has thousands of models).

/// <summary>One measurement of a model: from the catalogue (<see cref="Index"/>, as <c>eq_catalog</c> listed it), or built in (no index).</summary>
public sealed record HeadphoneMeasure(string Source, string? Rig = null, int? Index = null);

/// <summary>A model, with what the search compares and its measurements, the most careful first.</summary>
public sealed class HeadphoneModel
{
    public HeadphoneModel(string name, bool popular, IEnumerable<HeadphoneMeasure> measures)
    {
        Name = name;
        Key = string.Join(' ', HeadphoneIndex.Words(name));
        Compact = Key.Replace(" ", "", StringComparison.Ordinal);
        Popular = popular;
        // (A stable sort: equal ranks keep the catalogue's order.)
        Measures = [.. measures.OrderBy(HeadphoneIndex.Rank)];
    }

    public string Name { get; }

    /// <summary>Lower case, accents dropped, punctuation as spaces: "sennheiser hd 600".</summary>
    public string Key { get; }

    /// <summary>The same without spaces, so "hd600" finds "HD 600".</summary>
    public string Compact { get; }

    /// <summary>One of the built-in profiles' models (listed before anyone types).</summary>
    public bool Popular { get; }

    public IReadOnlyList<HeadphoneMeasure> Measures { get; }
}

public sealed class HeadphoneIndex
{
    /// <summary>At most this many matches are listed (the web's <c>LIMIT</c>).</summary>
    public const int Limit = 60;

    /// <summary>Whose measurements to suggest first: the most careful rigs, then the biggest databases.</summary>
    private static readonly string[] Prefer = ["oratory1990", "crinacle", "Rtings", "Innerfidelity", "Headphone.com Legacy", "HypetheSonics", "Super Review", "Kuulokenurkka"];

    public HeadphoneIndex(IReadOnlyList<HeadphoneModel> models)
    {
        Models = models;
    }

    /// <summary>The built-in profiles alone, until the catalogue is in.</summary>
    public HeadphoneIndex(IEnumerable<HeadphoneProfile> builtIn)
    {
        Models = [.. builtIn.Select(b => new HeadphoneModel(b.Name, true, [new HeadphoneMeasure(b.Source)]))];
    }

    /// <summary>The catalogue's models (each with every measurement of it); a built-in model the catalogue has dropped stays.</summary>
    public HeadphoneIndex(IReadOnlyList<HeadphoneProfile> builtIn, IReadOnlyList<CatalogEntry> catalog)
    {
        List<string> order = [];
        Dictionary<string, List<HeadphoneMeasure>> byName = [];
        for (int i = 0; i < catalog.Count; i++)
        {
            var e = catalog[i];
            if (!byName.TryGetValue(e.Name, out var list))
            {
                order.Add(e.Name);
                byName[e.Name] = list = [];
            }
            list.Add(new HeadphoneMeasure(e.Source, e.Rig, i));
        }
        var popular = builtIn.Select(b => b.Name).ToHashSet();
        foreach (var b in builtIn)
        {
            if (!byName.ContainsKey(b.Name))
            {
                order.Add(b.Name);
                byName[b.Name] = [new HeadphoneMeasure(b.Source)];
            }
        }
        Models = [.. order.Select(n => new HeadphoneModel(n, popular.Contains(n), byName[n]))];
    }

    public IReadOnlyList<HeadphoneModel> Models { get; }

    internal static int Rank(HeadphoneMeasure m)
    {
        int i = Array.IndexOf(Prefer, m.Source);
        return i < 0 ? Prefer.Length : i;
    }

    /// <summary>Lower case, accents dropped.</summary>
    public static string Fold(string s)
    {
        string d = s.ToLowerInvariant().Normalize(NormalizationForm.FormKD);
        var output = new StringBuilder(d.Length);
        foreach (char c in d)
        {
            if (c is < '̀' or > 'ͯ')
            {
                output.Append(c);
            }
        }
        return output.ToString();
    }

    private static bool IsWordChar(char c) => char.GetUnicodeCategory(c) switch
    {
        UnicodeCategory.UppercaseLetter or UnicodeCategory.LowercaseLetter or UnicodeCategory.TitlecaseLetter
            or UnicodeCategory.ModifierLetter or UnicodeCategory.OtherLetter
            or UnicodeCategory.DecimalDigitNumber or UnicodeCategory.LetterNumber or UnicodeCategory.OtherNumber => true,
        _ => false,
    };

    /// <summary>The words of <paramref name="s"/>, folded: letters and digits, anything else a gap.</summary>
    public static IReadOnlyList<string> Words(string s)
    {
        List<string> words = [];
        var word = new StringBuilder();
        foreach (char c in Fold(s))
        {
            if (IsWordChar(c))
            {
                word.Append(c);
            }
            else if (word.Length > 0)
            {
                words.Add(word.ToString());
                word.Clear();
            }
        }
        if (word.Length > 0)
        {
            words.Add(word.ToString());
        }
        return words;
    }

    private static int CompareNames(string a, string b) => string.Compare(a, b, CultureInfo.InvariantCulture, CompareOptions.None);

    /// <summary>The models matching <paramref name="query"/>, best first: every word typed must be in the name. With nothing typed, the popular ones by name.</summary>
    public IReadOnlyList<HeadphoneModel> Search(string query)
    {
        var q = Words(query);
        if (q.Count == 0)
        {
            var popular = Models.Where(m => m.Popular).ToList();
            popular.Sort((a, b) => CompareNames(a.Name, b.Name));
            return popular;
        }
        string joined = string.Concat(q);
        string first = q[0];
        List<(int Score, HeadphoneModel Model)> scored = [];
        foreach (var m in Models)
        {
            if (!q.All(w => m.Compact.Contains(w, StringComparison.Ordinal)))
            {
                continue;
            }
            // Starts with what was typed; a word starts with it; anywhere.
            int score = m.Compact.StartsWith(joined, StringComparison.Ordinal) ? 0 : (" " + m.Key).Contains(" " + first, StringComparison.Ordinal) ? 1 : 2;
            scored.Add((score * 2 + (m.Popular ? 0 : 1), m));
        }
        scored.Sort((a, b) =>
            a.Score != b.Score ? a.Score.CompareTo(b.Score)
            : a.Model.Name.Length != b.Model.Name.Length ? a.Model.Name.Length.CompareTo(b.Model.Name.Length)
            : CompareNames(a.Model.Name, b.Model.Name));
        return [.. scored.Select(s => s.Model)];
    }

    /// <summary><paramref name="name"/> in pieces, the parts matching a word of <paramref name="query"/> marked: "hd600" marks "HD 600".</summary>
    public static IReadOnlyList<(string Text, bool Hit)> Pieces(string name, string query)
    {
        var q = Words(query);
        if (q.Count == 0 || name.Length == 0)
        {
            return [(name, false)];
        }
        // Letters and digits only, each remembering where it is in the name.
        var compact = new StringBuilder();
        List<int> at = [];
        for (int i = 0; i < name.Length; i++)
        {
            foreach (char c in Fold(name[i].ToString()))
            {
                if (IsWordChar(c))
                {
                    compact.Append(c);
                    at.Add(i);
                }
            }
        }
        string all = compact.ToString();
        var hit = new bool[name.Length];
        foreach (string w in q)
        {
            int i = all.IndexOf(w, StringComparison.Ordinal);
            while (i >= 0)
            {
                for (int k = i; k < i + w.Length; k++)
                {
                    hit[at[k]] = true;
                }
                i = all.IndexOf(w, i + w.Length, StringComparison.Ordinal);
            }
        }
        // The spaces inside a marked run belong to it.
        for (int i = 1; i < name.Length - 1; i++)
        {
            if (!hit[i] && hit[i - 1] && hit[i + 1])
            {
                hit[i] = true;
            }
        }
        List<(string, bool)> output = [];
        var run = new StringBuilder();
        for (int i = 0; i < name.Length; i++)
        {
            if (i > 0 && hit[i] != hit[i - 1])
            {
                output.Add((run.ToString(), hit[i - 1]));
                run.Clear();
            }
            run.Append(name[i]);
        }
        output.Add((run.ToString(), hit[^1]));
        return output;
    }
}
