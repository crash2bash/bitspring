using System.Buffers;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using System.Text.Json.Serialization.Metadata;
using BitSpring.Core;

namespace BitSpring.Model;

/// <summary>
/// The commands the player and the title bar use, typed. Command and argument names are those of
/// the web UI (api.ts's <c>api</c> object and the Rust commands behind it), as the Apple app's
/// PlayerApi.swift has them. Every call completes off the UI thread (the backend's own threads).
/// A failure is a <see cref="CoreException"/>, an answer that doesn't read as its type included.
/// </summary>
public sealed class PlayerApi(IBackend backend)
{
    private static readonly ModelJson Json = ModelJson.Default;

    public IBackend Backend { get; } = backend;

    /// <summary>The core's events (<see cref="IBackend.Subscribe"/>).</summary>
    public IDisposable Subscribe(Action<CoreEvent> onEvent) => Backend.Subscribe(onEvent);

    public Task<Status> StatusAsync() => Need("status", null, Json.Status);

    public Task<NowPlaying?> NowPlayingAsync() => Ask("now_playing", null, Json.NowPlaying);

    /// <summary><paramref name="search"/>: also look for network players (they answer a few seconds later).</summary>
    public Task<List<Device>> ListDevicesAsync(bool search = false) =>
        Need("list_devices", Args(w => w.WriteBoolean("search", search)), Json.ListDevice);

    /// <summary>The system's languages, as BCP 47 tags, the preferred first.</summary>
    public Task<List<string>> SystemLocalesAsync() => Need("system_locales", null, Json.ListString);

    /// <summary>The loudest peak per channel (dBFS) since the last call.</summary>
    public Task<List<double>> MeterAsync() => Need("meter", null, Json.ListDouble);

    /// <summary>
    /// Dropped or opened files and folders as the audio files to queue, in order: folders walked
    /// (sorted by path, so an album lands in track order), anything that isn't audio left out,
    /// an album ripped to one file with a CUE sheet as its tracks.
    /// </summary>
    public Task<List<ExpandedFile>> ExpandPathsAsync(IReadOnlyList<string> paths) =>
        Need("expand_paths", Args(w => WriteStrings(w, "paths", paths)), Json.ListExpandedFile);

    /// <summary>The queue as the UI has it, and the entry playing: the core goes on from it by itself.</summary>
    public Task SetQueueAsync(IReadOnlyList<string> paths, int? index, long rev) =>
        Run("set_queue", Args(w =>
        {
            WriteStrings(w, "paths", paths);
            WriteNumber(w, "index", index);
            w.WriteNumber("rev", rev);
        }));

    /// <summary>
    /// Plays entry <paramref name="index"/> of the queue (its file <paramref name="path"/>) on
    /// output <paramref name="deviceUid"/>, from <paramref name="startAt"/> seconds, held there
    /// when <paramref name="paused"/>; <paramref name="dop"/>: DSD goes to the output as DoP.
    /// </summary>
    public Task<NowPlaying> PlayFileAsync(string path, string deviceUid, bool exclusive, double startAt = 0, bool dop = false, int? index = null, bool paused = false) =>
        Need("play_file", Args(w =>
        {
            w.WriteString("path", path);
            w.WriteString("deviceUid", deviceUid);
            w.WriteBoolean("exclusive", exclusive);
            w.WriteNumber("startAt", startAt);
            w.WriteBoolean("dop", dop);
            WriteNumber(w, "index", index);
            w.WriteBoolean("paused", paused);
        }), Json.NowPlaying);

    /// <summary>Fade over a few ms at pause, seek, stop and a change of track (applies at once).</summary>
    public Task SetFadesAsync(bool on) => Run("set_fades", Args(w => w.WriteBoolean("on", on)));

    /// <summary>Crossfades between tracks of different albums, <paramref name="secs"/> long; 0 = off.</summary>
    public Task SetCrossfadeAsync(double secs) => Run("set_crossfade", Args(w => w.WriteNumber("secs", secs)));

    public Task SetPausedAsync(bool paused) => Run("set_paused", Args(w => w.WriteBoolean("paused", paused)));

    public Task SeekAsync(double seconds) => Run("seek", Args(w => w.WriteNumber("seconds", seconds)));

    public Task StopAsync() => Run("stop", null);

    /// <summary>How shuffle and repeat stand: the core goes by them when a track ends.</summary>
    public Task SetPlayModesAsync(bool shuffle, RepeatMode repeat) =>
        Run("set_play_modes", Args(w =>
        {
            w.WriteBoolean("shuffle", shuffle);
            w.WriteString("repeat", repeat.Name());
        }));

    /// <summary>
    /// The processing of output <paramref name="deviceUid"/>: kept for it, and what plays there
    /// continues in place with it (only if it plays there).
    /// </summary>
    public Task<DspResult> SetDspAsync(string deviceUid, DspSettings settings, bool? dop = null)
    {
        // The settings' own keys, with the output's beside them (api.ts spreads them so).
        var args = JsonSerializer.SerializeToNode(settings, Json.DspSettings)!.AsObject();
        args["deviceUid"] = deviceUid;
        if (dop is bool d)
        {
            args["dop"] = d;
        }
        return Need("set_dsp", args.ToJsonString(), Json.DspResult);
    }

    /// <summary>The EQ state: which preset plays on which output.</summary>
    public Task<EqState> EqStateAsync() => Need("eq_state", null, Json.EqState);

    public Task<Marks> MarksAsync() => Need("marks", null, Json.Marks);

    /// <summary>The heart on <paramref name="path"/>. Answers with the marks' new <c>rev</c>.</summary>
    public Task<long> MarkFavoriteAsync(string path, bool on) =>
        Ask("mark_favorite", Args(w =>
        {
            w.WriteString("path", path);
            w.WriteBoolean("on", on);
        }), Json.Int64);

    /// <summary>
    /// The track's lyrics: an .lrc beside it, else its tags, else (with <paramref name="online"/>)
    /// LRCLIB's for its title, artist, album and length. Null: none.
    /// </summary>
    public Task<Lyrics?> LyricsAsync(string path, string title, string? artist, string? album, double? duration, bool online) =>
        Ask("lyrics", Args(w =>
        {
            w.WriteString("path", path);
            w.WriteString("title", title);
            WriteString(w, "artist", artist);
            WriteString(w, "album", album);
            WriteNumber(w, "duration", duration);
            w.WriteBoolean("online", online);
        }), Json.Lyrics);

    /// <summary>The heart on an album (by its library id). Answers with the marks' new <c>rev</c>.</summary>
    public Task<long> MarkAlbumAsync(string id, bool on) =>
        Ask("mark_album", Args(w =>
        {
            w.WriteString("id", id);
            w.WriteBoolean("on", on);
        }), Json.Int64);

    // MARK: The library

    /// <summary>The library's folders, the scan's progress and the counts.</summary>
    public Task<LibraryStatus> LibraryStatusAsync() => Need("library_status", null, Json.LibraryStatus);

    public Task<List<Album>> LibraryAlbumsAsync() => Need("library_albums", null, Json.ListAlbum);

    public Task<List<LibTrack>> LibraryTracksAsync() => Need("library_tracks", null, Json.ListLibTrack);

    /// <summary>A folder into the library: scanned from now on. Answers the status (the scan started).</summary>
    public Task<LibraryStatus> LibraryAddFolderAsync(string path) => FolderCommand("library_add_folder", path);

    public Task<LibraryStatus> LibraryRemoveFolderAsync(string path) => FolderCommand("library_remove_folder", path);

    /// <summary>A folder inside the library left out, with everything in it.</summary>
    public Task<LibraryStatus> LibrarySkipFolderAsync(string path) => FolderCommand("library_skip_folder", path);

    public Task<LibraryStatus> LibraryUnskipFolderAsync(string path) => FolderCommand("library_unskip_folder", path);

    /// <summary>The folders holding library tracks right inside <paramref name="path"/>; null: the library's own folders.</summary>
    public Task<List<LibrarySubfolder>> LibrarySubfoldersAsync(string? path) =>
        Need("library_subfolders", Args(w => WriteString(w, "path", path)), Json.ListLibrarySubfolder);

    public Task<LibraryStatus> LibraryRescanAsync() => Need("library_rescan", null, Json.LibraryStatus);

    /// <summary>
    /// The file of an album's artwork (what the Tauri app's <c>cover://</c> address serves), or
    /// null: none. <paramref name="small"/>: a copy at most 512 px a side, made once, for tiles.
    /// </summary>
    public Task<string?> CoverPathAsync(string albumId, bool small) =>
        Ask("cover_path", Args(w =>
        {
            w.WriteString("id", albumId);
            w.WriteBoolean("small", small);
        }), Json.String);

    /// <summary>The dynamics measured so far (DR, loudness range), unless nothing changed since <paramref name="rev"/>.</summary>
    public Task<DynamicsUpdate> DynamicsAsync(long? rev) =>
        Need("dynamics", Args(w =>
        {
            if (rev is long r)
            {
                w.WriteNumber("rev", r);
            }
            else
            {
                w.WriteNull("rev");
            }
        }), Json.DynamicsUpdate);

    private Task<LibraryStatus> FolderCommand(string command, string path) =>
        Need(command, Args(w => w.WriteString("path", path)), Json.LibraryStatus);

    /// <summary>What a command's failure was, as the core says it (<c>{"code": ...}</c>), else its text.</summary>
    public static EngineError EngineErrorOf(Exception error)
    {
        if (error is CoreException core)
        {
            try
            {
                if (core.Read(Json.EngineError) is { } e)
                {
                    return e;
                }
            }
            catch (JsonException)
            {
                // The fields don't fit EngineError: the message says what it was, below.
            }
            return new EngineError { Code = "other", Message = core.CoreMessage ?? core.Code };
        }
        return new EngineError { Code = "other", Message = error.Message };
    }

    private async Task<T?> Ask<T>(string command, string? args, JsonTypeInfo<T> answer)
    {
        byte[] json = await Backend.InvokeAsync(command, args).ConfigureAwait(false);
        try
        {
            return JsonSerializer.Deserialize(json, answer);
        }
        catch (JsonException e)
        {
            throw CoreException.Other($"{command}: the answer doesn't read as {typeof(T).Name}: {e.Message}");
        }
    }

    private async Task<T> Need<T>(string command, string? args, JsonTypeInfo<T> answer)
        where T : class =>
        await Ask(command, args, answer).ConfigureAwait(false)
        ?? throw CoreException.Other($"{command}: no answer");

    private async Task Run(string command, string? args) =>
        await Backend.InvokeAsync(command, args).ConfigureAwait(false);

    /// <summary>One JSON object of arguments, as <paramref name="write"/> fills it.</summary>
    private static string Args(Action<Utf8JsonWriter> write)
    {
        var buffer = new ArrayBufferWriter<byte>();
        using (var writer = new Utf8JsonWriter(buffer))
        {
            writer.WriteStartObject();
            write(writer);
            writer.WriteEndObject();
        }
        return Encoding.UTF8.GetString(buffer.WrittenSpan);
    }

    private static void WriteStrings(Utf8JsonWriter w, string name, IEnumerable<string> values)
    {
        w.WriteStartArray(name);
        foreach (string value in values)
        {
            w.WriteStringValue(value);
        }
        w.WriteEndArray();
    }

    private static void WriteString(Utf8JsonWriter w, string name, string? value)
    {
        if (value is null)
        {
            w.WriteNull(name);
        }
        else
        {
            w.WriteString(name, value);
        }
    }

    private static void WriteNumber(Utf8JsonWriter w, string name, int? value)
    {
        if (value is int n)
        {
            w.WriteNumber(name, n);
        }
        else
        {
            w.WriteNull(name);
        }
    }

    private static void WriteNumber(Utf8JsonWriter w, string name, double? value)
    {
        if (value is double n)
        {
            w.WriteNumber(name, n);
        }
        else
        {
            w.WriteNull(name);
        }
    }
}
