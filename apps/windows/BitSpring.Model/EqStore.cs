using System.ComponentModel;
using CommunityToolkit.Mvvm.ComponentModel;

namespace BitSpring.Model;

/// <summary>
/// The Equalizer section's brain (Equalizer.svelte's script; the Apple app's EqStore.swift): the
/// preset the picked output shows, the draft being edited with its undo history, every command,
/// and the headphone picker's and the paste dialog's calls. Its own store beside
/// <see cref="PlayerStore"/>: the editor's state (the draft, the band selected, the undo steps, a
/// save in flight) is the section's business, but it must outlive the page (the section left and
/// come back to). The EQ state itself stays the player's (<see cref="PlayerStore.EqState"/>), so
/// the title bar and the Enhancers panel follow every change at once
/// (<see cref="PlayerStore.EqChanged"/>).
/// </summary>
/// <remarks>
/// Edits apply as they happen and are written when a gesture ends: <see cref="Edit"/> with
/// <c>final</c> false sends <c>eq_save</c> without a write (the engine plays it, the disk is left
/// alone); <c>final</c> true writes it and makes an undo step. One save is in flight at a time:
/// what comes meanwhile waits, the latest of each preset only, so a dragged band never floods
/// the core and the sound follows the mouse as fast as the core takes it (the web's throttle,
/// which has no timer). A typed field commits when it is left or submitted, a drag when the
/// button is let go; a preset left mid-gesture (another output picked) is written as it was
/// heard, so switching output or preset loses nothing. While a save of the draft's preset is on
/// its way or waits, another command's answer (which may predate it) doesn't overwrite the
/// draft: it is set from the core again once the saves are answered. Used on the UI thread, as
/// the player.
/// </remarks>
public sealed partial class EqStore : ObservableObject
{
    /// <summary>How long Delete waits for the second press.</summary>
    public static readonly TimeSpan ConfirmFor = TimeSpan.FromSeconds(3);

    private readonly PlayerApi api;
    private readonly IUiDispatcher ui;
    private readonly TimeProvider time;

    private string? draftOf;
    /// <summary>The draft as of the last undo step.</summary>
    private EqPreset? @base;
    private CancellationTokenSource? confirmTimer;

    private sealed record Pending(string? Id, EqPreset Preset, bool Persist, string? Target);

    /// <summary>The save on its way to the core; null: none.</summary>
    private Pending? sending;
    /// <summary>The saves waiting for it, one per preset (the latest of each), in the order first asked.</summary>
    private readonly List<Pending> queued = [];
    private Task pushing = Task.CompletedTask;
    /// <summary>The core's answer to the save on its way (completes off the UI thread: a quit can wait for it).</summary>
    private Task sendingCall = Task.CompletedTask;
    /// <summary>Presets deleted: a save for one would make it again.</summary>
    private readonly HashSet<string> deleted = [];
    /// <summary>A command answered while the draft's preset had a save pending: the draft is set again when they are all answered.</summary>
    private bool syncLater;
    /// <summary>A gesture's latest edit, heard but not written yet (its preset's id with it); null: none.</summary>
    private (string? Id, EqPreset Preset)? unwritten;

    public EqStore(PlayerApi api, PlayerStore player, IUiDispatcher ui, TimeProvider? time = null)
    {
        this.api = api;
        Player = player;
        this.ui = ui;
        this.time = time ?? TimeProvider.System;
        Past = [];
        Future = [];
        player.PropertyChanged += OnPlayerChanged;
    }

    public PlayerStore Player { get; }

    // MARK: Whose EQ, which preset

    /// <summary>The core's EQ state (the player keeps it, for the summaries elsewhere).</summary>
    public EqState? Eqs => Player.EqState;

    /// <summary>The output picked: whose EQ the section shows and sets. Empty: no output at all.</summary>
    public string Device => Player.Selected;

    /// <summary>Its settings key: what its EQ is kept under.</summary>
    public string DeviceKey => Player.SelectedKey;

    /// <summary>The uid to hand the core; null when there is no output at all.</summary>
    private string? Target => Device.Length == 0 ? null : Device;

    /// <summary>The output's name as the list has it, else as last seen (null: not known).</summary>
    public string? DeviceName =>
        Player.Devices.FirstOrDefault(d => d.Uid == Device)?.Name ?? Player.DspDeviceName ?? (Device.Length == 0 ? null : Device);

    /// <summary>The preset the editor shows: the one this output plays, else the one it played last, else the one chosen last anywhere.</summary>
    public string? EditId => Eqs is { } s ? EqMath.EditId(s, DeviceKey) : null;

    public StoredPreset? Editing => Eqs?.Preset(EditId);

    /// <summary>The preset shown is this output's: the EQ switch, kept through its Bit-perfect mode.</summary>
    public bool Bound => Eqs is { } s && EqMath.Heard(s, DeviceKey);

    /// <summary>The preset shown plays on this output: not in its Bit-perfect mode, which passes the EQ by (Compare means nothing then).</summary>
    public bool Heard => Bound && !Player.BitPerfectModeOn;

    /// <summary>Compare is on (and only means something while the preset is heard).</summary>
    public bool Bypass => Eqs?.Bypass ?? false;

    // MARK: The editor

    /// <summary>The preset as edited: shown at once, sent as it changes. Null: no presets at all.</summary>
    [ObservableProperty]
    public partial EqPreset? Draft { get; private set; }

    /// <summary>The undo and redo steps (each a whole preset, the newest last in <see cref="Past"/>).</summary>
    [ObservableProperty]
    public partial IReadOnlyList<EqPreset> Past { get; private set; }

    [ObservableProperty]
    public partial IReadOnlyList<EqPreset> Future { get; private set; }

    /// <summary>The band selected (its index); null: none.</summary>
    [ObservableProperty]
    public partial int? SelectedBand { get; set; }

    /// <summary>± dB the curve shows.</summary>
    [ObservableProperty]
    public partial int Range { get; set; } = 12;

    /// <summary>The last command's failure.</summary>
    [ObservableProperty]
    public partial EngineError? Error { get; set; }

    [ObservableProperty]
    public partial EqNote? Note { get; private set; }

    /// <summary>Delete asks once ("Delete?") for 3 seconds.</summary>
    [ObservableProperty]
    public partial bool ConfirmDelete { get; private set; }

    public bool CanUndo => Past.Count > 0;

    public bool CanRedo => Future.Count > 0;

    partial void OnPastChanged(IReadOnlyList<EqPreset> value) => OnPropertyChanged(nameof(CanUndo));

    partial void OnFutureChanged(IReadOnlyList<EqPreset> value) => OnPropertyChanged(nameof(CanRedo));

    private void OnPlayerChanged(object? sender, PropertyChangedEventArgs e)
    {
        if (e.PropertyName == nameof(PlayerStore.BitPerfectModeOn))
        {
            OnPropertyChanged(nameof(Heard));
        }
        else if (e.PropertyName is nameof(PlayerStore.EqState) or nameof(PlayerStore.Selected) or nameof(PlayerStore.Devices))
        {
            OnPropertyChanged(nameof(Eqs));
            OnPropertyChanged(nameof(EditId));
            OnPropertyChanged(nameof(Editing));
            OnPropertyChanged(nameof(Bound));
            OnPropertyChanged(nameof(Heard));
            OnPropertyChanged(nameof(Bypass));
            OnPropertyChanged(nameof(DeviceName));
            Follow();
        }
    }

    // MARK: From the core

    /// <summary>The section came up: the state as it is now (another screen, the remote or an earlier session may have changed it).</summary>
    public async Task OpenAsync()
    {
        try
        {
            var state = await api.EqStateAsync().ConfigureAwait(false);
            await ui.Resume();
            ApplyChanged(new EqChanged { State = state });
            Error = null;
        }
        catch (Exception e)
        {
            await ui.Resume();
            Error = PlayerApi.EngineErrorOf(e);
        }
    }

    /// <summary>Another output was picked, or the state came in: show its preset.</summary>
    public void Follow()
    {
        if (Eqs is not null && draftOf != EditId)
        {
            SyncDraft();
        }
    }

    private void ApplyChanged(EqChanged changed, bool sync = true)
    {
        Player.EqChanged(changed);
        if (!sync)
        {
            return;
        }
        // (An answer that may be older than the draft's own save waits for that save.)
        if (draftOf is { } id && id == EditId && Saving(id))
        {
            syncLater = true;
            return;
        }
        SyncDraft();
    }

    /// <summary>A save of preset <paramref name="id"/> is on its way or waits.</summary>
    private bool Saving(string id) => sending?.Id == id || queued.Exists(q => q.Id == id);

    private void SyncDraft()
    {
        syncLater = false;
        if (Editing is not { } p)
        {
            Leave();
            Draft = null;
            draftOf = null;
            return;
        }
        if (draftOf != p.Id)
        {
            Leave();
            Past = [];
            Future = [];
            SelectedBand = null;
        }
        var preset = p.Preset;
        draftOf = p.Id;
        @base = preset;
        Draft = preset;
    }

    private async Task RunAsync(Func<PlayerApi, Task<EqChanged>> command)
    {
        try
        {
            var changed = await command(api).ConfigureAwait(false);
            await ui.Resume();
            ApplyChanged(changed);
            Error = null;
        }
        catch (Exception e)
        {
            await ui.Resume();
            Error = PlayerApi.EngineErrorOf(e);
        }
    }

    // MARK: Edits: applied as they happen, written when a gesture ends

    /// <summary>The draft's preset left with a gesture's edit heard but not written: written as it was heard.</summary>
    private void Leave()
    {
        if (unwritten is { } u && u.Id == draftOf)
        {
            Push(new Pending(u.Id, u.Preset, true, null));
        }
        unwritten = null;
    }

    private void Push(EqPreset p, bool persist) => Push(new Pending(draftOf ?? EditId, p, persist, Target));

    private void Push(Pending next)
    {
        if (next.Id is { } id && deleted.Contains(id))
        {
            return;
        }
        if (sending is not null)
        {
            // The latest of each preset only; written if any of those it replaces was to be.
            int at = queued.FindIndex(q => q.Id == next.Id);
            if (at < 0)
            {
                queued.Add(next);
            }
            else
            {
                queued[at] = next with { Persist = next.Persist || queued[at].Persist };
            }
            return;
        }
        sending = next;
        pushing = PushAsync(next);
    }

    private async Task PushAsync(Pending first)
    {
        Pending? job = first;
        while (job is not null)
        {
            sending = job;
            try
            {
                var call = api.EqSaveAsync(job.Id, job.Preset, job.Persist, job.Target);
                sendingCall = call;
                var changed = await call.ConfigureAwait(false);
                await ui.Resume();
                ApplyChanged(changed, sync: false);
                Error = null;
            }
            catch (Exception e)
            {
                await ui.Resume();
                Error = PlayerApi.EngineErrorOf(e);
            }
            job = null;
            if (queued.Count > 0)
            {
                job = queued[0];
                queued.RemoveAt(0);
            }
        }
        sending = null;
        if (syncLater)
        {
            // Every save answered: the draft as the core has it now, unless it is that already.
            syncLater = false;
            if (draftOf != EditId || Editing?.Preset is not { } kept || !kept.Equals(Draft))
            {
                SyncDraft();
            }
        }
    }

    /// <summary>
    /// The app quits, on the UI thread, which is then blocked: the edits not written yet go to the
    /// core without it. After the save on its way is answered, the one waiting for each preset is
    /// sent, written, and a gesture heard but not let go with it. The task completes off the UI
    /// thread (a quit may wait on it there); a failure is let go. The store sends nothing more.
    /// </summary>
    public Task FlushForQuitAsync()
    {
        var left = queued.Select(q => q with { Persist = true }).ToList();
        queued.Clear();
        if (unwritten is { } u && !left.Exists(l => l.Id == u.Id) && !(u.Id is { } gone && deleted.Contains(gone)))
        {
            left.Add(new Pending(u.Id, u.Preset, true, null));
        }
        unwritten = null;
        var before = sending is null ? Task.CompletedTask : sendingCall;
        return left.Count == 0 ? Task.CompletedTask : Task.Run(async () =>
        {
            try
            {
                await before.ConfigureAwait(false);
            }
            catch (Exception)
            {
                // (Its failure doesn't stop what follows.)
            }
            foreach (var job in left)
            {
                try
                {
                    await api.EqSaveAsync(job.Id, job.Preset, true, job.Target).ConfigureAwait(false);
                }
                catch (Exception)
                {
                    // Nothing to tell anyone any more.
                }
            }
        });
    }

    /// <summary>Every edit sent has been answered (tests).</summary>
    public async Task SettledAsync()
    {
        while (true)
        {
            var task = pushing;
            await task;
            if (sending is null || task == pushing)
            {
                break;
            }
        }
    }

    /// <summary>A change to the draft: heard at once; <paramref name="final"/> (the gesture has ended) writes it and makes an undo step.</summary>
    public void Edit(EqPreset p, bool final)
    {
        Draft = p;
        unwritten = final ? null : (draftOf, p);
        if (final && @base is { } b)
        {
            if (!b.Equals(p))
            {
                Past = [.. Past.TakeLast(99), b];
                Future = [];
            }
            @base = p;
        }
        Push(p, final);
    }

    public void Patch(Func<EqPreset, EqPreset> change)
    {
        if (Draft is { } d)
        {
            Edit(change(d), final: true);
        }
    }

    public void PatchBand(int i, Func<EqBand, EqBand> change)
    {
        if (Draft is { } d && i >= 0 && i < d.Bands.Count)
        {
            Edit(d.WithBand(i, change), final: true);
        }
    }

    /// <summary>
    /// A field typed in for band <paramref name="i"/> of preset <paramref name="presetId"/> (as
    /// they were when the field took the focus), left now: changed there, whichever band is
    /// chosen now. Nothing when the editor shows another preset since.
    /// </summary>
    public void PatchBandOf(string? presetId, int i, Func<EqBand, EqBand> change)
    {
        if (presetId == draftOf)
        {
            PatchBand(i, change);
        }
    }

    /// <summary>The same for the preset's own fields (the preamp).</summary>
    public void PatchOf(string? presetId, Func<EqPreset, EqPreset> change)
    {
        if (presetId == draftOf)
        {
            Patch(change);
        }
    }

    /// <summary>The preset the draft is of (what a field or a gesture began on).</summary>
    public string? DraftOf => draftOf;

    /// <summary>Band <paramref name="i"/> moved by a drag still going on (<paramref name="final"/> false), or ended.</summary>
    public void DragBand(int i, double freq, double? gain, bool final)
    {
        if (Draft is not { } d || i < 0 || i >= d.Bands.Count)
        {
            return;
        }
        var moved = d.WithBand(i, b => b with { Freq = freq, Gain = gain ?? b.Gain });
        if (!final && moved.Equals(d))
        {
            return;
        }
        Edit(moved, final);
    }

    /// <summary>The end of a gesture: the draft as it stands written, when the gesture changed it (and it is still the preset it began on).</summary>
    public void Commit()
    {
        if (Draft is { } d && unwritten is { } u && u.Id == draftOf)
        {
            Edit(d, final: true);
        }
    }

    public void Undo()
    {
        if (Draft is not { } d || Past.Count == 0)
        {
            return;
        }
        unwritten = null;
        var prev = Past[^1];
        Future = [d, .. Future];
        Past = [.. Past.Take(Past.Count - 1)];
        @base = prev;
        Draft = prev;
        ClampSelection();
        Push(prev, persist: true);
    }

    public void Redo()
    {
        if (Draft is not { } d || Future.Count == 0)
        {
            return;
        }
        unwritten = null;
        var next = Future[0];
        Past = [.. Past, d];
        Future = [.. Future.Skip(1)];
        @base = next;
        Draft = next;
        ClampSelection();
        Push(next, persist: true);
    }

    private void ClampSelection()
    {
        if (SelectedBand is int i && (Draft is null || i >= Draft.Bands.Count))
        {
            SelectedBand = null;
        }
    }

    /// <summary>A band in the widest gap between the others, selected.</summary>
    public void AddBand()
    {
        if (Draft is not { } d)
        {
            return;
        }
        Patch(p => p with { Bands = [.. p.Bands, EqMath.NewBand(freq: EqMath.NewBandFreq(d.Bands), q: 1.41)] });
        SelectedBand = d.Bands.Count;
    }

    /// <summary>A band where the curve was double-clicked, selected.</summary>
    public void AddBand(double freq, double gain)
    {
        if (Draft is not { } d)
        {
            return;
        }
        Patch(p => p with { Bands = [.. p.Bands, EqMath.NewBand(freq: freq, gain: gain, q: 1.41)] });
        SelectedBand = d.Bands.Count;
    }

    public void RemoveBand(int i)
    {
        if (Draft is not { } d || i < 0 || i >= d.Bands.Count)
        {
            return;
        }
        Patch(p => p with { Bands = [.. p.Bands.Where((_, k) => k != i)] });
        SelectedBand = null;
    }

    /// <summary>The preset's new name (an empty one keeps the old).</summary>
    public void Rename(string name)
    {
        string trimmed = name.Trim();
        if (Draft is not { } d || trimmed.Length == 0 || trimmed == d.Name)
        {
            return;
        }
        Patch(p => p with { Name = trimmed });
    }

    // MARK: Presets

    /// <summary>A preset picked in the list starts playing on this output.</summary>
    public Task ChooseAsync(string id)
    {
        // (No output at all: the core makes it the preset chosen last, which the editor shows.)
        string device = Device;
        return RunAsync(a => a.EqBindDeviceAsync(device, DeviceEq.PresetOf(id)));
    }

    /// <summary>Make <paramref name="preset"/>: it starts playing on this output, and only here.</summary>
    public Task CreateAsync(EqPreset preset)
    {
        string? target = Target;
        return RunAsync(a => a.EqSaveAsync(null, preset, true, target));
    }

    /// <summary><paramref name="name"/>, or with a number after it, whichever no preset is called yet.</summary>
    public string FreshName(string name) => EqMath.UniqueName(name, Eqs?.Presets.Select(p => p.Name) ?? []);

    /// <summary>A copy of the draft as a new preset (<paramref name="name"/>: "… copy" in the UI language), playing here.</summary>
    public Task DuplicateAsync(string name) =>
        Draft is { } d ? CreateAsync(d with { Name = FreshName(name) }) : Task.CompletedTask;

    /// <summary>The first press arms it ("Delete?" for 3 seconds), the second deletes; the outputs that played it go to off.</summary>
    public Task RemoveAsync()
    {
        if (EditId is not { } id)
        {
            return Task.CompletedTask;
        }
        confirmTimer?.Cancel();
        if (!ConfirmDelete)
        {
            ConfirmDelete = true;
            var cancel = confirmTimer = new CancellationTokenSource();
            _ = DisarmAsync(cancel.Token);
            return Task.CompletedTask;
        }
        ConfirmDelete = false;
        // Its saves still waiting would make it again.
        deleted.Add(id);
        queued.RemoveAll(q => q.Id == id);
        if (unwritten is { } u && u.Id == id)
        {
            unwritten = null;
        }
        return RunAsync(a => a.EqDeleteAsync(id));
    }

    private async Task DisarmAsync(CancellationToken cancel)
    {
        try
        {
            await Task.Delay(ConfirmFor, time, cancel).ConfigureAwait(false);
        }
        catch (OperationCanceledException)
        {
            return;
        }
        ui.Post(() =>
        {
            if (!cancel.IsCancellationRequested)
            {
                ConfirmDelete = false;
            }
        });
    }

    /// <summary>This output's EQ on (the preset the editor shows) or off.</summary>
    public Task ToggleOnAsync()
    {
        if (Eqs is null || EditId is not { } id || Device.Length == 0)
        {
            return Task.CompletedTask;
        }
        string device = Device;
        var binding = Bound ? DeviceEq.Off : DeviceEq.PresetOf(id);
        return RunAsync(a => a.EqBindDeviceAsync(device, binding));
    }

    /// <summary>Compare on or off.</summary>
    public Task ToggleCompareAsync()
    {
        if (Eqs is not { } s)
        {
            return Task.CompletedTask;
        }
        bool on = !s.Bypass;
        return RunAsync(a => a.EqSetBypassAsync(on));
    }

    // MARK: Import and export

    /// <summary>New presets came in; the core has the first playing on this output already.</summary>
    public void AfterImport(EqImported res)
    {
        ApplyChanged(res.Changed);
        Note = new EqNote.Imported(res.Ids.Count);
    }

    /// <summary>Files picked: each read by the core in turn.</summary>
    public async Task ImportFilesAsync(IReadOnlyList<string> paths)
    {
        string? target = Target;
        try
        {
            foreach (string path in paths)
            {
                var res = await api.EqImportFileAsync(path, target).ConfigureAwait(false);
                await ui.Resume();
                AfterImport(res);
            }
            Error = null;
        }
        catch (Exception e)
        {
            await ui.Resume();
            Error = PlayerApi.EngineErrorOf(e);
        }
    }

    /// <summary>
    /// The pasted <paramref name="text"/> as presets, named <paramref name="name"/> (else
    /// <paramref name="defaultName"/>, in the UI language) where the text doesn't say. True when it
    /// worked (the dialog closes); on a refusal the error is set (the dialog stays, saying it).
    /// </summary>
    public async Task<bool> ImportTextAsync(string text, string name, string defaultName)
    {
        string trimmed = name.Trim();
        try
        {
            var res = await api.EqImportTextAsync(text, trimmed.Length == 0 ? defaultName : trimmed, Target).ConfigureAwait(false);
            await ui.Resume();
            AfterImport(res);
            Error = null;
            return true;
        }
        catch (Exception e)
        {
            await ui.Resume();
            Error = PlayerApi.EngineErrorOf(e);
            return false;
        }
    }

    /// <summary>The ids an export takes: the preset shown, or every preset (<paramref name="all"/>: the backup).</summary>
    public IReadOnlyList<string> ExportIds(bool all) =>
        all ? [.. Eqs?.Presets.Select(p => p.Id) ?? []] : EditId is { } id ? [id] : [];

    /// <summary>The name a save dialog proposes (the web's): the preset's, "BitSpring EQ" for them all.</summary>
    public string ExportName(EqFormat format, bool all)
    {
        string name = all ? "BitSpring EQ" : Draft?.Name ?? "EQ";
        return $"{name}{(format == EqFormat.GraphicEq ? " GraphicEQ" : "")}.{format.Ext()}";
    }

    /// <summary>The preset(s) written by the core in <paramref name="format"/> to <paramref name="path"/> (picked in a save dialog); the note says where.</summary>
    public async Task ExportFileAsync(EqFormat format, bool all, string path)
    {
        var ids = ExportIds(all);
        if (ids.Count == 0)
        {
            return;
        }
        try
        {
            string written = await api.EqExportAsync(ids, format, path).ConfigureAwait(false);
            await ui.Resume();
            Note = new EqNote.Saved(written);
            Error = null;
        }
        catch (Exception e)
        {
            await ui.Resume();
            Error = PlayerApi.EngineErrorOf(e);
        }
    }

    /// <summary>The preset as Equalizer APO text, handed to <paramref name="copy"/> (the clipboard).</summary>
    public async Task CopyTextAsync(Action<string> copy)
    {
        if (EditId is not { } id)
        {
            return;
        }
        try
        {
            string text = await api.EqExportTextAsync([id], EqFormat.Apo).ConfigureAwait(false);
            await ui.Resume();
            copy(text);
            Note = new EqNote.Copied();
            Error = null;
        }
        catch (Exception e)
        {
            await ui.Resume();
            Error = PlayerApi.EngineErrorOf(e);
        }
    }

    public void DismissNote() => Note = null;

    // MARK: The impulse response (the picked output's processing)

    /// <summary>The impulse response at <paramref name="path"/> for the picked output (null: none); the core's refusal is the player's error.</summary>
    public Task SetIrAsync(string? path) => Player.ApplyDspAsync(Player.Dsp with { Convolution = path });

    // MARK: The headphone picker

    /// <summary>
    /// The built-in profiles, or none and why: the picker goes on to the catalogue all the same
    /// (HeadphonePicker.svelte asks for it whether they came or not).
    /// </summary>
    public async Task<(IReadOnlyList<HeadphoneProfile> Profiles, EngineError? Error)> BuiltInProfilesAsync()
    {
        try
        {
            var list = await api.EqHeadphonesAsync().ConfigureAwait(false);
            await ui.Resume();
            return (list, null);
        }
        catch (Exception e)
        {
            await ui.Resume();
            return ([], PlayerApi.EngineErrorOf(e));
        }
    }

    /// <summary>AutoEQ's whole catalogue (downloaded by the core when it has none recent); a failure is thrown.</summary>
    public async Task<IReadOnlyList<CatalogEntry>> CatalogAsync(bool refresh)
    {
        try
        {
            return await api.EqCatalogAsync(refresh).ConfigureAwait(false);
        }
        finally
        {
            await ui.Resume();
        }
    }

    /// <summary>A profile becomes a preset, playing on this output: a catalogue entry by its index, else a built-in one by its name. A failure is thrown.</summary>
    public async Task AddProfileAsync(string name, int? index, string source)
    {
        string? target = Target;
        EqImported res;
        try
        {
            res = index is int i
                ? await api.EqAddCatalogAsync(i, name, source, target).ConfigureAwait(false)
                : await api.EqAddHeadphoneAsync(name, target).ConfigureAwait(false);
        }
        finally
        {
            await ui.Resume();
        }
        AfterImport(res);
    }
}
