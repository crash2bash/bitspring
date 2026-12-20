using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace BitSpring.Model;

/// <summary>
/// All of the listener's settings as one file they keep where they like, and back (Android's
/// SettingsBackup.kt, rule for rule, in the same format: a backup made by one app is read by the
/// others).
/// </summary>
/// <remarks>
/// What it holds: the app's settings (<c>ui-settings.json</c>: the look, the language, the
/// processing of each output...), the EQ presets (<c>eq.json</c>), the playlists
/// (<c>playlists.json</c>) and the library's folders, added and skipped (from <c>library.json</c>,
/// without its index of the tracks: the library scans them again). Never the passwords and
/// sign-ins, nor what the app only measured or found (loudness, quality, the network's servers):
/// those are made again. All of them are in the core's data folder.
///
/// Restoring goes through the next start: <see cref="Stage"/> leaves the file beside the
/// settings, the app starts again, and <see cref="ApplyStaged"/> puts it in place before the core
/// or the UI read anything, so nothing still running can write its old settings over it.
/// </remarks>
public static partial class SettingsBackup
{
    public const string FormatName = "bitspring-settings";
    public const int Version = 1;

    /// <summary>Bigger than a backup is let be: the same bound on saving it and on reading it back.</summary>
    public const long MaxBytes = 16L << 20;

    /// <summary>Waits beside the settings for the next start (<see cref="ApplyStaged"/>).</summary>
    public const string Staged = "settings-restore.json";

    /// <summary>
    /// Beside the library's index: the backup's folder lists, for the core's next load to take in
    /// place of its own (library.rs <c>Restore</c>), the index of tracks left as it is.
    /// </summary>
    public const string LibraryRestore = "library-restore.json";

    private const string LibraryFile = "library.json";

    /// <summary>The files of a backup that the core reads itself, checked by its own readers too (<c>store_reads</c>: <see cref="SettingsStore"/>).</summary>
    public static readonly IReadOnlySet<string> CoreStores = new HashSet<string>(StringComparer.Ordinal) { "eq.json", "playlists.json" };

    /// <summary>
    /// The files a backup holds whole, by name, with what their readers need of them: a part that
    /// doesn't fit would be set aside by the core, after the good file it replaced. On Windows
    /// they are all in the data folder itself (Android keeps the UI's in its <c>files</c> folder).
    /// </summary>
    private static readonly (string Name, Func<JsonNode, bool> Fits)[] Files =
    [
        (UiSettings.FileName, e => e is JsonObject),
        // EqFile: its presets, each with an id and a name.
        ("eq.json", e => e is JsonObject o && (o["presets"] ?? new JsonArray()) is JsonArray presets
            && presets.All(p => Has(p, "id", IsString) && Has(p, "name", IsString))),
        // Playlists: a list of them, each with an id, a name, when made and changed, its entries.
        // (The whole is checked by the core's own reader too.)
        ("playlists.json", e => e is JsonArray lists
            && lists.All(p => Has(p, "id", IsString) && Has(p, "name", IsString) && Has(p, "created", IsWhole) && Has(p, "updated", IsWhole) && Has(p, "entries", n => n is JsonArray))),
    ];

    private static bool Has(JsonNode? o, string key, Func<JsonNode, bool> kind) => o is JsonObject obj && obj[key] is { } v && kind(v);

    private static bool IsString(JsonNode n) => n is JsonValue v && v.GetValueKind() == JsonValueKind.String;

    private static bool IsWhole(JsonNode n) => n is JsonValue v && v.GetValueKind() == JsonValueKind.Number && long.TryParse(v.ToJsonString(), out _);

    /// <summary>
    /// What a backup file holds, read: <see cref="Files"/> by name (null: there was none, so none
    /// after a restore either), and the library's <see cref="Folders"/> and <see cref="Skipped"/>
    /// (null folders: the backup has none that apply here).
    /// </summary>
    public sealed record Backup(string App, IReadOnlyDictionary<string, JsonNode?> Files, IReadOnlyList<string>? Folders, IReadOnlyList<string> Skipped)
    {
        /// <summary>Nothing in it (a file of this format with no settings).</summary>
        public bool IsEmpty => Files.Values.All(f => f is null) && Folders is null;
    }

    /// <summary>
    /// The backup of what is in <paramref name="dataDir"/> (the core's data folder) now, by
    /// <paramref name="version"/> of the app. Throws (an <see cref="IOException"/>) when a file
    /// that is there can't be read, or the whole is too big to read back: a backup that leaves
    /// something out mustn't be taken for a whole one.
    /// </summary>
    public static string Pack(string dataDir, string version)
    {
        // (Before any is read: a store far too big mustn't be held whole to find that out.)
        if (Files.Sum(f => SizeOf(Path.Join(dataDir, f.Name))) > MaxBytes)
        {
            throw new IOException("the settings are too big for one file");
        }
        var files = new JsonObject();
        foreach (var (name, fits) in Files)
        {
            var e = ReadJson(Path.Join(dataDir, name));
            if (e is not null && !fits(e))
            {
                throw new IOException($"{name} is not what it should be");
            }
            files[name] = e;
        }
        var library = ReadLists(Path.Join(dataDir, LibraryFile));
        var o = new JsonObject
        {
            ["format"] = FormatName,
            ["version"] = Version,
            ["app"] = version,
            ["files"] = files,
            ["library"] = new JsonObject
            {
                ["folders"] = Strings(library?.Folders ?? []),
                ["skipped"] = Strings(library?.Skipped ?? []),
            },
        };
        string text = o.ToJsonString();
        if (Encoding.UTF8.GetByteCount(text) > MaxBytes)
        {
            throw new IOException("the settings are too big for one file");
        }
        return text;
    }

    /// <summary>
    /// <paramref name="text"/> as a backup; null when it is not one (another file picked, a newer
    /// format, or a part of it not what it should be: nothing of such a file is put in place).
    /// </summary>
    /// <remarks>
    /// A backup can come from anyone, and a network path in it would have Windows connect to that
    /// computer by itself, handing it the user's sign-in (NTLM): so a network share
    /// (<c>\\host\share</c>) is taken only on a computer this PC's library already has folders on
    /// (<paramref name="knownHosts"/>, <see cref="KnownHosts"/>), and the system's device paths
    /// (<c>\\?\</c>, <c>\\.\</c>) never. That holds for the library's folders and for every path
    /// in the app's settings (<see cref="ScrubPaths"/>).
    /// </remarks>
    public static Backup? Read(string text, IReadOnlySet<string>? knownHosts = null)
    {
        var hosts = knownHosts ?? NoHosts;
        JsonObject? o;
        try
        {
            o = JsonNode.Parse(text) as JsonObject;
        }
        catch (JsonException)
        {
            return null;
        }
        if (o is null || !(o["format"] is JsonValue f && f.GetValueKind() == JsonValueKind.String && f.GetValue<string>() == FormatName))
        {
            return null;
        }
        if (o["version"] is not JsonValue v || !int.TryParse(v.ToJsonString(), out int version) || version > Version)
        {
            return null;
        }
        var files = new Dictionary<string, JsonNode?>(StringComparer.Ordinal);
        if (o["files"] is JsonObject given)
        {
            // (Files it doesn't know are left out: a newer app's, or put in by hand.)
            foreach (var (name, e) in given)
            {
                if (Array.FindIndex(Files, x => x.Name == name) is int at and >= 0)
                {
                    if (e is null)
                    {
                        files[name] = null;
                    }
                    else if (Files[at].Fits(e))
                    {
                        files[name] = name == UiSettings.FileName ? ScrubPaths(e, hosts) : e;
                    }
                    else
                    {
                        return null;
                    }
                }
            }
        }
        IReadOnlyList<string>? folders = null;
        IReadOnlyList<string> skipped = [];
        if (o["library"] is { } lib)
        {
            if (lib is not JsonObject library || StringsOf(library["folders"]) is not { } all || StringsOf(library["skipped"] ?? new JsonArray()) is not { } skip)
            {
                return null;
            }
            // Only this computer's folders: a Mac's, a phone's or a hand-edited "C:\..\.." would
            // be looked for at every start. A backup whose folders are all another computer's
            // leaves the library's as they are, rather than emptying them.
            // A share on a computer the library doesn't know is left out too (see above).
            var here = all.Where(f => IsWindowsFolder(f) && IsLocalOrKnown(f, hosts)).ToList();
            folders = all.Count > 0 && here.Count == 0 ? null : here;
            skipped = [.. skip.Where(f => IsWindowsFolder(f) && IsLocalOrKnown(f, hosts))];
        }
        return new Backup(o["app"] is JsonValue a && a.GetValueKind() == JsonValueKind.String ? a.GetValue<string>() : "", files, folders, skipped);
    }

    /// <summary>
    /// The text of the backup file at <paramref name="input"/>, read only up to
    /// <see cref="MaxBytes"/> (one bigger is refused before it is held whole).
    /// </summary>
    public static async Task<string> ReadTextAsync(Stream input, CancellationToken cancel = default)
    {
        using var held = new MemoryStream();
        byte[] buffer = new byte[64 << 10];
        int n;
        while ((n = await input.ReadAsync(buffer, cancel).ConfigureAwait(false)) > 0)
        {
            held.Write(buffer, 0, n);
            if (held.Length > MaxBytes)
            {
                throw new IOException("the file is too big for a settings backup");
            }
        }
        return Encoding.UTF8.GetString(held.GetBuffer(), 0, (int)held.Length);
    }

    /// <summary>
    /// Writes a saved backup to <paramref name="path"/> (the save dialog's file) whole or not at
    /// all: to a file beside it first, which then takes its place. A write that fails (a full
    /// disk, a drive pulled out) leaves the backup that was there before as it was.
    /// </summary>
    public static async Task WriteFileAsync(string path, string text, CancellationToken cancel = default)
    {
        string dir = Path.GetDirectoryName(Path.GetFullPath(path)) ?? ".";
        string tmp = Path.Join(dir, $".{Path.GetFileName(path)}.{Guid.NewGuid():N}.saving");
        try
        {
            await File.WriteAllTextAsync(tmp, text, cancel).ConfigureAwait(false);
            File.Move(tmp, path, overwrite: true);
        }
        catch
        {
            Quietly(() => File.Delete(tmp));
            throw;
        }
    }

    /// <summary>Leaves <paramref name="text"/> (a backup <see cref="Read"/> took) in <paramref name="dataDir"/> for the next start to put in place.</summary>
    public static void Stage(string dataDir, string text)
    {
        Directory.CreateDirectory(dataDir);
        string file = Path.Join(dataDir, Staged);
        string tmp = file + ".restore-tmp";
        File.WriteAllText(tmp, text);
        File.Move(tmp, file, overwrite: true);
    }

    /// <summary>A restore is staged in <paramref name="dataDir"/> (the next start puts it in place).</summary>
    public static bool IsStaged(string dataDir) => File.Exists(Path.Join(dataDir, Staged));

    /// <summary>
    /// At start, before anything reads the settings: the backup <see cref="Stage"/> left, put in
    /// place (a file it had none of goes). The library's folder lists wait for the core
    /// (<see cref="LibraryRestore"/>). All of it or none: every file is written beside its place
    /// first, and only when all are there do they take their places (a full disk leaves the
    /// settings as they were, not half restored). The staged file goes either way: one that can't
    /// be read or put in place is let go, not tried again over what the listener changes after.
    /// True when settings were restored; throws (an <see cref="IOException"/>) when they couldn't be.
    /// </summary>
    public static bool ApplyStaged(string dataDir)
    {
        string staged = Path.Join(dataDir, Staged);
        if (!File.Exists(staged))
        {
            return false;
        }
        try
        {
            Backup? backup;
            try
            {
                backup = Read(File.ReadAllText(staged), KnownHosts(dataDir));
            }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException)
            {
                backup = null;
            }
            if (backup is null)
            {
                return false;
            }
            // Each file's place and what goes there (null: it goes).
            var writes = new List<(string File, string? Text)>();
            foreach (var (name, value) in backup.Files)
            {
                if (name == UiSettings.FileName)
                {
                    // The app's settings are never taken away, only replaced ("{}" for a backup
                    // that had none): with no file, a website or Store build's next start would
                    // take it for its first and bring the old web UI's settings back over the
                    // restored ones. For the same reason an import still owed (its marker) is
                    // done with, in the same all-or-nothing step, and so is what it noted.
                    var restored = value?.DeepClone() as JsonObject ?? [];
                    restored.Remove(UiSettings.TouchedKey);
                    writes.Add((Path.Join(dataDir, name), restored.ToJsonString()));
                    writes.Add((Path.Join(dataDir, WebImport.CounterFile), null));
                    continue;
                }
                writes.Add((Path.Join(dataDir, name), value?.ToJsonString()));
            }
            if (backup.Folders is { } folders)
            {
                var lists = new JsonObject { ["folders"] = Strings(folders), ["skipped"] = Strings(backup.Skipped) };
                writes.Add((Path.Join(dataDir, LibraryRestore), lists.ToJsonString()));
            }
            PutInPlace(writes);
            return true;
        }
        finally
        {
            try
            {
                File.Delete(staged);
            }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException)
            {
                // (Left: tried again at the next start, as Android's would be.)
            }
        }
    }

    /// <summary>
    /// The new files written beside their places; then each file there now moved aside (kept
    /// until the end), then the new ones put in place. Anything failing on the way puts back what
    /// was there.
    /// </summary>
    private static void PutInPlace(IReadOnlyList<(string File, string? Text)> writes)
    {
        var ready = new List<(string Tmp, string File)>();
        var aside = new List<(string Old, string File)>();
        var placed = new List<string>();
        try
        {
            foreach (var (file, text) in writes)
            {
                if (text is null)
                {
                    continue;
                }
                Directory.CreateDirectory(Path.GetDirectoryName(file)!);
                string tmp = file + ".restore-tmp";
                ready.Add((tmp, file));
                File.WriteAllText(tmp, text);
            }
            foreach (var (file, _) in writes)
            {
                if (!File.Exists(file))
                {
                    continue;
                }
                string old = file + ".restore-old";
                File.Delete(old);
                File.Move(file, old);
                aside.Add((old, file));
            }
            foreach (var (tmp, file) in ready)
            {
                File.Move(tmp, file);
                placed.Add(file);
            }
        }
        catch (Exception e)
        {
            foreach (var (tmp, _) in ready)
            {
                Quietly(() => File.Delete(tmp));
            }
            foreach (string file in placed)
            {
                Quietly(() => File.Delete(file));
            }
            foreach (var (old, file) in aside)
            {
                Quietly(() => File.Move(old, file));
            }
            throw e as IOException ?? new IOException(e.Message, e);
        }
        foreach (var (old, _) in aside)
        {
            Quietly(() => File.Delete(old));
        }
    }

    private static void Quietly(Action undo)
    {
        try
        {
            undo();
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            // (What can be put back is: the rest stays as the failure left it.)
        }
    }

    /// <summary>
    /// A folder on this computer, as the library keeps one: a drive's (<c>D:\Music</c>) or a
    /// network share's (<c>\\nas\music</c>), with no step up (<c>..</c>) in it. A Mac's or a
    /// phone's folder (<c>/Users/…</c>, <c>/storage/…</c>) isn't one.
    /// </summary>
    public static bool IsWindowsFolder(string path)
    {
        if (path.Split('\\', '/').Any(part => part == ".."))
        {
            return false;
        }
        if (path.Length >= 3 && char.IsAsciiLetter(path[0]) && path[1] == ':' && path[2] is '\\' or '/')
        {
            return true;
        }
        // (Not the system's own device paths, \\?\ and \\.\.)
        if (path.StartsWith(@"\\", StringComparison.Ordinal) && path.Length > 2 && path[2] is not ('?' or '.'))
        {
            string[] parts = path[2..].Split('\\', '/');
            return parts.Length >= 2 && parts[0].Length > 0 && parts[1].Length > 0;
        }
        return false;
    }

    private static readonly IReadOnlySet<string> NoHosts = new HashSet<string>();

    /// <summary>
    /// The computers this PC's library has folders on now (its index's folders and skipped
    /// folders that are network shares, <c>\\host\share</c>): those a backup's network paths may
    /// name (<see cref="Read"/>). None when there is no index, or it can't be read.
    /// </summary>
    public static IReadOnlySet<string> KnownHosts(string dataDir)
    {
        LibraryLists? lists;
        try
        {
            lists = ReadLists(Path.Join(dataDir, LibraryFile));
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            lists = null;
        }
        var hosts = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        foreach (string folder in (lists?.Folders ?? []).Concat(lists?.Skipped ?? []))
        {
            if (IsWindowsFolder(folder) && ShareHost(folder) is { } host)
            {
                hosts.Add(host);
            }
        }
        return hosts;
    }

    /// <summary>
    /// The computer a network path names (<c>\\host\…</c> or <c>//host/…</c>), else null; the
    /// system's device paths (<c>\\?\</c>, <c>\\.\</c>) name none, and a <c>file://host/…</c>
    /// URL names its host.
    /// </summary>
    private static string? ShareHost(string path)
    {
        string rest;
        if (path.Length >= 2 && path[0] is '\\' or '/' && path[1] is '\\' or '/')
        {
            rest = path[2..];
        }
        else if (path.StartsWith("file:", StringComparison.OrdinalIgnoreCase))
        {
            rest = path[5..].TrimStart('/', '\\');
        }
        else
        {
            return null;
        }
        string host = rest.Split('\\', '/')[0];
        return host.Length == 0 || host is "?" or "." ? null : host;
    }

    /// <summary>
    /// A path that reaches past this computer, or into the system's devices: a network share
    /// (<c>\\host\…</c>, <c>//host/…</c>), a device path (<c>\\?\…</c>, <c>\\.\…</c>) or a
    /// <c>file:</c> URL that isn't a drive's (<c>file:///D:/…</c>). Also the NT form
    /// <c>\??\UNC\host\…</c>, which .NET hands the system as it is: any start of two slashes, or
    /// a slash and a <c>?</c>, whatever spaces come before it.
    /// </summary>
    private static bool IsRemoteOrDevice(string path)
    {
        string p = path.TrimStart();
        if (p.Length >= 2 && p[0] is '\\' or '/' && p[1] is '\\' or '/' or '?')
        {
            return true;
        }
        // (file:////host/share is a share too: only a drive's URL stays.)
        return p.StartsWith("file:", StringComparison.OrdinalIgnoreCase) && !DriveUrl().IsMatch(p);
    }

    [System.Text.RegularExpressions.GeneratedRegex(@"^file:///[A-Za-z]:[\\/]", System.Text.RegularExpressions.RegexOptions.IgnoreCase)]
    private static partial System.Text.RegularExpressions.Regex DriveUrl();

    /// <summary>A path on this computer, or a share on a computer the library knows already (<paramref name="hosts"/>).</summary>
    private static bool IsLocalOrKnown(string path, IReadOnlySet<string> hosts) =>
        !IsRemoteOrDevice(path) || (ShareHost(path) is { } host && hosts.Contains(host));

    /// <summary>
    /// The app's settings (<c>ui-settings.json</c>) without the paths that reach past this
    /// computer (<see cref="IsLocalOrKnown"/>): each such value is left out, and the listener
    /// picks that file or folder again. The paths the settings hold now: each output's
    /// convolution file (<c>dspByDevice.&lt;output&gt;.settings.convolution</c>), the folder open in
    /// the Folders section (<c>lib.folder</c>), where the queue was started
    /// (<c>playedFrom</c>, "folder	&lt;path&gt;") and the track a folder ended the queue with
    /// (<c>folderPlayOnTail</c>). Every string in the file is looked at, not
    /// these keys only (a newer app's or another platform's may hold others), each part between
    /// tabs on its own.
    /// </summary>
    public static JsonNode ScrubPaths(JsonNode settings, IReadOnlySet<string> hosts)
    {
        Scrub(settings);
        return settings;

        bool Allowed(JsonNode? n) =>
            n is not JsonValue v || v.GetValueKind() != JsonValueKind.String
            || v.GetValue<string>().Split('\t').All(part => IsLocalOrKnown(part, hosts));

        void Scrub(JsonNode? n)
        {
            if (n is JsonObject o)
            {
                foreach (string key in o.Select(p => p.Key).ToList())
                {
                    if (!Allowed(o[key]))
                    {
                        o.Remove(key);
                    }
                    else
                    {
                        Scrub(o[key]);
                    }
                }
            }
            else if (n is JsonArray a)
            {
                for (int i = a.Count - 1; i >= 0; i--)
                {
                    if (!Allowed(a[i]))
                    {
                        a.RemoveAt(i);
                    }
                    else
                    {
                        Scrub(a[i]);
                    }
                }
            }
        }
    }

    /// <summary>The index's folder lists; null when there is no index. Read as a stream: the tracks of a large library are never held. Throws when it is there and can't be read.</summary>
    private static LibraryLists? ReadLists(string file)
    {
        if (!File.Exists(file))
        {
            return null;
        }
        try
        {
            using var stream = File.OpenRead(file);
            return JsonSerializer.Deserialize(stream, ModelJson.Default.LibraryLists) ?? new LibraryLists();
        }
        catch (JsonException e)
        {
            throw new IOException($"{Path.GetFileName(file)} can't be read: {e.Message}", e);
        }
    }

    /// <summary>A file's JSON; null when there is no such file. Throws when it is there and can't be read.</summary>
    private static JsonNode? ReadJson(string file)
    {
        if (!File.Exists(file))
        {
            return null;
        }
        string text = File.ReadAllText(file);
        try
        {
            // ("null" written by hand is no settings: as if there were none.)
            return JsonNode.Parse(text);
        }
        catch (JsonException e)
        {
            throw new IOException($"{Path.GetFileName(file)} can't be read: {e.Message}", e);
        }
    }

    private static long SizeOf(string file) => File.Exists(file) ? new FileInfo(file).Length : 0;

    private static JsonArray Strings(IEnumerable<string> values) => [.. values.Select(v => (JsonNode)JsonValue.Create(v))];

    /// <summary>A list of strings; null when <paramref name="e"/> is anything else.</summary>
    private static List<string>? StringsOf(JsonNode? e)
    {
        if (e is not JsonArray items)
        {
            return null;
        }
        var list = new List<string>();
        foreach (var item in items)
        {
            if (item is not JsonValue v || v.GetValueKind() != JsonValueKind.String)
            {
                return null;
            }
            list.Add(v.GetValue<string>());
        }
        return list;
    }
}

/// <summary>Of the library's index (<c>library.json</c>), only its folder lists: the tracks are skipped as they are read.</summary>
public sealed record LibraryLists
{
    public List<string> Folders { get; init; } = [];
    public List<string> Skipped { get; init; } = [];
}
