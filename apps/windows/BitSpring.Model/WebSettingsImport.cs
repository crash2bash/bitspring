using System.Text.Json;
using System.Text.Json.Nodes;

namespace BitSpring.Model;

/// <summary>
/// The settings the Tauri app's web UI kept in its WebView2 profile's localStorage (origin
/// <c>http://tauri.localhost</c>), turned into <see cref="UiSettings"/> values, once, at the
/// first start of the native app that replaces it (the website's and the Store's build). As the
/// Mac and Android apps do it (WebSettingsImport.swift, WebSettingsImport.kt).
/// </summary>
/// <remarks>
/// The keys are the same on both sides. The web page stored each value as JSON text (its
/// <c>save()</c>), except <c>language</c>, which it stored as it is. A value of the wrong type is
/// skipped, as the web page's own loaders fell back to the default for it; it never stops the
/// rest. Not taken: <c>look</c> (the Windows app has one look), the single AutoEQ file
/// (<c>dsp.eqPath</c>) of the versions before presets (the web UI moved it into a preset long
/// ago; the core keeps presets itself).
/// </remarks>
public static class WebSettingsImport
{
    private enum Kind
    {
        Bool,
        Text,
        Number,
        TextList,
    }

    /// <summary>
    /// Every key taken over, with the type its value must have and, for a choice among names,
    /// the names it may be (as the Apple app's importer: a name the web UI never wrote is left out).
    /// </summary>
    private static readonly (string Key, Kind Kind, string[]? Allowed)[] Keys =
    [
        ("device", Kind.Text, null),
        ("exclusive", Kind.Bool, null),
        ("dopDevices", Kind.TextList, null),
        ("fades", Kind.Bool, null),
        ("crossfade", Kind.Number, null),
        ("shuffle", Kind.Bool, null),
        ("repeat", Kind.Text, ["off", "all", "one"]),
        ("screen", Kind.Text, ["player", "library", "queue", "streaming", "eq"]),
        ("lyrics", Kind.Bool, null),
        ("npFace", Kind.Text, ["cover", "signal"]),
        ("eqHintDismissed", Kind.TextList, null),
        ("lib.view", Kind.Text, Enum.GetValues<LibView>().Select(v => v.Name()).ToArray()),
        ("lib.albumSort", Kind.Text, Enum.GetValues<AlbumSort>().Select(v => v.Name()).ToArray()),
        ("lib.trackSort", Kind.Text, Enum.GetValues<TrackSort>().Select(v => v.Name()).ToArray()),
        ("lib.trackAsc", Kind.Bool, null),
        ("lib.folderSort", Kind.Text, FolderSorts.All.Select(v => v.Name()).ToArray()),
        ("net.sort", Kind.Text, FolderSorts.Network.Select(v => v.Name()).ToArray()),
        ("lib.hiResOnly", Kind.Bool, null),
        ("lib.favOnly", Kind.Bool, null),
        ("ratings", Kind.Bool, null),
        ("lyricsOnline", Kind.Bool, null),
        ("stream.service", Kind.Text, Streaming.Services.ToArray()),
        ("stream.tab", Kind.Text, Enum.GetValues<StreamTab>().Select(v => v.Name()).ToArray()),
    ];

    /// <summary><paramref name="local"/>: localStorage as it was (key → the stored text). The answer: the settings to start with.</summary>
    public static JsonObject Map(IReadOnlyDictionary<string, string> local)
    {
        var output = new JsonObject();
        foreach (var (key, kind, allowed) in Keys)
        {
            if (local.TryGetValue(key, out string? text) && Parse(text) is { } value && Checked(value, kind) is { } ok
                && (allowed is null || allowed.Contains(ok.GetValue<string>(), StringComparer.Ordinal)))
            {
                output[key] = ok;
            }
        }
        // Stored as typed, not as JSON (i18n.svelte.ts); "auto" is the same as none.
        if (local.TryGetValue("language", out string? language) && Language(language) is { } code)
        {
            output["language"] = code;
        }
        if (local.TryGetValue("dspByDevice", out string? byDevice) && DspByDevice(byDevice) is { } entries)
        {
            output["dspByDevice"] = entries;
        }
        Legacy(local, output);
        return output;
    }

    private static JsonNode? Parse(string text)
    {
        try
        {
            return JsonNode.Parse(text);
        }
        catch (JsonException)
        {
            return null;
        }
    }

    private static JsonNode? Checked(JsonNode value, Kind kind)
    {
        switch (kind)
        {
            case Kind.Bool:
                return value is JsonValue b && b.GetValueKind() is JsonValueKind.True or JsonValueKind.False ? value.DeepClone() : null;
            case Kind.Text:
                return value is JsonValue t && t.GetValueKind() == JsonValueKind.String ? value.DeepClone() : null;
            case Kind.Number:
                return value is JsonValue n && n.GetValueKind() == JsonValueKind.Number
                    && double.TryParse(n.ToJsonString(), System.Globalization.NumberStyles.Float, System.Globalization.CultureInfo.InvariantCulture, out double d)
                    && double.IsFinite(d) && d >= 0
                    ? value.DeepClone() : null;
            case Kind.TextList:
                // Anything but text in the list is left out, as the web's loaders do.
                return value is JsonArray items
                    ? new JsonArray([.. items.OfType<JsonValue>().Where(i => i.GetValueKind() == JsonValueKind.String).Select(i => i.DeepClone())])
                    : null;
            default:
                return null;
        }
    }

    private static string? Language(string raw)
    {
        // (An older save may have gone through JSON.stringify: take "\"de\"" as de.)
        string code = Parse(raw) is JsonValue v && v.GetValueKind() == JsonValueKind.String ? v.GetValue<string>() : raw;
        return UiLocale.All.Any(l => l.Code == code) ? code : null;
    }

    /// <summary>Each output's processing; an entry this app can't read is left out, not the lot.</summary>
    private static JsonObject? DspByDevice(string text)
    {
        if (Parse(text) is not JsonObject all)
        {
            return null;
        }
        var kept = new JsonObject();
        foreach (var (key, entry) in all)
        {
            if (Readable(entry))
            {
                kept[key] = entry!.DeepClone();
            }
        }
        return kept;
    }

    private static bool Readable(JsonNode? entry)
    {
        if (entry is not JsonObject)
        {
            return false;
        }
        try
        {
            return entry.Deserialize(ModelJson.Default.DspEntry) is not null;
        }
        catch (Exception e) when (e is JsonException or InvalidOperationException or NotSupportedException)
        {
            return false;
        }
    }

    /// <summary>
    /// <c>dsp</c>: the one set of processing settings of the versions before per-output processing,
    /// as +page.svelte took it over: only when there is no <c>dspByDevice</c> at all, only when it
    /// isn't the defaults, and only for the output picked then (on Windows an output's uid says
    /// which it is from one start to the next). With no output picked it is dropped, as the web
    /// UI would have once it saw the device list.
    /// </summary>
    private static void Legacy(IReadOnlyDictionary<string, string> local, JsonObject output)
    {
        if (local.ContainsKey("dspByDevice") || !local.TryGetValue("dsp", out string? text) || Parse(text) is not JsonObject dsp)
        {
            return;
        }
        var settingsJson = dsp.DeepClone().AsObject();
        settingsJson.Remove("eqPath");
        DspSettings? settings;
        try
        {
            settings = settingsJson.Deserialize(ModelJson.Default.DspSettings);
        }
        catch (Exception e) when (e is JsonException or InvalidOperationException or NotSupportedException)
        {
            return;
        }
        if (settings is null || settings == DspSettings.Defaults)
        {
            return;
        }
        string device = output["device"] is JsonValue d && d.GetValueKind() == JsonValueKind.String ? d.GetValue<string>() : "";
        if (device.Length == 0)
        {
            return;
        }
        var entry = new DspEntry { Name = device, Settings = settings };
        output["dspByDevice"] = new JsonObject { [device] = JsonSerializer.SerializeToNode(entry, ModelJson.Default.DspEntry) };
    }
}

/// <summary>What the old web UI's storage held, as the reader found it.</summary>
public sealed record WebStorage
{
    /// <summary>No old profile at all (a new install): nothing to take over, and nothing to try again.</summary>
    public static readonly WebStorage None = new() { Found = false };

    /// <summary>A profile was there (its localStorage read, maybe empty).</summary>
    public bool Found { get; init; } = true;

    /// <summary>localStorage of <c>http://tauri.localhost</c>: key → the stored text.</summary>
    public IReadOnlyDictionary<string, string> Values { get; init; } = new Dictionary<string, string>();
}

/// <summary>How the first start's import went.</summary>
public enum WebImportResult
{
    /// <summary>Settings were there already (the import ran on an earlier start, or this app has run): nothing done.</summary>
    NotNeeded,

    /// <summary>No old profile: the settings start empty (and the import is done).</summary>
    NothingThere,

    /// <summary>The old settings were taken over.</summary>
    Imported,

    /// <summary>The read failed for good this time (no WebView2 runtime, a profile it couldn't read): tried again at the next start, up to <see cref="WebImport.Tries"/> such starts.</summary>
    Failed,

    /// <summary>The read ran past the time-box (a slow machine, a WebView2 busy updating): tried again at the next start, not counted against <see cref="WebImport.Tries"/>.</summary>
    TimedOut,

    /// <summary>The read failed for the last time: the app goes on with its defaults, and asks no more.</summary>
    GaveUp,
}

/// <summary>
/// When the first start takes the web UI's settings over, and what a failed read leaves behind
/// (as Android's WebImportTries). Settings in <c>ui-settings.json</c> mean the import is done:
/// the Tauri app on Windows never wrote that file, so its being there says this app has run. A
/// failed read writes no settings and leaves <c>ui-settings.import-tries</c> beside them; while
/// that file is there the import is still owed, even if the app has written settings meanwhile
/// (it ran on its defaults then). Only a read that failed for good (the reader threw: no WebView2
/// runtime, a profile it can't open) counts in it; after <see cref="Tries"/> of those the app
/// gives up and goes on with what it has. A read that only ran past the time-box counts for
/// nothing and is tried again at every start for as long as the old profile's localStorage is
/// there (once it is gone there is nothing to take, and the import is done).
/// </summary>
public static class WebImport
{
    /// <summary>Beside ui-settings.json: how many starts have failed for good to read the old settings ("0": only timed out).</summary>
    public const string CounterFile = "ui-settings.import-tries";

    /// <summary>Starts that fail for good before the app stops asking.</summary>
    public const int Tries = 3;

    /// <summary>
    /// How long a start waits for the read: the WebView2 starting (its first start on a machine,
    /// or one busy updating itself, takes many seconds), the profile copied and read. The app
    /// says what it waits for meanwhile (App.xaml.cs).
    /// </summary>
    public static readonly TimeSpan TimeBox = TimeSpan.FromSeconds(25);

    /// <summary>Whether this start reads the old profile: no settings yet, or an import still owed.</summary>
    public static bool Needed(string dataFolder) =>
        !File.Exists(Path.Join(dataFolder, UiSettings.FileName)) || File.Exists(Path.Join(dataFolder, CounterFile));

    /// <summary>
    /// Takes the old settings over into <paramref name="dataFolder"/>'s ui-settings.json if this
    /// start should (<see cref="Needed"/>), reading them with <paramref name="read"/> within
    /// <paramref name="timeBox"/> (default <see cref="TimeBox"/>). Never throws: whatever goes
    /// wrong, the app starts.
    /// </summary>
    public static async Task<WebImportResult> RunAsync(string dataFolder, Func<CancellationToken, Task<WebStorage>> read, TimeSpan? timeBox = null)
    {
        try
        {
            if (!Needed(dataFolder))
            {
                return WebImportResult.NotNeeded;
            }
            WebStorage? storage = null;
            bool timedOut = false;
            using (var cancel = new CancellationTokenSource(timeBox ?? TimeBox))
            {
                try
                {
                    var reading = read(cancel.Token);
                    var first = await Task.WhenAny(reading, Task.Delay(Timeout.Infinite, cancel.Token)).ConfigureAwait(false);
                    if (first == reading)
                    {
                        storage = await reading.ConfigureAwait(false);
                    }
                    else
                    {
                        // (The read is left to end by itself; its answer is not waited for.)
                        timedOut = true;
                        _ = reading.ContinueWith(t => _ = t.Exception, TaskScheduler.Default);
                    }
                }
                catch (OperationCanceledException) when (cancel.IsCancellationRequested)
                {
                    // (The reader gave up as the time-box ran out.)
                    timedOut = true;
                }
                catch (Exception)
                {
                    storage = null;
                }
            }
            if (timedOut)
            {
                return Pending(dataFolder);
            }
            if (storage is null)
            {
                return Failure(dataFolder);
            }
            var imported = storage.Found ? WebSettingsImport.Map(storage.Values) : [];
            Write(dataFolder, Merge(Saved(dataFolder), imported));
            File.Delete(Path.Join(dataFolder, CounterFile));
            return storage.Found ? WebImportResult.Imported : WebImportResult.NothingThere;
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            return WebImportResult.Failed;
        }
    }

    /// <summary>A read ran past the time-box: the import stays owed (the counter there, its count as it was).</summary>
    private static WebImportResult Pending(string dataFolder)
    {
        string counter = Path.Join(dataFolder, CounterFile);
        if (!File.Exists(counter))
        {
            Directory.CreateDirectory(dataFolder);
            File.WriteAllText(counter, "0");
        }
        return WebImportResult.TimedOut;
    }

    /// <summary>A read failed for good: the try counted, or (the last) the settings written as they are and the counter gone.</summary>
    private static WebImportResult Failure(string dataFolder)
    {
        string counter = Path.Join(dataFolder, CounterFile);
        int before = File.Exists(counter) ? Count(SafeRead(counter)) : 0;
        if (AfterFailure(before) is int count)
        {
            Directory.CreateDirectory(dataFolder);
            File.WriteAllText(counter, count.ToString(System.Globalization.CultureInfo.InvariantCulture));
            return WebImportResult.Failed;
        }
        var saved = Saved(dataFolder);
        saved.Remove(UiSettings.TouchedKey);
        Write(dataFolder, saved);
        File.Delete(counter);
        return WebImportResult.GaveUp;
    }

    /// <summary>A read failed after <paramref name="failedBefore"/> earlier failures: the count to keep, or null when that was the last try.</summary>
    public static int? AfterFailure(int failedBefore)
    {
        int count = Math.Max(0, failedBefore) + 1;
        return count < Tries ? count : null;
    }

    /// <summary>The counter file's text as a count (unreadable counts as one failure: it was written after one).</summary>
    public static int Count(string? text) =>
        int.TryParse(text?.Trim(), System.Globalization.NumberStyles.None, System.Globalization.CultureInfo.InvariantCulture, out int n) ? n : 1;

    /// <summary>
    /// What the app saved while the import was owed, with the old settings over it (they are the
    /// user's own choices; the app ran on defaults), except those the listener changed meanwhile
    /// (<see cref="UiSettings.TouchedKey"/>: newer choices of theirs): a setting, or an output's
    /// own entry of a setting kept per output. The note of them goes: the import is done.
    /// </summary>
    public static JsonObject Merge(JsonObject saved, JsonObject imported)
    {
        var merged = saved.DeepClone().AsObject();
        var touched = merged[UiSettings.TouchedKey] as JsonObject;
        merged.Remove(UiSettings.TouchedKey);
        foreach (var (key, value) in imported)
        {
            switch (touched?[key])
            {
                case JsonValue:
                    break;
                case JsonArray entries when value is JsonObject old:
                    var mine = saved[key] as JsonObject;
                    var both = old.DeepClone().AsObject();
                    foreach (string entry in entries.OfType<JsonValue>().Select(e => e.TryGetValue(out string? s) ? s : null).OfType<string>())
                    {
                        if (mine?[entry] is { } kept)
                        {
                            both[entry] = kept.DeepClone();
                        }
                        else
                        {
                            both.Remove(entry);
                        }
                    }
                    merged[key] = both;
                    break;
                default:
                    merged[key] = value?.DeepClone();
                    break;
            }
        }
        return merged;
    }

    private static JsonObject Saved(string dataFolder)
    {
        string? text = SafeRead(Path.Join(dataFolder, UiSettings.FileName));
        try
        {
            return text is null ? [] : JsonNode.Parse(text) as JsonObject ?? [];
        }
        catch (JsonException)
        {
            return [];
        }
    }

    private static string? SafeRead(string file)
    {
        try
        {
            return File.Exists(file) ? File.ReadAllText(file) : null;
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            return null;
        }
    }

    private static void Write(string dataFolder, JsonObject values)
    {
        Directory.CreateDirectory(dataFolder);
        string file = Path.Join(dataFolder, UiSettings.FileName);
        // A whole new file, then a rename, as UiSettings writes it.
        string temporary = file + ".tmp";
        File.WriteAllText(temporary, values.ToJsonString());
        File.Move(temporary, file, overwrite: true);
    }
}
