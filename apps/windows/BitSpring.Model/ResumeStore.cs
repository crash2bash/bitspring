using System.Text.Json;
using System.Text.Json.Serialization.Metadata;

namespace BitSpring.Model;

/// <summary>
/// Where listening stopped (<see cref="SavedPlace"/>), in files of its own beside
/// <c>ui-settings.json</c>, as the Android app keeps it (core/ResumeStore.kt, the same names and
/// shapes): it changes every few seconds while music plays, and the settings file is rewritten
/// whole at every change. <c>resume.json</c> has the queue and the place, written when the queue,
/// the entry or the state changes (a track, a pause, a seek); <c>resume-position.json</c>, a
/// hundred bytes or so, is written in between while the same entry of the same queue plays on
/// (the ten-second saves: a queue of a whole folder of albums runs to many kilobytes, too much
/// to write that often). Each file is written whole and renamed into place: a process ended
/// mid-write leaves the one before. One that can't be read is as none.
/// </summary>
public sealed class ResumeStore
{
    public const string FileName = "resume.json";
    public const string PositionFileName = "resume-position.json";

    private static readonly ModelJson Json = ModelJson.Default;

    private readonly string placeFile;
    private readonly string positionFile;
    private readonly Func<string, bool> exists;
    private readonly Lock gate = new();
    private Task writing = Task.CompletedTask;
    /// <summary>The last place written whole (or read): a save of the same queue and entry writes only the position. The writes' own, one at a time.</summary>
    private SavedPlace? whole;

    /// <summary>
    /// The place kept in <paramref name="folder"/> (the core's data folder). <paramref name="exists"/>
    /// says whether a file is still there (the file system's word unless a test gives its own).
    /// </summary>
    public ResumeStore(string folder, Func<string, bool>? exists = null)
    {
        placeFile = Path.Join(folder, FileName);
        positionFile = Path.Join(folder, PositionFileName);
        this.exists = exists ?? File.Exists;
    }

    /// <summary>The place kept, checked (<see cref="SavedPlace.Checked"/>); null when there is none. Reads files: off the UI thread.</summary>
    public SavedPlace? Load()
    {
        if (Read(placeFile, Json.SavedPlace) is not { } raw)
        {
            return null;
        }
        whole = raw;
        return ResumeRules.WithPosition(raw, Read(positionFile, Json.SavedPosition)).Checked();
    }

    /// <summary>
    /// Whether a remembered entry can still play: a file that is still there, or a track inside an
    /// archive that is (<see cref="Format.ArchivesOf"/>: no file of its own on the disk). Anything
    /// that isn't a file of this machine (a streaming track) is kept: it says so when it comes.
    /// Asks the disk: off the UI thread.
    /// </summary>
    public bool StillThere(string path)
    {
        string file = Format.FilePath(path);
        return !Path.IsPathFullyQualified(file) || exists(file) || Format.ArchivesOf(path).Any(exists);
    }

    /// <summary>Keeps <paramref name="place"/> (null: nothing to resume, the files go), soon, off the caller's thread, after the saves before it.</summary>
    public void Save(SavedPlace? place)
    {
        lock (gate)
        {
            writing = writing.ContinueWith(_ => Write(place), CancellationToken.None, TaskContinuationOptions.None, TaskScheduler.Default);
        }
    }

    /// <summary>Completes once every save asked for so far is on disk (or failed).</summary>
    public Task FlushAsync()
    {
        lock (gate)
        {
            return writing;
        }
    }

    private void Write(SavedPlace? place)
    {
        try
        {
            if (place is null)
            {
                whole = null;
                File.Delete(positionFile);
                File.Delete(placeFile);
            }
            else if (whole is { } before && SavedPlace.SamePlace(before, place))
            {
                var position = new SavedPosition { Of = before.SavedAt, Index = place.Index, Position = place.Position, Duration = place.Duration, SavedAt = place.SavedAt };
                Replace(positionFile, JsonSerializer.SerializeToUtf8Bytes(position, Json.SavedPosition));
            }
            else
            {
                Replace(placeFile, JsonSerializer.SerializeToUtf8Bytes(place, Json.SavedPlace));
                whole = place;
                // (Its position, if any, was another place's.)
                File.Delete(positionFile);
            }
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            // (A full disk, say.) The next save writes the place whole again.
            whole = null;
        }
    }

    private static void Replace(string file, byte[] json)
    {
        Directory.CreateDirectory(Path.GetDirectoryName(file)!);
        string temporary = file + ".tmp";
        File.WriteAllBytes(temporary, json);
        File.Move(temporary, file, overwrite: true);
    }

    private static T? Read<T>(string file, JsonTypeInfo<T> type)
        where T : class
    {
        try
        {
            return JsonSerializer.Deserialize(File.ReadAllBytes(file), type);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or JsonException)
        {
            return null;
        }
    }
}
