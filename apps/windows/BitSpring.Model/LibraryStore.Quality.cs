using CommunityToolkit.Mvvm.ComponentModel;

namespace BitSpring.Model;

// The album page's quality check (Library.svelte's checkQuality): results from earlier checks
// show as soon as the album opens; "Check quality" checks what isn't checked yet (or whose
// dynamics weren't measured), a few files at once, then the dynamics are fetched again.
public sealed partial class LibraryStore
{
    /// <summary>A few at once: each decodes a whole file, and the disk may be slow.</summary>
    public const int QualityWorkers = 3;

    private readonly Dictionary<string, QualityReport> quality = [];
    private Task qualityLoad = Task.CompletedTask;
    private (string Album, int Done, int Total)? checking;

    /// <summary>"Checking 2 of 5…" while the album open is checked; null otherwise.</summary>
    [ObservableProperty]
    [NotifyPropertyChangedFor(nameof(CheckLabel))]
    public partial string? QualityProgress { get; private set; }

    /// <summary>The check key's words: "Check quality", or how far the check is.</summary>
    public string CheckLabel => QualityProgress ?? Strings.T("q.check");

    /// <summary>"Upsampled (11), Looks genuine (1)": the album's verdicts once one of its tracks was checked; null: none.</summary>
    [ObservableProperty]
    [NotifyPropertyChangedFor(nameof(QualityLine), nameof(HasQualityText))]
    public partial string? QualityText { get; private set; }

    /// <summary>"Quality: Upsampled (11), Looks genuine (1)"; "" with none.</summary>
    public string QualityLine => QualityText is null ? "" : $"{Strings.T("q.summary")}: {QualityText}";

    public bool HasQualityText => QualityText is not null;

    /// <summary>"Check quality" shows: the album isn't checked whole (verdicts and dynamics).</summary>
    [ObservableProperty]
    public partial bool CanCheckQuality { get; private set; }

    /// <summary>A check is running (for any album): the button waits.</summary>
    [ObservableProperty]
    public partial bool CheckingQuality { get; private set; }

    /// <summary>"Couldn't check “Ebb”: ...", the last file that failed.</summary>
    [ObservableProperty]
    public partial string? QualityError { get; private set; }

    /// <summary>The verdict of a track checked (this run or before), null: not checked.</summary>
    public QualityReport? QualityOf(TrackItem track) => quality.GetValueOrDefault(track.Path);

    /// <summary>The verdict of a file checked, null: not checked.</summary>
    public QualityReport? QualityOf(string path) => quality.GetValueOrDefault(path);

    /// <summary>A file's measured dynamics (DR, loudness), null: not measured.</summary>
    public Dynamics? DynamicsOf(string path) => trackDynamics.GetValueOrDefault(path);

    /// <summary>The earlier results of the album open have been asked for (tests wait on it).</summary>
    public Task QualityLoadedAsync() => qualityLoad;

    /// <summary>The album page opened: earlier results asked for, the words and badges set.</summary>
    private void QualityOnOpen()
    {
        if (OpenAlbum is { } open)
        {
            var paths = AlbumTracks.Select(t => t.Path).Where(p => !quality.ContainsKey(p)).ToList();
            if (paths.Count > 0)
            {
                qualityLoad = LoadCachedQualityAsync(open.Id, paths);
            }
        }
        QualityWords();
    }

    private async Task LoadCachedQualityAsync(string album, List<string> paths)
    {
        IReadOnlyList<QualityReport?> found;
        try
        {
            found = await OnUi(api.QualityCachedAsync(paths));
        }
        catch (Exception)
        {
            return;
        }
        for (int i = 0; i < paths.Count && i < found.Count; i++)
        {
            if (found[i] is { } r)
            {
                quality[paths[i]] = r;
            }
        }
        if (OpenAlbum?.Id == album)
        {
            QualityWords();
        }
    }

    /// <summary>"Check quality": the album open's tracks not checked whole, <see cref="QualityWorkers"/> at once.</summary>
    public async Task CheckQualityAsync()
    {
        if (OpenAlbum is not { } open || checking is not null)
        {
            return;
        }
        var todo = AlbumTracks.Where(t => !quality.ContainsKey(t.Path) || !trackDynamics.ContainsKey(t.Path)).ToList();
        checking = (open.Id, 0, todo.Count);
        CheckingQuality = true;
        QualityError = null;
        QualityWords();
        try
        {
            int next = 0;
            async Task Worker()
            {
                while (next < todo.Count)
                {
                    var track = todo[next++];
                    try
                    {
                        quality[track.Path] = await OnUi(api.QualityCheckAsync(track.Path));
                    }
                    catch (Exception e)
                    {
                        var s = Strings;
                        QualityError = s.T("q.error", ("name", track.Title), ("error", s.ErrorText(PlayerApi.EngineErrorOf(e))));
                    }
                    if (checking is { } c)
                    {
                        checking = c with { Done = c.Done + 1 };
                    }
                    QualityWords();
                }
            }
            await Task.WhenAll(Enumerable.Range(0, QualityWorkers).Select(_ => Worker()));
            await LoadDynamicsAsync();
        }
        finally
        {
            checking = null;
            CheckingQuality = false;
            QualityWords();
        }
    }

    /// <summary>The album page's quality words and the rows' badges, from what is known.</summary>
    private void QualityWords()
    {
        var s = Strings;
        foreach (var t in AlbumTracks)
        {
            var r = quality.GetValueOrDefault(t.Path);
            t.Quality = r;
            t.QualityLabel = r is null ? "" : s.VerdictLabel(r.Verdict.Kind);
        }
        if (OpenAlbum is not { } open)
        {
            QualityText = QualityProgress = null;
            CanCheckQuality = false;
            return;
        }
        var paths = AlbumTracks.Select(t => t.Path).ToList();
        var reports = paths.Select(p => quality.GetValueOrDefault(p)).OfType<QualityReport>().ToList();
        QualityProgress = checking is { } c && c.Album == open.Id ? s.T("q.checking", ("done", s.Num(c.Done)), ("total", s.Num(c.Total))) : null;
        QualityText = reports.Count > 0 && checking is null ? s.QualitySummary(reports) : null;
        CanCheckQuality = !Quality.AlbumChecked(paths, quality, trackDynamics);
    }
}
