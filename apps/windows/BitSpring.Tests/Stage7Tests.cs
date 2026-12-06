using System.Text.Json;
using BitSpring.Core;
using BitSpring.Model;

namespace BitSpring.Tests;

// The playlists, the lyrics, the quality check, the blind test and the streaming services over
// the stand-in core, as their screens bind to them. The stand-in answers at once, the dispatcher
// runs inline, so each step is done when its call returns. Nothing plays: playing is checked by
// the commands the stand-in was sent.

internal sealed class World
{
    public readonly FakeBackend Core;
    public readonly UiSettings Settings;
    public readonly PlayerApi Api;
    public readonly PlayerStore Player;
    public readonly LibraryStore Library;
    public readonly StreamingStore Streaming;
    public readonly PlaylistStore Playlists;
    public readonly SettingsStore SettingsPage;
    public readonly LyricsStore Lyrics;
    public readonly AbxStore Abx;

    private World(FakeScene scene, Strings? strings, Func<FakeBackend, IBackend>? wrap)
    {
        Core = new FakeBackend(scene, new ManualTime());
        Settings = new UiSettings(Core.UiSettingsValues());
        Api = new PlayerApi(wrap?.Invoke(Core) ?? Core);
        var ui = InlineDispatcher.Instance;
        Player = new PlayerStore(Api, Settings, strings ?? Texts.English, ui);
        if (scene != FakeScene.Empty)
        {
            Player.AdoptQueue(Core.SampleQueue, Core.StartIndex);
        }
        Library = new LibraryStore(Api, Player, Settings, ui)
        {
            Background = work =>
            {
                work();
                return Task.CompletedTask;
            },
        };
        Streaming = new StreamingStore(Api, Player, Settings, ui);
        Playlists = new PlaylistStore(Api, Player, Library, Streaming, ui);
        SettingsPage = new SettingsStore(Player, Api, Settings, Texts.Dictionaries, ["en"], "0.0.0");
        Lyrics = new LyricsStore(Api, Player, SettingsPage, Settings);
        Abx = new AbxStore(Api, Player, ui) { Polling = false };
    }

    public static async Task<World> Loaded(FakeScene scene = FakeScene.BitPerfect, Strings? strings = null, Func<FakeBackend, IBackend>? wrap = null)
    {
        var w = new World(scene, strings, wrap);
        await w.Player.LoadAsync();
        await w.Library.LoadAsync();
        await w.Streaming.LoadAsync();
        await w.Playlists.LoadAsync();
        return w;
    }

    public int Count(string command) => Core.Asked.Count(a => a.Command == command);

    public JsonElement Last(string command) => JsonDocument.Parse(Core.Asked.Last(a => a.Command == command).Args).RootElement;

    public void Open(string playlist) => Playlists.Open(Playlists.Lists.Single(l => l.Name == playlist).Id);

    /// <summary>Waits (a few seconds at most) for what happens on other threads.</summary>
    public static async Task Until(Func<bool> done)
    {
        for (int i = 0; i < 500 && !done(); i++)
        {
            await Task.Delay(10);
        }
        Assert.True(done());
    }
}

/// <summary>
/// The stand-in, with each playlist change held until the test lets it through, in whatever order
/// it likes: as the real core's calls, which run on threads of their own, could finish.
/// </summary>
internal sealed class HeldWrites(FakeBackend core, string command = "playlist_update") : IBackend
{
    private readonly List<(string Args, TaskCompletionSource Go)> held = [];
    private readonly string held1 = command;

    public int Waiting
    {
        get
        {
            lock (held)
            {
                return held.Count;
            }
        }
    }

    /// <summary>Lets the change waiting at <paramref name="index"/> (in the order they came) through to the stand-in.</summary>
    public void Release(int index)
    {
        TaskCompletionSource go;
        lock (held)
        {
            go = held[index].Go;
            held.RemoveAt(index);
        }
        go.SetResult();
    }

    public Task<byte[]> InvokeAsync(string command, string? argsJson = null)
    {
        if (command != held1)
        {
            return core.InvokeAsync(command, argsJson);
        }
        var go = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        lock (held)
        {
            held.Add((argsJson ?? "", go));
        }
        return ThenAsync(go.Task, command, argsJson);
    }

    private async Task<byte[]> ThenAsync(Task go, string command, string? argsJson)
    {
        await go;
        return await core.InvokeAsync(command, argsJson);
    }

    public IDisposable Subscribe(Action<CoreEvent> onEvent) => core.Subscribe(onEvent);
}

public sealed class PlaylistTests
{
    [Fact]
    public async Task TheListAsTheMockShowsIt()
    {
        var w = await World.Loaded();
        Assert.Equal(["Silent evening", "Jazz, newest first", "Road trip", "Chamber picks"], w.Playlists.Lists.Select(l => l.Name));
        // The first opens by itself, as the web UI's does.
        Assert.Equal("Silent evening", w.Playlists.Detail?.Name);
        Assert.Equal(["I. Allegro", "Harbour Lights", "Ebb", "Nocturne in Blue", "Glass Garden", "II. Adagio"], w.Playlists.Entries.Select(e => e.Title));
        var missing = w.Playlists.Entries[3];
        Assert.False(missing.Available);
        Assert.Equal("not found", missing.Chip);
        Assert.Equal("6 tracks, 33 min, 1 unavailable", w.Playlists.HeadFacts);
        Assert.StartsWith("Not found (1). They stay in the playlist", w.Playlists.MissingNote);
        // The track on show is marked in its line.
        Assert.True(w.Playlists.Entries[0].IsCurrent);
        var road = w.Playlists.Lists.Single(l => l.Name == "Road trip");
        Assert.Equal("2 unavailable", road.Unavailable);
        Assert.Equal(4, road.Covers.Count);
        Assert.StartsWith("Smart playlist, ", w.Playlists.Lists.Single(l => l.Name == "Jazz, newest first").Facts);
        Assert.StartsWith("TIDAL, 9 tracks", w.Playlists.Lists.Single(l => l.Name == "Chamber picks").Facts);
        // Qobuz is signed in: the missing line can be looked for there.
        Assert.Equal(["qobuz"], w.Playlists.FindOn);
    }

    [Fact]
    public async Task MovingALineSavesTheNewOrder()
    {
        var w = await World.Loaded();
        await w.Playlists.MoveByAsync(1, +1);
        Assert.Equal(["I. Allegro", "Ebb", "Harbour Lights"], w.Playlists.Entries.Take(3).Select(e => e.Title));
        var saved = w.Last("playlist_update").GetProperty("entries").EnumerateArray().Select(e => e.GetProperty("title").GetString()).ToList();
        Assert.Equal(["I. Allegro", "Ebb", "Harbour Lights", "Nocturne in Blue", "Glass Garden", "II. Adagio"], saved);
        // A drag of two lines to the end.
        await w.Playlists.MoveAsync([0, 1], 6);
        Assert.Equal(["Harbour Lights", "Nocturne in Blue", "Glass Garden", "II. Adagio", "I. Allegro", "Ebb"], w.Playlists.Entries.Select(e => e.Title));
        Assert.False(w.Playlists.Entries[0].CanUp);
        Assert.False(w.Playlists.Entries[^1].CanDown);
    }

    [Fact]
    public async Task ChangesGoOneAfterAnotherInTheOrderMade()
    {
        HeldWrites? held = null;
        var w = await World.Loaded(wrap: core => held = new HeldWrites(core));
        string id = w.Playlists.OpenId!;
        // Two quick removes: both show at once; the second waits for the first to be done.
        var first = w.Playlists.RemoveAsync(0);
        var second = w.Playlists.RemoveAsync(0);
        string[] shown = ["Ebb", "Nocturne in Blue", "Glass Garden", "II. Adagio"];
        Assert.Equal(shown, w.Playlists.Entries.Select(e => e.Title));
        Assert.Equal(1, held!.Waiting);
        // A look meanwhile (a marks event) doesn't draw the older order back.
        await w.Playlists.RefreshAsync();
        Assert.Equal(shown, w.Playlists.Entries.Select(e => e.Title));
        held.Release(0);
        await World.Until(() => held.Waiting == 1 && first.IsCompleted);
        Assert.Equal(shown, w.Playlists.Entries.Select(e => e.Title));
        held.Release(0);
        await Task.WhenAll(first, second);
        var saved = await w.Api.PlaylistAsync(id);
        Assert.Equal(shown, saved.Entries.Select(e => e.Title));
        Assert.Equal(shown, w.Playlists.Entries.Select(e => e.Title));
    }

    [Fact]
    public async Task AHeartKeepsTheLinesDrawn()
    {
        var w = await World.Loaded();
        var before = w.Playlists.Entries.ToList();
        var line = before.First(l => l.Markable && !l.IsFavorite);
        await w.Playlists.ToggleFavoriteAsync(line);
        await w.Playlists.RefreshAsync();
        Assert.True(line.IsFavorite);
        // (The same items: the list keeps its selection, focus and place.)
        Assert.Equal(before.Count, w.Playlists.Entries.Count);
        Assert.All(before.Zip(w.Playlists.Entries), p => Assert.Same(p.First, p.Second));
    }

    [Fact]
    public async Task EachPlaylistIsReadOncePerChange()
    {
        var w = await World.Loaded();
        // The first look read each playlist once (its covers, what can't play).
        Assert.Equal(w.Playlists.Lists.Count, w.Core.Asked.Where(a => a.Command == "playlist_get").Select(a => a.Args).Distinct().Count());
        int before = w.Count("playlist_get");
        await w.Playlists.RefreshAsync();
        await w.Playlists.RefreshAsync();
        // Looks again read only the playlist open (its page), not every playlist.
        Assert.Equal(before + 2, w.Count("playlist_get"));
        Assert.All(w.Playlists.Lists.Where(l => l.Summary.Count > 0 && !l.Summary.Smart), l => Assert.NotEmpty(l.Covers));
        // One changed elsewhere is read again; the rest aren't.
        var road = w.Playlists.Lists.Single(l => l.Name == "Road trip");
        await w.Playlists.RenameAsync(road.Id, "Long road");
        Assert.Contains(w.Core.Asked.Skip(before + 2), a => a.Command == "playlist_get" && a.Args.Contains(road.Id, StringComparison.Ordinal));
        Assert.NotEmpty(w.Playlists.Lists.Single(l => l.Name == "Long road").Covers);
    }

    [Fact]
    public void MovedKeepsWhatIsNotMoved()
    {
        Assert.Equal(["b", "a", "c"], PlaylistEdits.Moved(["a", "b", "c"], [0], 2));
        Assert.Equal(["c", "a", "b"], PlaylistEdits.Moved(["a", "b", "c"], [2], 0));
        Assert.Equal(["b", "d", "a", "c"], PlaylistEdits.Moved(["a", "b", "c", "d"], [1, 3], 0));
        Assert.Equal(["a", "b", "c"], PlaylistEdits.Moved(["a", "b", "c"], [1], 1));
    }

    [Fact]
    public async Task RemovingALineCanBeUndone()
    {
        var w = await World.Loaded();
        await w.Playlists.RemoveAsync(2);
        Assert.Equal("Removed “Ebb”", w.Playlists.UndoText);
        Assert.DoesNotContain("Ebb", w.Playlists.Entries.Select(e => e.Title));
        Assert.Equal(5, (await w.Api.PlaylistAsync(w.Playlists.OpenId!)).Entries.Count);
        await w.Playlists.PutBackAsync();
        Assert.Null(w.Playlists.Undo);
        Assert.Equal("Ebb", w.Playlists.Entries[2].Title);
        Assert.Equal("Ebb", (await w.Api.PlaylistAsync(w.Playlists.OpenId!)).Entries[2].Title);
    }

    [Fact]
    public async Task UndoGoesWithAnotherPlaylist()
    {
        var w = await World.Loaded();
        await w.Playlists.RemoveAsync(0);
        w.Open("Road trip");
        Assert.Null(w.Playlists.Undo);
        await w.Playlists.PutBackAsync();
        Assert.Equal(5, (await w.Api.PlaylistAsync(w.Playlists.Lists.Single(l => l.Name == "Silent evening").Id)).Entries.Count);
    }

    [Fact]
    public void PutBackLandsAtItsPlaceOrTheEnd()
    {
        var e = new PlaylistEntry { Title = "x" };
        var gone = new RemovedEntry("pl1", 5, e);
        Assert.Equal(["a", "x"], gone.PutBack([new PlaylistEntry { Title = "a" }]).Select(p => p.Title));
        Assert.Equal(["a", "x", "b"], new RemovedEntry("pl1", 1, e).PutBack([new() { Title = "a" }, new() { Title = "b" }]).Select(p => p.Title));
    }

    [Fact]
    public async Task PlayingSkipsWhatCantPlay()
    {
        var w = await World.Loaded();
        await w.Playlists.PlayAsync(4);
        var queue = w.Last("set_queue").GetProperty("paths").EnumerateArray().Select(p => p.GetString()).ToList();
        Assert.Equal(5, queue.Count);
        // Line 4 ("Glass Garden") is the queue's 4th: the line before it couldn't play.
        Assert.Equal(3, w.Last("set_queue").GetProperty("index").GetInt32());
        Assert.Equal(queue[3], w.Last("play_file").GetProperty("path").GetString());
        Assert.Equal("Glass Garden", w.Player.Label(queue[3]!));
    }

    [Fact]
    public async Task DeleteAsksFirst()
    {
        var w = await World.Loaded();
        string id = w.Playlists.OpenId!;
        await w.Playlists.DeleteAsync();
        Assert.True(w.Playlists.ConfirmDelete);
        Assert.Equal(0, w.Count("playlist_delete"));
        await w.Playlists.DeleteAsync();
        Assert.Equal(1, w.Count("playlist_delete"));
        Assert.DoesNotContain(w.Playlists.Lists, l => l.Id == id);
        Assert.Equal("Jazz, newest first", w.Playlists.Detail?.Name);
        Assert.False(w.Playlists.ConfirmDelete);
    }

    [Fact]
    public async Task RenameGoesToThePlaylistItWasTypedFor()
    {
        var w = await World.Loaded();
        string silent = w.Playlists.OpenId!;
        w.Open("Road trip");
        await w.Playlists.RenameAsync(silent, "  Quiet evening ");
        Assert.Equal("Quiet evening", (await w.Api.PlaylistAsync(silent)).Name);
        Assert.Equal("Road trip", w.Playlists.Detail?.Name);
        // Empty, or unchanged: nothing is sent.
        int before = w.Count("playlist_update");
        await w.Playlists.RenameAsync(silent, "   ");
        await w.Playlists.RenameAsync(silent, "Quiet evening");
        Assert.Equal(before, w.Count("playlist_update"));
    }

    [Fact]
    public void SmartRulesFollowTheField()
    {
        var rule = Smart.NewRule;
        Assert.Equal(new SmartRule { Field = "year", Op = "is", Value = "" }, Smart.WithField(rule, "year"));
        Assert.Equal(new SmartRule { Field = "added", Op = "withinDays", Value = "30" }, Smart.WithField(rule, "added"));
        Assert.Equal(new SmartRule { Field = "hiRes", Op = "isTrue", Value = "" }, Smart.WithField(rule with { Value = "x" }, "hiRes"));
        Assert.Equal(new SmartRule { Field = "quality", Op = "is", Value = "suspect" }, Smart.WithField(rule, "quality"));
        Assert.Equal(new SmartRule { Field = "rating", Op = "greater", Value = "3" }, Smart.WithField(rule, "rating"));
        // A text condition stays when the new field takes it.
        Assert.Equal(new SmartRule { Field = "artist", Op = "isNot", Value = "Fennel" }, Smart.WithField(rule with { Op = "isNot", Value = "Fennel" }, "artist"));
        // The stars only where they are on, or used already.
        Assert.DoesNotContain("rating", Smart.FieldsFor(false, []));
        Assert.Contains("rating", Smart.FieldsFor(false, [new SmartRule { Field = "rating", Op = "greater", Value = "3" }]));
        Assert.DoesNotContain("rating", Smart.SortsFor(false, "album"));
    }

    [Fact]
    public void SmartRulesAsSaved()
    {
        var saved = Smart.ToSave(false, [new SmartRule { Field = "genre", Op = "contains", Value = " " }, new SmartRule { Field = "hiRes", Op = "isTrue" }], "added", true, 0.2);
        Assert.False(saved.MatchAll);
        Assert.Equal(["hiRes"], saved.Rules.Select(r => r.Field));
        Assert.Equal(1, saved.Limit);
        Assert.Null(Smart.ToSave(true, [], "album", false, 50).Limit);
        Assert.Equal(100, Smart.ToSave(true, [], "album", true, null).Limit);
    }

    [Fact]
    public async Task ASmartPlaylistIsMadeFromItsRules()
    {
        var w = await World.Loaded();
        var draft = w.Playlists.NewSmart();
        Assert.Equal("Smart playlist", draft.Name);
        draft.Rows[0].SetField("artist");
        draft.Rows[0].SetValue("Fennel");
        draft.Add();
        draft.Rows[1].SetField("hiRes");
        draft.Rows[1].SetOp("isFalse");
        await w.Playlists.SaveSmartAsync(draft);
        Assert.True(w.Playlists.IsSmart);
        Assert.Equal("Smart playlist", w.Playlists.Detail?.Name);
        Assert.Equal(["Umbrellas", "City Rain", "Neon", "Puddles"], w.Playlists.Entries.Select(e => e.Title));
        // Its lines are picked, not moved or taken out.
        Assert.All(w.Playlists.Entries, e => Assert.False(e.CanUp || e.CanDown));
        await w.Playlists.RemoveAsync(0);
        Assert.Equal(4, w.Playlists.Entries.Count);
        // Edited: the same playlist, new rules.
        var edit = w.Playlists.EditSmart()!;
        edit.Rows[0].SetValue("Echo Field");
        await w.Playlists.SaveSmartAsync(edit);
        Assert.Equal("Smart playlist", w.Playlists.Detail?.Name);
        Assert.Equal(["Carrier", "Signal Path", "Phase", "Return"], w.Playlists.Entries.Select(e => e.Title));
    }

    [Fact]
    public async Task ThePickerAddsAndTakesOut()
    {
        var w = await World.Loaded();
        var allegro = w.Library.TrackOf(FakeLibrary.PlayerAlbum[0])!;
        await w.Playlists.PickAsync(PlaylistStore.EntriesOf([allegro]), allegro.Title);
        // Not the smart one; a tick where the track is in already.
        Assert.Equal(["Silent evening", "Road trip", "Chamber picks"], w.Playlists.PickRows!.Select(r => r.Name));
        Assert.True(w.Playlists.PickRows![0].Holds);
        Assert.False(w.Playlists.PickRows![1].Holds);
        await w.Playlists.PickIntoAsync(w.Playlists.PickRows![1]);
        Assert.Equal("Added to “Road trip”", w.Playlists.Said);
        Assert.Null(w.Playlists.Picking);
        // Again: the tick takes it out (the playlist changed last comes first now).
        await w.Playlists.PickAsync(PlaylistStore.EntriesOf([allegro]), allegro.Title);
        var road = w.Playlists.PickRows!.Single(r => r.Name == "Road trip");
        Assert.True(road.Holds);
        await w.Playlists.PickIntoAsync(road);
        Assert.Equal("Removed from “Road trip”", w.Playlists.Said);
        // The search over the names.
        await w.Playlists.PickAsync(PlaylistStore.EntriesOf([allegro]), allegro.Title);
        w.Playlists.PickQuery = "TRIP";
        Assert.Equal(["Road trip"], w.Playlists.PickRows!.Select(r => r.Name));
    }

    [Fact]
    public async Task TheQueueSavedAsANewPlaylist()
    {
        var w = await World.Loaded();
        await w.Playlists.PickAsync(w.Playlists.QueueEntries(), "Queue");
        await w.Playlists.PickCreateAsync("");
        Assert.Equal("Created “New playlist”", w.Playlists.Said);
        var made = w.Playlists.Lists.First();
        Assert.Equal("New playlist", made.Name);
        Assert.Equal(4, made.Summary.Count);
    }

    [Fact]
    public async Task TracksByPathAsThePlayerKnowsThem()
    {
        var w = await World.Loaded();
        var known = w.Playlists.QueueEntries()[0];
        var entries = w.Playlists.EntriesOfPaths([known.Uri!, "qobuz:track:404"]);
        Assert.Equal(known.Title, entries[0].Title);
        Assert.Equal("qobuz:track:404", entries[1].Uri);
        Assert.False(string.IsNullOrEmpty(entries[1].Title));
    }

    [Fact]
    public async Task APastedListIsImported()
    {
        var w = await World.Loaded();
        Assert.True(await w.Playlists.ImportTextAsync("Fennel - Umbrellas\nNobody - Nothing Here\nAda Marlow — Lanterns", ""));
        Assert.Equal("Imported playlist", w.Playlists.Detail?.Name);
        var report = Assert.Single(w.Playlists.Report!);
        Assert.Equal("“Imported playlist”: found 2 of 3 tracks.", report.Line);
        Assert.Equal("Not found (1)", report.MissingTitle);
        Assert.Equal(["Nobody – Nothing Here"], report.Missing);
        Assert.False(await w.Playlists.ImportTextAsync("   ", "x"));
    }

    [Fact]
    public async Task MissingLinesAreLookedForOnAService()
    {
        var w = await World.Loaded();
        w.Open("Road trip");
        await w.Playlists.FindMissingAsync("qobuz");
        Assert.Equal("Nothing found on Qobuz.", w.Playlists.Note);
        Assert.Equal("qobuz", w.Last("streaming_find_missing").GetProperty("service").GetString());
    }

    [Fact]
    public async Task ALineMovedWhileMissingOnesAreLookedForKeepsWhatWasFound()
    {
        HeldWrites? held = null;
        var w = await World.Loaded(wrap: core => held = new HeldWrites(core, "streaming_find_missing"));
        // A playlist whose second line is gone from the disk, and on Qobuz.
        var made = await w.Api.PlaylistCreateAsync("Gaps",
        [
            new PlaylistEntry { Uri = FakeLibrary.PlayerAlbum[0], Title = "I. Allegro" },
            new PlaylistEntry { Uri = @"D:\Gone\Aurora.flac", Title = "Aurora", Artist = "Clara Voss" },
            new PlaylistEntry { Uri = FakeLibrary.PlayerAlbum[1], Title = "II. Adagio" },
        ]);
        await w.Playlists.RefreshAsync();
        w.Open("Gaps");
        Assert.False(w.Playlists.Entries[1].Available);
        var find = w.Playlists.FindMissingAsync("qobuz");
        // While the look runs, the last line is moved to the top.
        var move = w.Playlists.MoveAsync([2], 0);
        Assert.Equal(["II. Adagio", "I. Allegro", "Aurora"], w.Playlists.Entries.Select(e => e.Title));
        held!.Release(0);
        await Task.WhenAll(find, move);
        var saved = await w.Api.PlaylistAsync(made.Id);
        Assert.Equal(["II. Adagio", "I. Allegro", "Aurora"], saved.Entries.Select(e => e.Title));
        // The track found stays in its line.
        Assert.Equal("qobuz", Streaming.ServiceOf(saved.Entries[2].Uri!));
    }

    [Fact]
    public async Task ALineRemovedWhileMissingOnesAreLookedForComesBackFound()
    {
        HeldWrites? held = null;
        var w = await World.Loaded(wrap: core => held = new HeldWrites(core, "streaming_find_missing"));
        var made = await w.Api.PlaylistCreateAsync("Gaps",
        [
            new PlaylistEntry { Uri = FakeLibrary.PlayerAlbum[0], Title = "I. Allegro" },
            new PlaylistEntry { Uri = @"D:\Gone\Aurora.flac", Title = "Aurora", Artist = "Clara Voss" },
            new PlaylistEntry { Uri = FakeLibrary.PlayerAlbum[1], Title = "II. Adagio" },
        ]);
        await w.Playlists.RefreshAsync();
        w.Open("Gaps");
        var find = w.Playlists.FindMissingAsync("qobuz");
        // The missing line taken out while the look runs, then put back.
        var remove = w.Playlists.RemoveAsync(1);
        var back = w.Playlists.PutBackAsync();
        held!.Release(0);
        await Task.WhenAll(find, remove, back);
        var saved = await w.Api.PlaylistAsync(made.Id);
        Assert.Equal(["I. Allegro", "Aurora", "II. Adagio"], saved.Entries.Select(e => e.Title));
        // It comes back as found, not as it was when taken out.
        Assert.Equal("qobuz", Streaming.ServiceOf(saved.Entries[1].Uri!));
    }

    [Fact]
    public async Task PlaylistChangesReachTheCoreWithoutTheUiThread()
    {
        // At close the UI thread is busy closing: the changes still asked for go out all the same.
        var core = new FakeBackend(FakeScene.BitPerfect, new ManualTime());
        var api = new PlayerApi(core);
        var ui = new StalledDispatcher();
        var settings = new UiSettings(core.UiSettingsValues());
        var player = new PlayerStore(api, settings, Texts.English, ui);
        var library = new LibraryStore(api, player, settings, ui);
        var streaming = new StreamingStore(api, player, settings, ui);
        var playlists = new PlaylistStore(api, player, library, streaming, ui);
        var made = await api.PlaylistCreateAsync("Late", []);
        _ = playlists.RenameAsync(made.Id, "Kept");
        var flushed = playlists.FlushAsync();
        Assert.Same(flushed, await Task.WhenAny(flushed, Task.Delay(TimeSpan.FromSeconds(5), TestContext.Current.CancellationToken)));
        Assert.Equal("Kept", (await api.PlaylistAsync(made.Id)).Name);
    }

    /// <summary>A UI thread that never gets to what is posted to it (busy closing).</summary>
    private sealed class StalledDispatcher : IUiDispatcher
    {
        public bool HasThreadAccess => false;

        public void Post(Action action)
        {
        }
    }

    [Fact]
    public async Task RussianAndArabicWords()
    {
        var ru = await World.Loaded(strings: Texts.Russian);
        Assert.Equal("1 недоступно", ru.Playlists.HeadFacts.Split(", ").Last());
        var ar = await World.Loaded(strings: Texts.Arabic);
        Assert.Contains("٦", ar.Playlists.HeadFacts);
    }
}

public sealed class LyricsTests
{
    private static readonly IReadOnlyList<LyricsLine> Timed =
    [
        new() { Time = 0, Text = "" },
        new() { Time = 10, Text = "one" },
        new() { Time = 20, Text = "two" },
        new() { Time = 30, Text = "three" },
    ];

    [Fact]
    public void TheLineSungAtAPosition()
    {
        Assert.Equal(-1, LyricsTiming.LineAt([new() { Time = 5, Text = "a" }], 4));
        Assert.Equal(0, LyricsTiming.LineAt(Timed, 3));
        Assert.Equal(1, LyricsTiming.LineAt(Timed, 10));
        // A line comes a little early: the eye gets there as the voice does.
        Assert.Equal(2, LyricsTiming.LineAt(Timed, 19.9));
        Assert.Equal(1, LyricsTiming.LineAt(Timed, 19.8));
        Assert.Equal(3, LyricsTiming.LineAt(Timed, 500));
        // Untimed lyrics: none is sung.
        Assert.Equal(-1, LyricsTiming.LineAt([new() { Text = "a" }], 100));
    }

    [Fact]
    public void ThePositionRunsOnAMomentAtMost()
    {
        Assert.Equal(10.25, LyricsTiming.Position(10, 0.25, true));
        Assert.Equal(10.6, LyricsTiming.Position(10, 3, true), 6);
        Assert.Equal(10, LyricsTiming.Position(10, 3, false));
    }

    [Fact]
    public void ALongIntroGetsABreakFirst()
    {
        var late = new Lyrics { Synced = true, Lines = [new() { Time = 12, Text = "a" }] };
        Assert.Equal([null, "a"], LyricsTiming.Rows(late).Select(r => r.Text.Length == 0 ? null : r.Text));
        var early = new Lyrics { Synced = true, Lines = [new() { Time = 3, Text = "a" }] };
        Assert.Single(LyricsTiming.Rows(early));
        Assert.True(LyricsTiming.IsRightToLeft("  سلام world"));
        Assert.False(LyricsTiming.IsRightToLeft("hello سلام"));
    }

    [Fact]
    public async Task TheMockSongFollowsThePlayback()
    {
        var w = await World.Loaded();
        Assert.False(w.Lyrics.Showing);
        Assert.Equal(0, w.Count("lyrics") - (w.Player.HasLyrics ? 1 : 1));
        w.Lyrics.Toggle();
        Assert.True(w.Lyrics.Showing);
        Assert.True(w.Settings.Bool("lyrics", false));
        Assert.Equal(LyricsPhase.Done, w.Lyrics.Phase);
        Assert.Equal("From the .lrc file", w.Lyrics.SourceText);
        // The position the stand-in starts at, 1:17: the fourth line (after the intro's break).
        // Who hears of the line sung (the view, which paints at once) finds the rows already so.
        string? currentWhenTold = null;
        w.Lyrics.PropertyChanged += (_, e) =>
        {
            if (e.PropertyName == nameof(LyricsStore.Active))
            {
                currentWhenTold = w.Lyrics.Rows.SingleOrDefault(r => r.IsCurrent)?.Text;
            }
        };
        Assert.True(w.Lyrics.Tick());
        Assert.Equal("Count to the downbeat, breathe in and begin", currentWhenTold);
        Assert.Equal("Count to the downbeat, breathe in and begin", w.Lyrics.Rows[w.Lyrics.Active].Text);
        Assert.True(w.Lyrics.Rows[1].IsPast);
        // A line pressed plays from it.
        await w.Lyrics.SeekToAsync(w.Lyrics.Rows[6]);
        Assert.Equal(99.5, w.Last("seek").GetProperty("seconds").GetDouble());
        // LRCLIB was never asked: the switch is off.
        Assert.All(w.Core.Asked.Where(a => a.Command == "lyrics"), a => Assert.Contains("\"online\":false", a.Args));
    }

    [Fact]
    public async Task UntimedNoneAndOffline()
    {
        var w = await World.Loaded();
        w.Lyrics.SetOn(true);
        await w.Player.PlayIndexAsync(1);
        Assert.Equal("From the file's tags, not timed to the music", w.Lyrics.SourceText);
        Assert.False(w.Lyrics.Tick());
        await w.Player.PlayIndexAsync(2);
        Assert.Null(w.Lyrics.Lyrics);
        Assert.True(w.Lyrics.OffersOnline);
        Assert.Equal("Add them to the file's tags, or put an .lrc file with the same name next to it.", w.Lyrics.NoneHelp);
        // "Search online" is the settings' switch: LRCLIB is asked, and can't be reached.
        w.Lyrics.SearchOnline();
        Assert.True(w.SettingsPage.LyricsOnline);
        Assert.Equal(LyricsPhase.Failed, w.Lyrics.Phase);
        Assert.Contains("\"online\":true", w.Core.Asked.Last(a => a.Command == "lyrics").Args);
        int asked = w.Count("lyrics");
        w.Lyrics.Retry();
        Assert.Equal(asked + 1, w.Count("lyrics"));
        await w.Player.PlayIndexAsync(3);
        Assert.Null(w.Lyrics.Lyrics);
        Assert.False(w.Lyrics.OffersOnline);
        Assert.StartsWith("Neither the file nor LRCLIB has them.", w.Lyrics.NoneHelp);
    }

    [Fact]
    public async Task FoundOnceShownAtOnce()
    {
        var w = await World.Loaded();
        w.Lyrics.SetOn(true);
        int asked = w.Count("lyrics");
        w.Lyrics.SetOn(false);
        w.Lyrics.SetOn(true);
        Assert.Equal(asked, w.Count("lyrics"));
    }
}

public sealed class QualityTests
{
    private static QualityReport Report(string kind, double? cutoff = null, bool wall = false, int rate = 96_000, double secs = 200) =>
        new() { Verdict = new QualityVerdict { Kind = kind }, SampleRate = rate, CutoffHz = cutoff, Wall = wall, AnalysedSecs = secs, Spectrum = [-60, -70, -150] };

    [Fact]
    public void VerdictsAsTheyAreSaid()
    {
        var s = Texts.English;
        Assert.Equal("Nothing above 22.2 kHz: this 96 kHz file was made from a CD-quality one (44.1 or 48 kHz). It sounds the same as that file and only takes more space.",
            s.VerdictText(Report("upsampled", 22_200, wall: true)));
        Assert.Equal("q.d.mirror", Quality.Detail(Report("upsampled", 24_000)).Key);
        Assert.Equal("q.d.genuineFull", Quality.Detail(Report("genuine")).Key);
        Assert.Equal("q.d.genuineHigh", Quality.Detail(Report("genuine", 38_000)).Key);
        Assert.Equal("q.d.genuineFade", Quality.Detail(Report("genuine", 19_000)).Key);
        Assert.Equal("q.d.short", Quality.Detail(Report("inconclusive", secs: 2)).Key);
        Assert.Equal("q.d.wallAmbiguous", Quality.Detail(Report("inconclusive", 19_000, wall: true)).Key);
        Assert.Equal("q.d.gradualLow", Quality.Detail(Report("inconclusive", 19_000)).Key);
    }

    [Fact]
    public void SeverityAndBadges()
    {
        Assert.Equal(VerdictSeverity.Success, Quality.SeverityOf("genuine"));
        Assert.All(new[] { "upsampled", "fromLossy", "padded" }, k => Assert.Equal(VerdictSeverity.Warning, Quality.SeverityOf(k)));
        Assert.All(new[] { "lossy", "dsd", "inconclusive" }, k => Assert.Equal(VerdictSeverity.Informational, Quality.SeverityOf(k)));
        Assert.Equal(BadgeTone.Suspect, Quality.ToneOf("padded"));
        Assert.Equal(BadgeTone.Ok, Quality.ToneOf("genuine"));
        Assert.Equal(BadgeTone.Open, Quality.ToneOf("lossy"));
    }

    [Fact]
    public void TheAlbumSummary()
    {
        var s = Texts.English;
        Assert.Equal("Upsampled (2), Looks genuine (1)", s.QualitySummary([Report("genuine"), Report("upsampled"), Report("upsampled")]));
        Assert.Equal("Looks genuine", s.QualitySummary([Report("genuine"), Report("genuine")]));
        Assert.True(Quality.AlbumChecked(["a"], new Dictionary<string, QualityReport> { ["a"] = Report("genuine") }, new Dictionary<string, Dynamics> { ["a"] = new() }));
        Assert.False(Quality.AlbumChecked(["a"], new Dictionary<string, QualityReport> { ["a"] = Report("genuine") }, new Dictionary<string, Dynamics>()));
        Assert.False(Quality.AlbumChecked([], new Dictionary<string, QualityReport>(), new Dictionary<string, Dynamics>()));
    }

    [Fact]
    public void TheChartsGeometry()
    {
        var chart = new SpectrumChart(572, Report("upsampled", 22_200, wall: true));
        Assert.Equal(210, chart.Height);
        Assert.Equal(-60, chart.Top);
        Assert.Equal(-180, chart.Bottom);
        Assert.Equal(10_000, chart.XStep);
        Assert.Equal([0, 10_000, 20_000, 30_000, 40_000], chart.XTicks);
        Assert.Equal([-60, -90, -120, -150, -180], chart.YTicks);
        Assert.True(chart.ShowsCd);
        Assert.Equal(22_200, chart.Cutoff);
        Assert.Equal(SpectrumChart.PadL, chart.X(0));
        Assert.Equal(chart.Width - SpectrumChart.PadR, chart.X(48_000), 6);
        // A CD's file: no CD line; a gentle fade: no cutoff marker.
        var cd = new SpectrumChart(300, Report("genuine", 19_000, rate: 44_100));
        Assert.False(cd.ShowsCd);
        Assert.Null(cd.Cutoff);
        Assert.Equal(160, cd.Height);
    }

    [Fact]
    public async Task TheAlbumPageChecksAndSaysSo()
    {
        var w = await World.Loaded();
        // Strings in Winter was checked before: shown, not checked again.
        var winter = w.Library.Shelf.Single(a => a.Title == "Strings in Winter");
        w.Library.Open(winter);
        await w.Library.QualityLoadedAsync();
        Assert.Equal("Looks genuine (4), Upsampled (1)", w.Library.QualityText);
        Assert.False(w.Library.CanCheckQuality);
        Assert.Equal(0, w.Count("quality_check"));
        Assert.Equal(BadgeTone.Suspect, w.Library.AlbumTracks[1].QualityTone);
        // Another album: checked on request, with its progress.
        var rain = w.Library.Shelf.Single(a => a.Title == "City Rain");
        w.Library.Open(rain);
        await w.Library.QualityLoadedAsync();
        Assert.True(w.Library.CanCheckQuality);
        Assert.Null(w.Library.QualityText);
        Assert.False(w.Library.HasQualityText);
        Assert.Equal("Check quality", w.Library.CheckLabel);
        var said = new List<string?>();
        var labels = new List<string>();
        w.Library.PropertyChanged += (_, e) =>
        {
            said.Add(e.PropertyName);
            if (e.PropertyName == nameof(LibraryStore.CheckLabel))
            {
                labels.Add(w.Library.CheckLabel);
            }
        };
        await w.Library.CheckQualityAsync();
        Assert.Equal(4, w.Count("quality_check"));
        Assert.Null(w.Library.QualityProgress);
        // (The key's words are a plain value: "Checking 4 of 4…" can't stay on it once the check ends.)
        Assert.Contains(labels, l => l.StartsWith("Checking", StringComparison.Ordinal));
        Assert.Equal("Check quality", labels[^1]);
        Assert.Equal("Check quality", w.Library.CheckLabel);
        Assert.Equal("Looks genuine", w.Library.QualityText);
        Assert.True(w.Library.HasQualityText);
        Assert.Equal("Quality: Looks genuine", w.Library.QualityLine);
        Assert.Equal("City Rain", w.Library.OpenTitle);
        Assert.Equal("Cover of City Rain", w.Library.OpenCoverName);
        Assert.False(w.Library.CanCheckQuality);
        Assert.NotNull(w.Library.QualityOf(w.Library.AlbumTracks[0]));
    }
}

public sealed class AbxTests
{
    [Fact]
    public void ThePValueAsTheCoreComputesIt()
    {
        Assert.Equal(1, Abx.PValue(0, 16));
        Assert.Equal(Math.Pow(0.5, 16), Abx.PValue(16, 16), 12);
        // 12 of 16: 2517 / 65536.
        Assert.Equal(2517 / 65536.0, Abx.PValue(12, 16), 12);
        Assert.Equal(0.5, Abx.PValue(1, 1), 12);
        Assert.Equal(1, Abx.PValue(3, 0));
        Assert.Equal("Guessing does at least this well 3.8% of the time.", Texts.English.AbxChance(Abx.PValue(12, 16)));
        Assert.Equal("Guessing does at least this well 0.0015% of the time.", Texts.English.AbxChance(Abx.PValue(16, 16)));
    }

    [Fact]
    public void TheDialogsSteps()
    {
        var v = new AbxView();
        Assert.False(v.Ready);
        Assert.Null(v.Listen(AbxWhich.B));
        v = v.PreparedWith(new AbxInfo { Prepared = new AbxPrepared { Seconds = 30 }, Trials = 12 });
        Assert.True(v.Ready);
        Assert.Equal(12, v.Total);
        var listening = v.Listen(AbxWhich.X)!;
        Assert.True(listening.Busy);
        Assert.Null(listening.Listen(AbxWhich.A));
        v = listening.Listened();
        v = v.Answer()!.Answered(new AbxProgress { Done = 1, Total = 12 });
        Assert.False(v.ChoosesTrials);
        Assert.False(new AbxView().PreparedWith(new AbxInfo { Prepared = new AbxPrepared { Identical = true } }).Ready);
        Assert.False(v.Failed(new EngineError { Code = "other" }).Ready);
    }

    [Fact]
    public void TheNotesInTheirOrder()
    {
        var processing = new AbxPrepared { Rate = 192_000, A = new() { Rate = 192_000 }, B = new() { Rate = 192_000 }, Seconds = 251 };
        Assert.Equal(["abx.n.processing", "abx.n.matched", "abx.n.fade"], Abx.Notes(AbxKind.Processing, processing).Select(n => n.Key));
        var files = new AbxPrepared { Rate = 96_000, A = new() { Rate = 96_000, GainDb = -0.8 }, B = new() { Rate = 44_100, Resampled = true }, OffsetMs = 212, Seconds = 60, Shortened = true };
        Assert.Equal(["abx.n.rate", "abx.n.gain", "abx.n.offset", "abx.n.short", "abx.n.fade"], Abx.Notes(AbxKind.Files, files).Select(n => n.Key));
        var s = Texts.English;
        Assert.Equal("B starts 212 ms later. The two were lined up to the sample.", s.AbxNoteText(Abx.Notes(AbxKind.Files, files)[2]));
        var filters = new AbxPrepared { Rate = 352_800, A = new() { Rate = 44_100, GainDb = -0.3 }, B = new() { Rate = 44_100, Filter = new AbxFilter { Kind = "linear", Taps = 1_048_576 } } };
        Assert.Equal("Both versions are this track resampled from 44.1 to 352.8 kHz. A: standard filter. B: Linear phase, 1M.", s.AbxNoteText(Abx.Notes(AbxKind.Filters, filters)[0]));
    }

    [Fact]
    public async Task ATestFromStartToResult()
    {
        var w = await World.Loaded();
        var was = w.Player.Interruption();
        Assert.NotNull(was);
        await w.Abx.StartAsync(new AbxRequest(AbxKind.Processing, FakeLibrary.PlayerAlbum[0], "I. Allegro"));
        Assert.True(w.Player.InBlindTest);
        Assert.False(w.Player.CanMark);
        Assert.True(w.Abx.View.Ready);
        Assert.Equal("processing", w.Last("abx_start").GetProperty("kind").GetString());
        await w.Abx.SetTrialsAsync(8);
        Assert.Equal(8, w.Abx.View.Total);
        await w.Abx.ListenAsync(AbxWhich.X);
        Assert.Equal(AbxWhich.X, w.Abx.View.Listening);
        Assert.Equal("x", w.Last("abx_listen").GetProperty("which").GetString());
        // Always right: X's side is the stand-in's to tell (the dots never say).
        for (int i = 0; i < 8; i++)
        {
            await w.Abx.AnswerAsync(isA: w.Core.AbxXIsA!.Value);
            if (i < 7)
            {
                Assert.Null(w.Abx.View.Result);
                Assert.Equal(i + 1, w.Abx.View.Done);
            }
        }
        var result = w.Abx.View.Result!;
        Assert.Equal(8, result.Correct);
        Assert.True(result.Heard);
        Assert.Equal(Abx.PValue(8, 8), result.P, 12);
        // The trial count is settled once answered.
        await w.Abx.SetTrialsAsync(16);
        Assert.Equal(8, w.Abx.View.Total);
        await w.Abx.AgainAsync();
        Assert.Null(w.Abx.View.Result);
        Assert.Equal(0, w.Abx.View.Done);
        // Closed: the test stops, the player is given back and plays on from where it was.
        int plays = w.Count("play_file");
        await w.Abx.CloseAsync();
        Assert.False(w.Player.InBlindTest);
        Assert.Equal(1, w.Count("abx_stop"));
        Assert.Equal(plays + 1, w.Count("play_file"));
        Assert.Equal(was!.Position, w.Last("play_file").GetProperty("startAt").GetDouble(), 0.5);
    }

    [Fact]
    public async Task AStartStillOpeningNeverBeginsOverABlindTest()
    {
        SlowCore? slow = null;
        var w = await World.Loaded(wrap: core => slow = new SlowCore(core));
        slow!.Held.Add("play_file");
        int plays = w.Core.Plays;
        var start = w.Player.PlayPathsAsync([@"C:\Music\Near\01 Uno.flac"], 0);
        await w.Abx.StartAsync(new AbxRequest(AbxKind.Processing, FakeLibrary.PlayerAlbum[0], "I. Allegro"));
        Assert.True(w.Player.InBlindTest);
        Assert.False(w.Player.Loading);
        // The file opens at last: it doesn't begin over the test's sound, and says nothing.
        await slow.ReleaseAsync();
        await start;
        Assert.Equal(plays, w.Core.Plays);
        Assert.True(w.Player.InBlindTest);
        Assert.False(w.Player.Loading);
        Assert.Null(w.Player.Error);
    }

    [Fact]
    public void ResumingAsThePageDoes()
    {
        var was = new Interrupted("a", 1, 30, false);
        Assert.True(Abx.ResumeAfter(was, ["x", "a"], active: false));
        Assert.False(Abx.ResumeAfter(was, ["x", "a"], active: true));
        Assert.False(Abx.ResumeAfter(was, ["a", "x"], active: false));
        Assert.False(Abx.ResumeAfter(null, ["a"], active: false));
    }

    [Fact]
    public void WhatCanBeTested()
    {
        Assert.True(Abx.CanTestProcessing("C:\\a.flac", "Living room", DspSettings.Defaults));
        Assert.False(Abx.CanTestProcessing("C:\\a.flac", null, DspSettings.Defaults));
        Assert.False(Abx.CanTestProcessing("qobuz:track:1", "Living room", DspSettings.Defaults));
        Assert.True(Abx.CanTestFilter("C:\\a.flac", new Signal { UpsampleFilter = UpsampleFilter.Linear }));
        Assert.False(Abx.CanTestFilter("C:\\a.flac", new Signal { UpsampleFilter = UpsampleFilter.Linear, DsdOut = 256 }));
        Assert.False(Abx.CanTestFilter("C:\\a.flac", new Signal()));
    }
}

public sealed class StreamingTests
{
    [Fact]
    public async Task SignedInToQobuzWithItsFavourites()
    {
        var w = await World.Loaded();
        Assert.True(w.Streaming.Available);
        Assert.True(w.Streaming.SignedIn);
        Assert.Equal(["qobuz"], w.Streaming.SignedInServices);
        Assert.Equal("up to 24/192", w.Streaming.QualityText);
        Assert.Equal("listener@example.com", w.Streaming.AccountLine);
        // Nothing is asked of a service before the section is opened.
        Assert.Equal(0, w.Core.Asked.Count(a => a.Command.StartsWith("streaming_", StringComparison.Ordinal) && a.Command != "streaming_status"));
        w.Streaming.PickTab(StreamTab.Favorites);
        Assert.Equal(10, w.Streaming.AlbumTiles.Count);
        Assert.Equal("10 albums, Qobuz", w.Streaming.HeadingFacts);
        Assert.Equal("Favourite albums", w.Streaming.Heading);
        Assert.Equal(("Northern Light", "Clara Voss", "24/96"), (w.Streaming.AlbumTiles[0].Title, w.Streaming.AlbumTiles[0].Artist, w.Streaming.AlbumTiles[0].Badge));
        Assert.Equal("favorites", w.Settings.String("stream.tab", ""));
    }

    [Fact]
    public async Task AnotherServiceSignedOut()
    {
        var w = await World.Loaded();
        w.Streaming.PickTab(StreamTab.Favorites);
        w.Streaming.PickService("tidal");
        Assert.False(w.Streaming.SignedIn);
        Assert.Null(w.Streaming.Favorites);
        Assert.Empty(w.Streaming.AlbumTiles);
        Assert.Equal("tidal", w.Settings.String("stream.service", ""));
        // Signed in (the stand-in lets the listener in by itself: no page).
        await w.Streaming.SignInAsync();
        Assert.True(w.Streaming.SignedIn);
        Assert.False(w.Streaming.SigningIn);
        Assert.Null(w.Streaming.Login);
        Assert.Equal(["qobuz", "tidal"], w.Streaming.SignedInServices);
        await w.Streaming.SignOutAsync();
        Assert.False(w.Streaming.SignedIn);
    }

    [Fact]
    public async Task SearchOpenAndPlay()
    {
        var w = await World.Loaded();
        w.Streaming.SetVisible(true);
        w.Streaming.Query = "snow";
        await w.Streaming.SearchAsync();
        var album = Assert.Single(w.Streaming.Results!.Albums);
        Assert.Equal("First Snow", album.Title);
        var said = new List<string?>();
        w.Streaming.PropertyChanged += (_, e) => said.Add(e.PropertyName);
        await w.Streaming.OpenAlbumAsync(album);
        Assert.Equal("First Snow", w.Streaming.Open?.Album?.Title);
        Assert.True(w.Streaming.IsOpen);
        Assert.Equal("Qobuz 24/192", w.Streaming.OpenBadge);
        await w.Streaming.PlayAsync(w.Streaming.Open!.Tracks, 1);
        var queue = w.Last("set_queue").GetProperty("paths").EnumerateArray().Select(p => p.GetString()).ToList();
        Assert.All(queue, p => Assert.StartsWith("qobuz:track:", p));
        Assert.Equal(1, w.Last("set_queue").GetProperty("index").GetInt32());
        Assert.Equal("Frost", w.Player.Label(queue[1]!));
        Assert.Equal("First Snow", w.Streaming.OpenTitle);
        Assert.True(w.Streaming.HasOpenArtist);
        Assert.False(w.Streaming.OpenIsPlaylist);
        said.Clear();
        w.Streaming.Back();
        Assert.Null(w.Streaming.Open);
        // (The page's bindings hear of it going as plain values: a value gone back to none isn't passed on to a function.)
        Assert.False(w.Streaming.IsOpen);
        Assert.Equal("", w.Streaming.OpenTitle);
        Assert.False(w.Streaming.HasOpenArtist);
        Assert.Contains(nameof(StreamingStore.IsOpen), said);
        Assert.Contains(nameof(StreamingStore.OpenTitle), said);
    }

    [Fact]
    public async Task APlaylistSavedToMine()
    {
        var w = await World.Loaded();
        w.Streaming.PickTab(StreamTab.Playlists);
        var focus = w.Streaming.Playlists!.First(p => p.Name == "Sunday Morning");
        await w.Streaming.ImportPlaylistAsync(focus);
        Assert.Equal("“Sunday Morning” is now in Library → Playlists (5 tracks).", w.Streaming.Note);
        await w.Playlists.RefreshAsync();
        Assert.Equal("Sunday Morning", w.Playlists.Lists[0].Name);
    }

    [Fact]
    public async Task ACopyFinishedAfterASwitchIsntSaidOverTheOtherService()
    {
        HeldWrites? held = null;
        var w = await World.Loaded(wrap: core => held = new HeldWrites(core, "streaming_import_playlist"));
        w.Streaming.PickTab(StreamTab.Playlists);
        var focus = w.Streaming.Playlists!.First(p => p.Name == "Sunday Morning");
        var saving = w.Streaming.ImportPlaylistAsync(focus);
        await World.Until(() => held!.Waiting == 1);
        w.Streaming.PickService("tidal");
        held!.Release(0);
        Assert.NotNull(await saving);
        Assert.Null(w.Streaming.Note);
        Assert.Null(w.Streaming.Error);
    }

    [Fact]
    public async Task ABuildWithoutTheServices()
    {
        var core = new FakeBackend(FakeScene.BitPerfect, new ManualTime()) { StreamingAvailable = false };
        var api = new PlayerApi(core);
        var settings = new UiSettings(core.UiSettingsValues());
        var player = new PlayerStore(api, settings, Texts.English, InlineDispatcher.Instance);
        var streaming = new StreamingStore(api, player, settings, InlineDispatcher.Instance);
        await streaming.LoadAsync();
        Assert.False(streaming.Available);
        Assert.Empty(streaming.SignedInServices);
    }

    [Fact]
    public void TheSignInPagesRule()
    {
        var rule = new SignInRule(new LoginPage { Url = "https://example.invalid/login", Redirect = "http://localhost:1/done" });
        Assert.Equal((null, true), rule.Navigation("https://example.invalid/next"));
        Assert.Equal(("http://localhost:1/done?code=1", false), rule.Navigation("http://localhost:1/done?code=1"));
        // Once: a second redirect, or closing the page after it, sends nothing.
        Assert.Equal((null, false), rule.Navigation("http://localhost:1/done?code=2"));
        Assert.False(rule.Closed());
        var closed = new SignInRule(new LoginPage { Url = "x", Redirect = "http://localhost:1/done" });
        Assert.True(closed.Closed());
        Assert.False(closed.Closed());
    }
}
