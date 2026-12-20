using CommunityToolkit.Mvvm.ComponentModel;

namespace BitSpring.Model;

/// <summary>A folder pinned as the list shows it: its name, the server and the folders it is in ("Living room NAS › Music"), "Offline" while its server isn't seen.</summary>
public sealed record NetPinItem(NetPin Pin, string Where, string Badge, bool Online)
{
    public string Title => Pin.Title;
}

// Folders pinned above the servers (NetPins.cs; Android's NetworkState): opened in one click, the
// folders above them there to go back up through.
public sealed partial class NetworkStore
{
    /// <summary>The way to the folder that asked for a sign-in: opened once its computer takes the account. Null: none, or the server's top.</summary>
    private (string Server, IReadOnlyList<PinStep> Path)? wanted;

    /// <summary>The folders pinned, in the order they were (<c>net.pins</c>).</summary>
    [ObservableProperty]
    public partial IReadOnlyList<NetPin> Pins { get; private set; } = [];

    /// <summary>The pins as the list shows them, above the servers.</summary>
    [ObservableProperty]
    [NotifyPropertyChangedFor(nameof(HasPins))]
    public partial IReadOnlyList<NetPinItem> PinRows { get; private set; } = [];

    public bool HasPins => PinRows.Count > 0;

    /// <summary>The folder open can be pinned: not a server's top, which is in the list already.</summary>
    [ObservableProperty]
    public partial bool CanPin { get; private set; }

    /// <summary>The folder open is pinned.</summary>
    [ObservableProperty]
    public partial bool OpenPinned { get; private set; }

    partial void OnPinsChanged(IReadOnlyList<NetPin> value) => Words();

    /// <summary>The folder open pinned, or unpinned.</summary>
    public void TogglePin() => Toggle(PinOf(null));

    /// <summary>A folder listed in the one open pinned, or unpinned.</summary>
    public void TogglePin(NetEntry folder) => Toggle(PinOf(folder));

    public void Unpin(NetPin pin) => SetPins(NetPins.Without(Pins, pin.Server, pin.Folder));

    /// <summary>
    /// A pinned folder opened, the folders above it on the path (each read when gone up to). Its
    /// server is asked for it by id, in the list now or not: one that is off says so.
    /// </summary>
    public Task OpenPinAsync(NetPin pin) =>
        OpenPathAsync(
            Servers.FirstOrDefault(s => s.Id == pin.Server) ?? new NetServer { Id = pin.Server, Kind = pin.Kind, Name = pin.ServerName, Saved = true },
            pin.Path);

    /// <summary>The computer that asked for a sign-in took the account: the folder that was being opened opens now, else its shared folders.</summary>
    public Task OpenSignedInAsync(NetServer server) =>
        wanted is { } way && string.Equals(way.Server, server.Id, StringComparison.OrdinalIgnoreCase)
            ? OpenPathAsync(server, way.Path)
            : OpenServerAsync(server);

    private Task OpenPathAsync(NetServer server, IReadOnlyList<PinStep> path)
    {
        CancelRequest();
        Error = null;
        levels.Clear();
        levels.Add(new Level(null, server.Name, null));
        levels.AddRange(path.Select(s => new Level(s.Folder, s.Title, null)));
        Open = server;
        return BrowseAsync();
    }

    /// <summary>The folders from the server's top down to the one open.</summary>
    private List<PinStep> Steps() =>
        [.. levels.Where(l => l.Folder is not null).Select(l => new PinStep { Folder = l.Folder!, Title = l.Title })];

    /// <summary>What pinning the folder open (<paramref name="folder"/> null) or one listed in it keeps; null: a server's top.</summary>
    private NetPin? PinOf(NetEntry? folder)
    {
        if (Open is not { } server)
        {
            return null;
        }
        var path = Steps();
        if (folder is not null)
        {
            path.Add(new PinStep { Folder = folder.Id, Title = folder.Title });
        }
        return path.Count == 0 ? null : new NetPin { Server = server.Id, Kind = server.Kind, ServerName = server.Name, Path = path };
    }

    private bool IsPinned(string server, string? folder) => Pins.Any(p => p.IsOf(server, folder));

    private void Toggle(NetPin? pin)
    {
        if (pin is not null)
        {
            SetPins(IsPinned(pin.Server, pin.Folder) ? NetPins.Without(Pins, pin.Server, pin.Folder) : NetPins.With(Pins, pin));
        }
    }

    private void SetPins(IReadOnlyList<NetPin> pins)
    {
        if (pins.SequenceEqual(Pins))
        {
            return;
        }
        settings.Put("net.pins", [.. pins], ModelJson.Default.ListNetPin);
        Pins = pins;
    }

    /// <summary>The pins' rows, and whether the folder open is one.</summary>
    private void PinWords(string offline)
    {
        PinRows =
        [
            .. Pins.Select(p =>
            {
                bool online = Servers.Any(s => s.Id == p.Server && s.Online);
                return new NetPinItem(p, string.Join(" › ", [p.ServerName, .. p.Path.SkipLast(1).Select(s => s.Title)]), online ? "" : offline, online);
            }),
        ];
        CanPin = Open is not null && levels.Count > 1;
        OpenPinned = CanPin && IsPinned(Open!.Id, levels[^1].Folder);
    }
}
