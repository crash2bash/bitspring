using System.Text.Json;
using System.Text.Json.Nodes;
using System.Text.Json.Serialization.Metadata;

namespace BitSpring.Model;

/// <summary>
/// The UI's own settings, kept in one JSON object in <c>ui-settings.json</c> in the core's data
/// folder. The keys and values are those the web UI keeps in localStorage and the other apps in
/// the same file (<c>language</c>, <c>shuffle</c>, <c>repeat</c>, <c>device</c>,
/// <c>exclusive</c>, <c>dopDevices</c>, <c>fades</c>, <c>crossfade</c>, <c>dspByDevice</c>, ...),
/// so the apps read each other's file; keys this app doesn't know are kept as they were. Used on
/// the UI thread; a change is saved at once, off it, the saves one after another in the order
/// made.
/// </summary>
public sealed class UiSettings
{
    public const string FileName = "ui-settings.json";

    /// <summary>
    /// While the old web UI's settings are still to be taken over (<see cref="WebImport"/>: its
    /// read failed or ran out of time at this start), the settings the listener changed meanwhile:
    /// a key → <c>true</c>, or for a setting kept per output (<c>dspByDevice</c>) a key → the
    /// outputs whose entry changed. The import leaves those as they are, and takes this away.
    /// </summary>
    public const string TouchedKey = "import.touched";

    private readonly string? file;
    private readonly JsonObject values;
    /// <summary>The import is owed: changes are noted under <see cref="TouchedKey"/>.</summary>
    private readonly bool noteTouched;
    private Task saving = Task.CompletedTask;

    /// <summary>
    /// The settings in <paramref name="file"/> (none yet: empty). A file that can't be read as a
    /// JSON object (damaged, or written by a newer version before a downgrade) is moved aside
    /// first, to <c>&lt;name&gt;.bad-&lt;unix time&gt;</c>, as the core's stores do
    /// (crates/engine/src/store.rs) and Android: started on empty, the next save would otherwise
    /// overwrite every setting the listener had.
    /// </summary>
    public UiSettings(string file)
    {
        this.file = file;
        if (Read(file) is { } read)
        {
            values = read;
        }
        else
        {
            values = [];
            SetAside(file);
        }
        noteTouched = Path.GetDirectoryName(file) is { } folder && File.Exists(Path.Join(folder, WebImport.CounterFile));
    }

    /// <summary>Settings in memory only, starting from <paramref name="values"/> (design work, tests).</summary>
    public UiSettings(JsonObject values)
    {
        this.values = values;
    }

    /// <summary>The settings in the core's data folder (<see cref="Core.CoreFolders.Data"/>).</summary>
    public static UiSettings InFolder(string dataFolder) => new(Path.Join(dataFolder, FileName));

    /// <summary>The settings in the core's data folder, read but never written back (a development snapshot: what it opens for its picture is not kept).</summary>
    public static UiSettings ReadFromFolder(string dataFolder) => new(Read(Path.Join(dataFolder, FileName)) ?? []);

    public string String(string key, string fallback) =>
        values[key] is JsonValue v && v.TryGetValue(out string? s) ? s : fallback;

    public bool Bool(string key, bool fallback) =>
        values[key] is JsonValue v && v.GetValueKind() is JsonValueKind.True or JsonValueKind.False ? v.GetValue<bool>() : fallback;

    /// <summary>A number, however it is held (read from the file, or set as a whole number in memory).</summary>
    public double Double(string key, double fallback) =>
        values[key] is JsonValue v && v.GetValueKind() == JsonValueKind.Number
        && double.TryParse(v.ToJsonString(), System.Globalization.NumberStyles.Float, System.Globalization.CultureInfo.InvariantCulture, out double d) ? d : fallback;

    /// <summary>A list of strings (<c>dopDevices</c>); anything else in it is left out, as the web's loaders do.</summary>
    public IReadOnlyList<string> StringList(string key) =>
        values[key] is JsonArray items
            ? [.. items.OfType<JsonValue>().Where(i => i.GetValueKind() == JsonValueKind.String).Select(i => i.GetValue<string>())]
            : [];

    /// <summary>The value under <paramref name="key"/> read as <typeparamref name="T"/> (a structure the web UI keeps as JSON: <c>dspByDevice</c>), or null.</summary>
    public T? Decoded<T>(string key, JsonTypeInfo<T> type)
    {
        if (values[key] is not { } node)
        {
            return default;
        }
        try
        {
            return node.Deserialize(type);
        }
        catch (JsonException)
        {
            return default;
        }
    }

    /// <summary>The value under <paramref name="key"/> as it is kept, for a list read entry by entry (<c>net.pins</c>); null: none.</summary>
    public JsonNode? Raw(string key) => values[key]?.DeepClone();

    // (byUser false: a value the app set by itself, not the listener's choice: the output it fell
    // back to, a name brought up to date, a step the core took. The old settings' import may
    // still go over it.)

    public void Put(string key, string value, bool byUser = true) => Set(key, JsonValue.Create(value), byUser);

    public void Put(string key, bool value) => Set(key, JsonValue.Create(value), true);

    public void Put(string key, double value) => Set(key, JsonValue.Create(value), true);

    public void Put(string key, IEnumerable<string> value) => Set(key, new JsonArray([.. value.Select(v => (JsonNode)JsonValue.Create(v))]), true);

    /// <summary>Keeps <paramref name="value"/> under <paramref name="key"/> as the JSON it writes.</summary>
    public void Put<T>(string key, T value, JsonTypeInfo<T> type, bool byUser = true) => Set(key, JsonSerializer.SerializeToNode(value, type), byUser);

    /// <summary>Completes once every change made so far is on disk.</summary>
    public Task FlushAsync() => saving;

    private void Set(string key, JsonNode? value, bool byUser)
    {
        var before = values[key];
        if (JsonNode.DeepEquals(before, value) && values.ContainsKey(key))
        {
            return;
        }
        if (noteTouched && byUser)
        {
            Touched(key, before, value);
        }
        values[key] = value;
        if (file is null)
        {
            return;
        }
        // The snapshot is taken now, on the caller's thread; the write runs after the ones
        // before it, so the newest is the one on disk.
        string text = values.ToJsonString();
        string path = file;
        saving = saving.ContinueWith(_ => Write(path, text), CancellationToken.None, TaskContinuationOptions.None, TaskScheduler.Default);
    }

    /// <summary>Notes <paramref name="key"/> as the listener's (for a value kept per output, the outputs whose entry changed) under <see cref="TouchedKey"/>.</summary>
    private void Touched(string key, JsonNode? before, JsonNode? after)
    {
        if (values[TouchedKey] is not JsonObject touched)
        {
            touched = [];
            values[TouchedKey] = touched;
        }
        if (touched[key] is JsonValue)
        {
            return;
        }
        // (A setting kept per output that wasn't there yet: every entry in it is new.)
        if (after is JsonObject now && (before ?? new JsonObject()) is JsonObject old)
        {
            if (touched[key] is not JsonArray entries)
            {
                entries = [];
                touched[key] = entries;
            }
            var noted = entries.OfType<JsonValue>().Select(e => e.TryGetValue(out string? s) ? s : null).OfType<string>().ToHashSet(StringComparer.Ordinal);
            foreach (string entry in old.Select(p => p.Key).Union(now.Select(p => p.Key)))
            {
                if (!JsonNode.DeepEquals(old[entry], now[entry]) && noted.Add(entry))
                {
                    entries.Add((JsonNode)JsonValue.Create(entry));
                }
            }
            return;
        }
        touched[key] = true;
    }

    private static JsonObject? Read(string file)
    {
        try
        {
            return JsonNode.Parse(File.ReadAllText(file)) as JsonObject;
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or JsonException)
        {
            return null;
        }
    }

    /// <summary>An unreadable <paramref name="file"/> out of the way of the next save (none there: nothing to do).</summary>
    private static void SetAside(string file)
    {
        try
        {
            if (File.Exists(file))
            {
                File.Move(file, $"{file}.bad-{DateTimeOffset.UtcNow.ToUnixTimeSeconds()}");
            }
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            // (Can't be moved either: nothing more to be done for it.)
        }
    }

    private static void Write(string file, string text)
    {
        try
        {
            Directory.CreateDirectory(Path.GetDirectoryName(file)!);
            // A whole new file, then a rename: a crash mid-write leaves the old one whole.
            string temporary = file + ".tmp";
            File.WriteAllText(temporary, text);
            File.Move(temporary, file, overwrite: true);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            // Not saved this time; the next change writes everything again.
        }
    }
}
