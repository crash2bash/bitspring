using System.ComponentModel;
using System.Runtime.CompilerServices;
using CommunityToolkit.Mvvm.ComponentModel;

namespace BitSpring.Model;

/// <summary>
/// The playlists (Playlists.svelte, PlaylistPicker.svelte, AddToPlaylist.svelte; the Apple app's
/// PlaylistStore): the list, the playlist open with its lines as the core finds them, every
/// command, the smart playlists' editor, the picker that adds to a playlist from anywhere, and
/// import and export.
/// </summary>
/// <remarks>
/// Used on the UI thread; the commands wait off it. The core sends no event of its own for
/// playlists (the web UI asks again after each change); a smart playlist's tracks follow the
/// library and the marks, so the list is asked for again on a <c>library</c> or <c>marks</c> event.
/// A change made here shows at once; an answer to an older look never overwrites it. The changes
/// go to the core one after another, in the order made (two quick removes can't overtake each
/// other), and the list is asked for again once the last of them is done. Each playlist's own
/// lines (its covers, what can't play) are asked for once per change of it, not on every look:
/// reading a playlist has the core mend its file.
/// </remarks>
public sealed partial class PlaylistStore : ObservableObject
{
    /// <summary>How long Delete waits for its second press ("Really delete?").</summary>
    public static readonly TimeSpan ConfirmFor = TimeSpan.FromSeconds(4);

    /// <summary>How long the picker's line ("Added to …") stays.</summary>
    public static readonly TimeSpan SaidFor = TimeSpan.FromSeconds(2.6);

    private readonly PlayerApi api;
    private readonly PlayerStore player;
    private readonly LibraryStore library;
    private readonly StreamingStore streaming;
    private readonly IUiDispatcher ui;
    private IDisposable? events;
    private int listSeq;
    private int detailSeq;
    private int pickSeq;
    private CancellationTokenSource? confirmTimer;
    private CancellationTokenSource? saidTimer;
    private Dictionary<string, PlaylistListItem> listItems = [];
    /// <summary>The lines each playlist's row was last drawn from, and the change of it they were read at.</summary>
    private readonly Dictionary<string, (long Updated, PlaylistDetail Detail)> extras = [];
    /// <summary>The changes made here, run one after another; how many are waiting or running.</summary>
    private Task writes = Task.CompletedTask;
    private int writesPending;

    public PlaylistStore(PlayerApi api, PlayerStore player, LibraryStore library, StreamingStore streaming, IUiDispatcher ui)
    {
        this.api = api;
        this.player = player;
        this.library = library;
        this.streaming = streaming;
        this.ui = ui;
        player.PropertyChanged += OnPlayerChanged;
        player.Marks.Changed += ShowMarks;
        library.Rebuilt += () =>
        {
            if (Loaded)
            {
                _ = RefreshAsync();
            }
        };
        streaming.PropertyChanged += (_, e) =>
        {
            if (e.PropertyName == nameof(StreamingStore.Status))
            {
                Words();
            }
        };
    }

    private Strings S => player.Strings;

    // MARK: What the screens show

    /// <summary>The playlists, newest first.</summary>
    [ObservableProperty]
    public partial IReadOnlyList<PlaylistListItem> Lists { get; private set; } = [];

    /// <summary>The list has been fetched once (until then nothing is said about there being none).</summary>
    [ObservableProperty]
    public partial bool Loaded { get; private set; }

    /// <summary>The playlist open (its id); the first of the list unless another is picked.</summary>
    [ObservableProperty]
    public partial string? OpenId { get; private set; }

    /// <summary>The list's row of the playlist open.</summary>
    [ObservableProperty]
    [NotifyPropertyChangedFor(nameof(OpenName), nameof(OpenCovers))]
    public partial PlaylistListItem? OpenItem { get; private set; }

    /// <summary>The open playlist's lines, as the core last said them (or as changed here since).</summary>
    [ObservableProperty]
    [NotifyPropertyChangedFor(nameof(HasDetail))]
    public partial PlaylistDetail? Detail { get; private set; }

    // (Plain values for the UI's bindings, which never pass a value gone back to null on to a function.)

    public string OpenName => OpenItem?.Name ?? "";

    public IReadOnlyList<string> OpenCovers => OpenItem?.Covers ?? [];

    public bool HasDetail => Detail is not null;

    [ObservableProperty]
    public partial IReadOnlyList<PlaylistEntryItem> Entries { get; private set; } = [];

    /// <summary>"6 tracks, 31 min, 1 unavailable"</summary>
    [ObservableProperty]
    public partial string HeadFacts { get; private set; } = "";

    /// <summary>"Not found (1). They stay in the playlist, greyed out, …" under the lines, when some can't play.</summary>
    [ObservableProperty]
    public partial string? MissingNote { get; private set; }

    /// <summary>The services signed in to that missing lines can be looked for on ("Find missing on Qobuz").</summary>
    [ObservableProperty]
    public partial IReadOnlyList<string> FindOn { get; private set; } = [];

    /// <summary>What the open playlist shows when it has no lines; null when it has.</summary>
    [ObservableProperty]
    public partial string? EmptyText { get; private set; }

    /// <summary>The open playlist can play (a line is there).</summary>
    [ObservableProperty]
    public partial bool CanPlay { get; private set; }

    /// <summary>The open playlist is a smart one (its rules, not its lines, are edited).</summary>
    [ObservableProperty]
    public partial bool IsSmart { get; private set; }

    /// <summary>The last command's failure, in words.</summary>
    [ObservableProperty]
    public partial string? Error { get; private set; }

    /// <summary>"Saved: C:\…\Road trip.m3u8", "Found 3 tracks on Qobuz (of 4 missing)."</summary>
    [ObservableProperty]
    public partial string? Note { get; private set; }

    /// <summary>What the last import found.</summary>
    [ObservableProperty]
    public partial IReadOnlyList<ImportReport>? Report { get; private set; }

    /// <summary>The line just removed, until it is put back or another playlist opens.</summary>
    [ObservableProperty]
    public partial RemovedEntry? Undo { get; private set; }

    /// <summary>
    /// The line the removal took out of the playlist as it stood when saved (not as shown: a
    /// missing line found meanwhile comes back found); null until then.
    /// </summary>
    private StrongBox<PlaylistEntry?> undoTaken = new();

    /// <summary>"Removed “Ebb”"</summary>
    [ObservableProperty]
    public partial string? UndoText { get; private set; }

    /// <summary>Delete asks once ("Really delete?") for 4 seconds.</summary>
    [ObservableProperty]
    public partial bool ConfirmDelete { get; private set; }

    /// <summary>An import or a search on a service runs.</summary>
    [ObservableProperty]
    public partial bool Busy { get; private set; }

    /// <summary>"One track per line: …" (with the services' links where the build has them).</summary>
    public string PasteHint => S.T(streaming.Available ? "pl.pasteHint" : "pl.pasteHintLocal");

    // MARK: Following the core

    /// <summary>The first look, and from then on the core's <c>library</c> and <c>marks</c> events bring the list up to date.</summary>
    public async Task LoadAsync()
    {
        events ??= api.Subscribe(e =>
        {
            if (e.Name is "library" or "marks")
            {
                ui.Post(() =>
                {
                    if (Loaded)
                    {
                        _ = RefreshAsync();
                    }
                });
            }
        });
        await RefreshAsync();
    }

    /// <summary>The list, and the playlist open, as the core has them now. A playlist open that is gone closes (the first one opens).</summary>
    public async Task RefreshAsync()
    {
        if (writesPending > 0)
        {
            // (A change is on its way: the look waits for the last one, which asks again.)
            return;
        }
        int mine = ++listSeq;
        List<PlaylistSummary> all;
        try
        {
            all = await OnUi(api.PlaylistsAsync());
        }
        catch (Exception e)
        {
            if (mine == listSeq)
            {
                Fail(e);
            }
            return;
        }
        if (mine != listSeq)
        {
            return;
        }
        var s = S;
        var made = new Dictionary<string, PlaylistListItem>();
        var items = new List<PlaylistListItem>(all.Count);
        foreach (var p in all)
        {
            PlaylistListItem item;
            if (listItems.TryGetValue(p.Id, out var old) && old.Summary == p)
            {
                item = old;
            }
            else
            {
                item = new PlaylistListItem(p, ListFacts(s, p, null));
                if (extras.TryGetValue(p.Id, out var known))
                {
                    // (Its covers and what can't play as last read, until it is read again.)
                    Extras(item, known.Detail, known.Updated);
                }
            }
            made[p.Id] = item;
            items.Add(item);
        }
        foreach (string gone in extras.Keys.Where(id => !made.ContainsKey(id)).ToList())
        {
            extras.Remove(gone);
        }
        listItems = made;
        Lists = items;
        Loaded = true;
        string? keep = OpenId is { } id && made.ContainsKey(id) ? id : items.FirstOrDefault()?.Id;
        if (keep != OpenId)
        {
            Show(keep);
        }
        else
        {
            OpenItem = keep is not null ? made[keep] : null;
        }
        await FetchDetailAsync();
        await FetchExtrasAsync(mine, items);
    }

    /// <summary>
    /// Each playlist's covers, its lines that can't play, where it is from: asked of the core one
    /// by one (its lines are read from its own files, nothing goes out), once per change of the
    /// playlist (<see cref="PlaylistSummary.Updated"/>). The open one's come with its page; a
    /// smart playlist's that isn't open keep their last look until it changes or is opened.
    /// </summary>
    private async Task FetchExtrasAsync(int mine, IReadOnlyList<PlaylistListItem> items)
    {
        foreach (var item in items)
        {
            if (item.Id == OpenId || extras.TryGetValue(item.Id, out var known) && known.Updated == item.Summary.Updated)
            {
                continue;
            }
            PlaylistDetail d;
            try
            {
                d = await OnUi(api.PlaylistAsync(item.Id));
            }
            catch (Exception)
            {
                continue;
            }
            if (mine != listSeq)
            {
                return;
            }
            Extras(item, d, item.Summary.Updated);
        }
    }

    private void Extras(PlaylistListItem item, PlaylistDetail d, long updated)
    {
        extras[item.Id] = (updated, d);
        var s = S;
        item.Unavailable = d.Missing > 0 ? s.T("pl.unavailable", ("n", s.Num(d.Missing))) : null;
        item.Covers = [.. d.Entries.Select(e => (library.AlbumOfPath(e.Uri) ?? library.AlbumNamed(e.Artist, e.Album))?.Id)
            .OfType<string>().Distinct().Take(4)];
        item.Facts = ListFacts(s, item.Summary, d);
        if (item == OpenItem)
        {
            OnPropertyChanged(nameof(OpenCovers));
        }
    }

    /// <summary>"6 tracks, 31 min"; a smart one says so first, one whose lines all come from a service names it.</summary>
    private static string ListFacts(Strings s, PlaylistSummary p, PlaylistDetail? d)
    {
        string? services = d is { Entries.Count: > 0 } && d.Entries.Select(e => Streaming.ServiceOf(e.Uri)).Distinct().ToList() is [string only]
            ? Streaming.ServiceName(only)
            : null;
        return s.List(p.Smart ? s.T("sp.title") : services, s.Tn("lib.nTracks", p.Count), p.Duration > 0 ? s.LongDuration(p.Duration) : null);
    }

    /// <summary>Opens <paramref name="id"/>: what was said about the last one goes.</summary>
    public void Open(string? id)
    {
        if (id == OpenId)
        {
            return;
        }
        Show(id);
        _ = FetchDetailAsync();
    }

    private void Show(string? id)
    {
        OpenId = id;
        OpenItem = id is not null ? listItems.GetValueOrDefault(id) : null;
        Undo = null;
        StopConfirm();
        Note = null;
        if (Detail?.Id != id)
        {
            SetDetail(null);
        }
    }

    private async Task FetchDetailAsync()
    {
        if (OpenId is not { } id)
        {
            SetDetail(null);
            return;
        }
        int mine = ++detailSeq;
        try
        {
            var d = await OnUi(api.PlaylistAsync(id));
            if (mine != detailSeq || OpenId != id || writesPending > 0)
            {
                // (An older look, or a change is on its way: what is shown is newer.)
                return;
            }
            SetDetail(d);
            if (listItems.GetValueOrDefault(id) is { } item)
            {
                Extras(item, d, item.Summary.Updated);
            }
        }
        catch (Exception e)
        {
            if (mine != detailSeq)
            {
                return;
            }
            var error = PlayerApi.EngineErrorOf(e);
            // Deleted meanwhile (by the phone remote, another window): the list again.
            if (error.Code == "playlistNotFound")
            {
                _ = RefreshAsync();
            }
            else
            {
                Error = S.ErrorText(error);
            }
        }
    }

    private void SetDetail(PlaylistDetail? d)
    {
        Detail = d;
        var s = S;
        if (d is null)
        {
            Entries = [];
            IsSmart = false;
            CanPlay = false;
            Words();
            return;
        }
        bool plain = d.Smart is null;
        var old = Entries;
        var rows = new List<PlaylistEntryItem>(d.Entries.Count);
        for (int i = 0; i < d.Entries.Count; i++)
        {
            var e = d.Entries[i];
            string? chip = e.Available ? null : Streaming.ServiceOf(e.Uri) is { } svc && !streaming.Available ? Streaming.ServiceName(svc) : s.T("pl.missing");
            string number = s.Num(i + 1);
            string time = e.Duration is double secs && secs > 0 ? Format.Clock(secs) : "";
            string screenName = s.List(e.Title, e.Artist, chip);
            // The line drawn already, kept when it says the same (a heart clicked, the library
            // looked at again): its selection, focus and place in the list stay.
            var row = i < old.Count && old[i].Says(e, i, number, time, chip, screenName) ? old[i]
                : new PlaylistEntryItem(e, i, number, time, chip) { ScreenName = screenName };
            row.CanUp = plain && i > 0;
            row.CanDown = plain && i < d.Entries.Count - 1;
            rows.Add(row);
        }
        if (!rows.SequenceEqual(old))
        {
            Entries = rows;
        }
        IsSmart = !plain;
        CanPlay = d.AnyPlayable;
        ShowPlaying();
        ShowMarks();
        Words();
    }

    private void Words()
    {
        var s = S;
        var d = Detail;
        OnPropertyChanged(nameof(PasteHint));
        if (d is null)
        {
            HeadFacts = "";
            MissingNote = null;
            FindOn = [];
            EmptyText = null;
            return;
        }
        int missing = d.Missing;
        HeadFacts = s.List(s.Tn("lib.nTracks", d.Entries.Count), d.Duration > 0 ? s.LongDuration(d.Duration) : null, missing > 0 ? s.T("pl.unavailable", ("n", s.Num(missing))) : null);
        var signedIn = streaming.SignedInServices;
        MissingNote = missing > 0 ? s.Sentences(s.T("pl.notFound", ("n", s.Num(missing))) + ".", s.T("pl.notFoundHint"), signedIn.Count > 0 ? s.T("pl.notFoundHintStream") : null) : null;
        FindOn = missing > 0 && d.Smart is null ? signedIn : [];
        EmptyText = d.Entries.Count > 0 ? null : s.T(d.Smart is not null ? "sp.empty" : streaming.Available ? "pl.emptyStream" : "pl.empty");
    }

    private void OnPlayerChanged(object? sender, PropertyChangedEventArgs e)
    {
        if (e.PropertyName == nameof(PlayerStore.Shown))
        {
            ShowPlaying();
        }
        else if (e.PropertyName == nameof(PlayerStore.Strings))
        {
            foreach (var item in Lists)
            {
                if (extras.TryGetValue(item.Id, out var known))
                {
                    Extras(item, known.Detail, known.Updated);
                }
                else
                {
                    item.Facts = ListFacts(S, item.Summary, null);
                }
            }
            SetDetail(Detail);
            _ = RefreshAsync();
        }
    }

    private void ShowPlaying()
    {
        string? path = player.Shown?.Path;
        foreach (var row in Entries)
        {
            row.IsCurrent = path is not null && row.Uri == path;
        }
    }

    private void ShowMarks()
    {
        foreach (var row in Entries)
        {
            row.IsFavorite = row.Markable && player.Marks.IsFavorite(row.Uri!);
        }
    }

    /// <summary>The heart on a line.</summary>
    public Task ToggleFavoriteAsync(PlaylistEntryItem row) =>
        row.Markable ? player.Marks.SetFavoriteAsync(row.Uri!, !row.IsFavorite) : Task.CompletedTask;

    // MARK: Playing

    private List<string> Hand(IEnumerable<DetailEntry> list)
    {
        var entries = list.Where(e => e.Uri is not null).ToList();
        player.RememberTracks(entries.Select(e => (e.Uri!, e.Title, e.Artist, e.Duration ?? 0)));
        return [.. entries.Select(e => e.Uri!)];
    }

    /// <summary>The playlist open from line <paramref name="from"/> on (only what can play now: the queue skips nothing it is given).</summary>
    public Task PlayAsync(int from = 0)
    {
        if (Detail is not { } d)
        {
            return Task.CompletedTask;
        }
        var (ok, start) = PlaylistEdits.PlayableFrom(d.Entries, from);
        // (The cover leads back to the playlist's page.)
        return ok.Count == 0 ? Task.CompletedTask : player.PlayPathsAsync(Hand(ok), start, new PlayedFrom(PlayedFromKind.Playlist, d.Id));
    }

    public Task ShuffleAsync()
    {
        if (Detail is not { } d)
        {
            return Task.CompletedTask;
        }
        var ok = PlaylistEdits.PlayableFrom(d.Entries).Entries;
        return ok.Count == 0 ? Task.CompletedTask : player.PlayShuffledAsync(Hand(ok), new PlayedFrom(PlayedFromKind.Playlist, d.Id));
    }

    public Task EnqueueAsync()
    {
        var ok = Detail is { } d ? PlaylistEdits.PlayableFrom(d.Entries).Entries : [];
        return ok.Count == 0 ? Task.CompletedTask : player.EnqueueAsync(Hand(ok));
    }

    // MARK: Editing

    /// <summary>Runs a change (after those before it); its failure is said. Then the list and the page again, once the last change is done.</summary>
    private async Task RunAsync(Func<Task> command)
    {
        try
        {
            await WriteAsync(command);
            Error = null;
        }
        catch (Exception e)
        {
            Fail(e);
        }
        await RefreshAsync();
    }

    /// <summary>
    /// The open playlist's lines changed by <paramref name="edit"/> (a reorder, a removal, one put
    /// back): shown at once (an older look's answer can't bring the old order back), then saved.
    /// A change sent before it may still be on its way ("Find missing" puts the tracks it found
    /// in place of missing lines): so the edit is made again, in its turn, on the lines as the
    /// core has them then, and what that change wrote isn't overwritten with the lines seen here.
    /// </summary>
    private Task SaveAsync(Func<IReadOnlyList<DetailEntry>, IReadOnlyList<DetailEntry>> edit)
    {
        if (Detail is not { } d)
        {
            return Task.CompletedTask;
        }
        var seen = d.Entries;
        var shown = edit(seen);
        detailSeq++;
        SetDetail(d with { Entries = shown });
        string id = d.Id;
        return RunAsync(async () =>
        {
            var now = await api.PlaylistAsync(id).ConfigureAwait(false);
            // (The edit goes by line numbers: lines put in place of others keep theirs. Lines
            // added or taken out meanwhile, by another window or the phone, leave it nothing to go
            // by: what was shown is saved, as before.)
            var lines = now.Entries.Count == seen.Count ? edit(now.Entries) : shown;
            await api.PlaylistUpdateAsync(id, entries: lines.Select(e => e.Entry).ToList()).ConfigureAwait(false);
        });
    }

    /// <summary>The lines at <paramref name="from"/> moved to before line <paramref name="to"/> (a drag; a smart playlist picks its own order).</summary>
    public Task MoveAsync(IEnumerable<int> from, int to)
    {
        if (Detail is not { Smart: null } d)
        {
            return Task.CompletedTask;
        }
        var picked = from.ToList();
        if (PlaylistEdits.Moved(d.Entries, picked, to).SequenceEqual(d.Entries))
        {
            return Task.CompletedTask;
        }
        Undo = null;
        return SaveAsync(lines => PlaylistEdits.Moved(lines, picked, to));
    }

    /// <summary>Line <paramref name="index"/> a place up (−1) or down (+1): its Move up and Move down keys.</summary>
    public Task MoveByAsync(int index, int by)
    {
        int count = Detail?.Entries.Count ?? 0;
        int to = index + by;
        if (index < 0 || index >= count || to < 0 || to >= count)
        {
            return Task.CompletedTask;
        }
        return MoveAsync([index], by > 0 ? to + 1 : to);
    }

    /// <summary>Line <paramref name="index"/> taken out; "Undo" puts it back.</summary>
    public Task RemoveAsync(int index)
    {
        if (Detail is not { Smart: null } d || index < 0 || index >= d.Entries.Count)
        {
            return Task.CompletedTask;
        }
        Undo = new RemovedEntry(d.Id, index, d.Entries[index].Entry);
        var taken = undoTaken = new();
        return SaveAsync(lines =>
        {
            var left = lines.ToList();
            taken.Value = left[index].Entry;
            left.RemoveAt(index);
            return left;
        });
    }

    partial void OnUndoChanged(RemovedEntry? value) => UndoText = value is null ? null : S.T("pl.removed", ("title", value.Entry.Title));

    /// <summary>Puts the line just removed back where it was (if its playlist is still open).</summary>
    public Task PutBackAsync()
    {
        if (Undo is not { } u || Detail is not { } d || d.Id != u.Id)
        {
            return Task.CompletedTask;
        }
        Undo = null;
        // (Saved after the removal, in turn: by then the line it took out is known.)
        var taken = undoTaken;
        return SaveAsync(lines =>
        {
            var entry = taken.Value ?? u.Entry;
            var all = lines.ToList();
            all.Insert(Math.Min(u.At, all.Count), DetailEntry.Of(entry, available: entry.Uri is not null));
            return all;
        });
    }

    /// <summary>A new, empty playlist ("New playlist"), opened.</summary>
    public async Task<string?> CreateAsync()
    {
        try
        {
            string name = S.T("pl.defaultName");
            var made = await WriteAsync(() => api.PlaylistCreateAsync(name, []));
            Error = null;
            Show(made.Id);
            await RefreshAsync();
            return made.Id;
        }
        catch (Exception e)
        {
            Fail(e);
            return null;
        }
    }

    /// <summary>
    /// The name typed over for playlist <paramref name="id"/> (the one the field was opened for,
    /// whatever is open by now): saved (the core makes it unique), or left as it was when empty.
    /// </summary>
    public Task RenameAsync(string id, string typed)
    {
        string name = typed.Trim();
        var item = listItems.GetValueOrDefault(id);
        if (name.Length == 0 || name == item?.Name)
        {
            return Task.CompletedTask;
        }
        if (Detail is { } d && d.Id == id)
        {
            Detail = d with { Name = name };
        }
        return RunAsync(() => api.PlaylistUpdateAsync(id, name: name));
    }

    /// <summary>Delete: the first press asks ("Really delete?") for 4 seconds, the second deletes.</summary>
    public Task DeleteAsync()
    {
        if (OpenId is null)
        {
            return Task.CompletedTask;
        }
        if (!ConfirmDelete)
        {
            ConfirmDelete = true;
            var timer = new CancellationTokenSource();
            confirmTimer = timer;
            _ = LaterAsync(ConfirmFor, timer.Token, () => ConfirmDelete = false);
            return Task.CompletedTask;
        }
        return DeleteNowAsync();
    }

    /// <summary>Delete the open playlist now (a place that asked first itself).</summary>
    public Task DeleteNowAsync()
    {
        if (OpenId is not { } id)
        {
            return Task.CompletedTask;
        }
        StopConfirm();
        Show(null);
        return RunAsync(() => api.PlaylistDeleteAsync(id));
    }

    private void StopConfirm()
    {
        confirmTimer?.Cancel();
        confirmTimer = null;
        ConfirmDelete = false;
    }

    // MARK: Smart playlists

    /// <summary>A new smart playlist's editor.</summary>
    public SmartDraft NewSmart() => new(null, S.T("sp.defaultName"), null);

    /// <summary>The open smart playlist's editor (null when what is open isn't one).</summary>
    public SmartDraft? EditSmart() => Detail is { Smart: { } rules } d ? new SmartDraft(d.Id, d.Name, rules) : null;

    /// <summary>The editor's rules saved: a new smart playlist (opened), or the one it was opened for.</summary>
    public async Task SaveSmartAsync(SmartDraft draft)
    {
        string name = draft.Name.Trim().Length == 0 ? S.T("sp.defaultName") : draft.Name.Trim();
        var rules = draft.Rules;
        try
        {
            if (draft.Id is { } id)
            {
                await WriteAsync(() => api.PlaylistUpdateAsync(id, name: name, smart: rules));
            }
            else
            {
                var made = await WriteAsync(() => api.PlaylistCreateAsync(name, [], rules));
                Show(made.Id);
            }
            Error = null;
        }
        catch (Exception e)
        {
            Fail(e);
        }
        await RefreshAsync();
    }

    // MARK: Import and export

    private async Task ImportedAsync(IReadOnlyList<Imported> made)
    {
        var s = S;
        bool signedIn = streaming.SignedInServices.Count > 0;
        Report = [.. made.Select(r => new ImportReport(
            s.Tn("pl.found", r.Total, ("name", r.Name), ("found", s.Num(r.Found))),
            r.Missing.Count > 0 ? s.T("pl.notFound", ("n", s.Num(r.Total - r.Found))) : null,
            r.Missing,
            r.Missing.Count > 0 ? s.Sentences(s.T("pl.notFoundHint"), signedIn ? s.T("pl.notFoundHintStream") : null) : null))];
        Error = null;
        if (made.Count > 0)
        {
            Show(made[0].Id);
        }
        await RefreshAsync();
    }

    /// <summary>Playlist files picked in the open dialog, read by the core one after another.</summary>
    public async Task ImportFilesAsync(IReadOnlyList<string> paths)
    {
        if (paths.Count == 0 || Busy)
        {
            return;
        }
        Busy = true;
        var made = new List<Imported>();
        try
        {
            foreach (string path in paths)
            {
                made.AddRange(await WriteAsync(() => api.PlaylistImportFileAsync(path)));
            }
            await ImportedAsync(made);
        }
        catch (Exception e)
        {
            if (made.Count > 0)
            {
                await ImportedAsync(made);
            }
            Fail(e);
        }
        finally
        {
            Busy = false;
        }
    }

    /// <summary>The pasted list: a playlist (or several) named as typed, else "Imported playlist". True when it worked (the dialog closes).</summary>
    public async Task<bool> ImportTextAsync(string text, string name)
    {
        if (text.Trim().Length == 0 || Busy)
        {
            return false;
        }
        Busy = true;
        try
        {
            string named = name.Trim().Length > 0 ? name.Trim() : S.T("pl.importedName");
            var made = await WriteAsync(() => api.PlaylistImportTextAsync(text, named));
            await ImportedAsync(made);
            return true;
        }
        catch (Exception e)
        {
            Fail(e);
            return false;
        }
        finally
        {
            Busy = false;
        }
    }

    /// <summary>A file name for the open playlist in <paramref name="format"/>.</summary>
    public string ExportName(PlaylistFormat format) => PlaylistEdits.ExportName(Detail?.Name ?? OpenItem?.Name ?? "", format);

    /// <summary>The playlist <paramref name="id"/> (the open one when the save dialog was asked for) written by the core to <paramref name="path"/>.</summary>
    public async Task ExportAsync(string id, string path)
    {
        try
        {
            string at = await OnUi(api.PlaylistExportAsync(id, path));
            Note = S.T("pl.saved", ("path", at));
            Error = null;
        }
        catch (Exception e)
        {
            Fail(e);
        }
    }

    /// <summary>"Find missing on {service}": the open playlist's lines that can't play looked up on a service signed in to, those found put in their place.</summary>
    public async Task FindMissingAsync(string service)
    {
        if (Detail is not { } d || Busy)
        {
            return;
        }
        int missing = d.Missing;
        Busy = true;
        try
        {
            int n = await WriteAsync(() => api.StreamingFindMissingAsync(d.Id, service));
            if (OpenId == d.Id)
            {
                var s = S;
                string name = Streaming.ServiceName(service);
                Note = n > 0 ? s.Tn("pl.foundOn", n, ("service", name), ("missing", s.Num(missing))) : s.T("pl.foundNone", ("service", name));
                Error = null;
            }
        }
        catch (Exception e)
        {
            if (OpenId == d.Id)
            {
                Fail(e);
            }
        }
        finally
        {
            Busy = false;
        }
        await RefreshAsync();
    }

    public void HideReport() => Report = null;

    public void HideError() => Error = null;

    public void HideNote() => Note = null;

    /// <summary>A failure of the app's own (a file dialog), said as the core's are.</summary>
    public void Failed(string message) => Error = message;

    private void Fail(Exception e) => Error = S.ErrorText(PlayerApi.EngineErrorOf(e));

    // MARK: The picker (adding from anywhere)

    /// <summary>What the picker adds (null: closed).</summary>
    [ObservableProperty]
    public partial PlaylistPick? Picking { get; private set; }

    /// <summary>The playlists a track can go into (not smart ones), as the search leaves them; null until fetched.</summary>
    [ObservableProperty]
    public partial IReadOnlyList<PickRow>? PickRows { get; private set; }

    [ObservableProperty]
    public partial string PickQuery { get; set; } = "";

    /// <summary>The picker's failure, in words.</summary>
    [ObservableProperty]
    public partial string? PickError { get; private set; }

    /// <summary>The picker's choice is on its way (a second press would add twice).</summary>
    [ObservableProperty]
    public partial bool PickBusy { get; private set; }

    /// <summary>What the picker did, shown for a moment: "Added to “Road trip”".</summary>
    [ObservableProperty]
    [NotifyPropertyChangedFor(nameof(Saying))]
    public partial string? Said { get; private set; }

    /// <summary>The picker has something to say (a plain yes/no for the window's binding).</summary>
    public bool Saying => !string.IsNullOrEmpty(Said);

    private List<PlaylistSummary> pickLists = [];
    private HashSet<string> having = [];

    partial void OnPickQueryChanged(string value) => ShowPickRows();

    /// <summary>Opens the picker for <paramref name="entries"/>: the playlists are fetched, and those that hold the one track already.</summary>
    public async Task PickAsync(IReadOnlyList<PlaylistEntry> entries, string title, string? subtitle = null)
    {
        if (entries.Count == 0)
        {
            return;
        }
        var pick = new PlaylistPick(entries, title, subtitle);
        int mine = ++pickSeq;
        Picking = pick;
        PickRows = null;
        PickError = null;
        PickQuery = "";
        pickLists = [];
        having = [];
        try
        {
            var all = OnUi(api.PlaylistsAsync());
            var with = pick.Single is { } uri ? OnUi(api.PlaylistsWithAsync(uri)) : Task.FromResult(new List<string>());
            var lists = await all;
            var holding = await with;
            if (mine != pickSeq)
            {
                return;
            }
            // A smart playlist picks its own tracks.
            pickLists = [.. lists.Where(l => !l.Smart)];
            having = [.. holding];
            ShowPickRows();
        }
        catch (Exception e)
        {
            if (mine == pickSeq)
            {
                PickError = S.ErrorText(PlayerApi.EngineErrorOf(e));
                PickRows = [];
            }
        }
    }

    public void ClosePicker()
    {
        pickSeq++;
        Picking = null;
        PickRows = null;
        PickError = null;
    }

    private void ShowPickRows()
    {
        if (Picking is not { } pick)
        {
            return;
        }
        var s = S;
        string q = PickQuery.Trim();
        PickRows = [.. pickLists
            .Where(p => q.Length == 0 || p.Name.Contains(q, StringComparison.CurrentCultureIgnoreCase))
            .Select(p => new PickRow(p, s.Tn("lib.nTracks", p.Count), pick.Single is not null && having.Contains(p.Id)))];
    }

    /// <summary>A playlist picked: what is being added goes in (or the one track comes out of a playlist that holds it); the picker closes and says what it did.</summary>
    public async Task PickIntoAsync(PickRow row)
    {
        if (Picking is not { } pick || PickBusy)
        {
            return;
        }
        PickBusy = true;
        try
        {
            if (row.Holds && pick.Single is { } uri)
            {
                await WriteAsync(() => api.PlaylistRemoveUriAsync(row.Summary.Id, uri));
                Say("pl.removedFrom", row.Name);
            }
            else
            {
                var entries = pick.Entries;
                var after = await WriteAsync(() => api.PlaylistAddAsync(row.Summary.Id, entries));
                // Everything was there already (an album added twice): nothing new went in.
                Say(after.Count == row.Summary.Count ? "pl.alreadyIn" : "pl.added", row.Name);
            }
            if (Picking == pick)
            {
                ClosePicker();
            }
        }
        catch (Exception e)
        {
            PickError = S.ErrorText(PlayerApi.EngineErrorOf(e));
        }
        finally
        {
            PickBusy = false;
        }
        await RefreshAsync();
    }

    /// <summary>A new playlist made of what is being added, named as typed (else "New playlist").</summary>
    public async Task PickCreateAsync(string typed)
    {
        if (Picking is not { } pick || PickBusy)
        {
            return;
        }
        PickBusy = true;
        try
        {
            string named = typed.Trim().Length > 0 ? typed.Trim() : S.T("pl.defaultName");
            var entries = pick.Entries;
            var made = await WriteAsync(() => api.PlaylistCreateAsync(named, entries));
            Say("pl.created", made.Name);
            if (Picking == pick)
            {
                ClosePicker();
            }
        }
        catch (Exception e)
        {
            PickError = S.ErrorText(PlayerApi.EngineErrorOf(e));
        }
        finally
        {
            PickBusy = false;
        }
        await RefreshAsync();
    }

    private void Say(string key, string name) => Tell(S.T(key, ("name", name)));

    /// <summary>A line shown for a moment at the window's foot (the picker's "Added to …"; a blind test that couldn't open).</summary>
    public void Tell(string words)
    {
        Said = words;
        saidTimer?.Cancel();
        var timer = new CancellationTokenSource();
        saidTimer = timer;
        _ = LaterAsync(SaidFor, timer.Token, () => Said = null);
    }

    /// <summary>The library's tracks as playlist lines (an album, a selection).</summary>
    public static IReadOnlyList<PlaylistEntry> EntriesOf(IEnumerable<TrackItem> tracks) => [.. tracks.Select(t => PlaylistEntry.Of(t.Track))];

    /// <summary>The queue as playlist lines: the library's tags where it has the file, else what the queue calls it.</summary>
    public IReadOnlyList<PlaylistEntry> QueueEntries() => EntriesOfPaths(player.Queue);

    /// <summary>Files (or a service's tracks) as playlist lines: the library's tags where it has them, else what the queue calls them.</summary>
    public IReadOnlyList<PlaylistEntry> EntriesOfPaths(IEnumerable<string> paths) =>
        [.. paths.Select(path => library.TrackOf(path) is { } t ? PlaylistEntry.Of(t.Track) : new PlaylistEntry { Uri = path, Title = player.Label(path) })];

    // MARK: Waiting

    /// <summary>
    /// A change to the playlists, sent once those asked before it are done (the core's calls run
    /// on threads of their own, where a later one could overtake), its answer back on the UI thread.
    /// </summary>
    private Task<T> WriteAsync<T>(Func<Task<T>> command)
    {
        writesPending++;
        var sent = SendAfterAsync(writes, command);
        // (The chain the next change waits on, and the app's close: the core's answer, not the
        // way back to the UI thread, which is busy closing then.)
        writes = sent.ContinueWith(static _ => { }, CancellationToken.None, TaskContinuationOptions.ExecuteSynchronously, TaskScheduler.Default);
        return BackOnUiAsync(sent);
    }

    private Task WriteAsync(Func<Task> command) => WriteAsync(async () =>
    {
        await command().ConfigureAwait(false);
        return true;
    });

    private static async Task<T> SendAfterAsync<T>(Task before, Func<Task<T>> command)
    {
        await before.ConfigureAwait(false);
        return await command().ConfigureAwait(false);
    }

    private async Task<T> BackOnUiAsync<T>(Task<T> sent)
    {
        try
        {
            return await sent.ConfigureAwait(false);
        }
        finally
        {
            await ui.Resume();
            writesPending--;
        }
    }

    /// <summary>
    /// Completes once every change asked for so far is done by the core (whether it worked or
    /// not), without the UI thread: the app's close waits on it there.
    /// </summary>
    public Task FlushAsync() => writes;

    private async Task<T> OnUi<T>(Task<T> call)
    {
        try
        {
            return await call.ConfigureAwait(false);
        }
        finally
        {
            await ui.Resume();
        }
    }

    private async Task OnUi(Task call)
    {
        try
        {
            await call.ConfigureAwait(false);
        }
        finally
        {
            await ui.Resume();
        }
    }

    private async Task LaterAsync(TimeSpan after, CancellationToken token, Action then)
    {
        try
        {
            await Task.Delay(after, token).ConfigureAwait(false);
        }
        catch (OperationCanceledException)
        {
            return;
        }
        await ui.Resume();
        if (!token.IsCancellationRequested)
        {
            then();
        }
    }
}
