using System.Text.Json;
using System.Text.Json.Nodes;
using System.Text.Json.Serialization;

namespace BitSpring.Model;

// Folders on the network pinned to the top of the Network section, to open in one click without
// walking down from the server's top (docs/network-sources.md; Android's NetPins.kt). Kept as
// "net.pins" in ui-settings.json, so a settings backup carries them between the apps; a pinned
// folder of a server forgotten goes with it.

/// <summary>A folder opened on the way to a pinned one: what <c>network_browse</c> takes, and its name.</summary>
public sealed record PinStep
{
    public required string Folder { get; init; }

    public required string Title { get; init; }
}

/// <summary>
/// A folder pinned: the server it is on (its id, kind and name, for when it isn't listed now) and
/// the folders from the server's top down to it, so Up walks back the way it was reached.
/// </summary>
public sealed record NetPin
{
    public required string Server { get; init; }

    public required string Kind { get; init; }

    public required string ServerName { get; init; }

    public required IReadOnlyList<PinStep> Path { get; init; }

    [JsonIgnore]
    public string Folder => Path[^1].Folder;

    [JsonIgnore]
    public string Title => Path[^1].Title;

    public bool IsOf(string server, string? folder) => Server == server && Folder == folder;

    public bool Equals(NetPin? other) =>
        other is not null && Server == other.Server && Kind == other.Kind && ServerName == other.ServerName && Path.SequenceEqual(other.Path);

    public override int GetHashCode() => HashCode.Combine(Server, Path.Count > 0 ? Folder : null);
}

/// <summary>The rules of the pins: plain functions, for the store and the tests.</summary>
public static class NetPins
{
    /// <summary>
    /// The pins as stored; one that can't be read (or leads nowhere) is left out, and a folder pinned
    /// twice (a hand-edited or merged file) is listed once, where it first was.
    /// </summary>
    public static IReadOnlyList<NetPin> Of(JsonNode? stored) =>
        stored is JsonArray items ? [.. items.Select(Read).OfType<NetPin>().DistinctBy(p => (p.Server, p.Folder))] : [];

    /// <summary><paramref name="pins"/> with <paramref name="pin"/> added at the end (once: pinned again, a folder keeps its place).</summary>
    public static IReadOnlyList<NetPin> With(IReadOnlyList<NetPin> pins, NetPin pin) =>
        pins.Any(p => p.IsOf(pin.Server, pin.Folder)) ? pins : [.. pins, pin];

    /// <summary><paramref name="pins"/> without the folder <paramref name="folder"/> of <paramref name="server"/>.</summary>
    public static IReadOnlyList<NetPin> Without(IReadOnlyList<NetPin> pins, string server, string folder) =>
        [.. pins.Where(p => !p.IsOf(server, folder))];

    private static NetPin? Read(JsonNode? item)
    {
        try
        {
            // (A null written where a text belongs would still read as one: such a pin leads nowhere.)
            return item.Deserialize(ModelJson.Default.NetPin) is { Server: not null, Kind: not null, ServerName: not null, Path.Count: > 0 } pin
                && pin.Path.All(s => s is { Folder: not null, Title: not null })
                ? pin
                : null;
        }
        catch (JsonException)
        {
            return null;
        }
    }
}
