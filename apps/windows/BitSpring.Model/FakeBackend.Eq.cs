using System.Text.Json;
using BitSpring.Core;

namespace BitSpring.Model;

// The stand-in's equalizer: eq.rs's commands over FakeEq (the Apple app's FakeBackend eqAnswer).
public sealed partial class FakeBackend
{
    private readonly FakeEq eq;
    private readonly HashSet<string> refused = [];

    /// <summary>The EQ as the stand-in keeps it (change it under <see cref="Change"/>).</summary>
    public FakeEq Eq => eq;

    /// <summary>The design's first preset, "Living room", plays on the Q7 (the equalizer's mock).</summary>
    public void PlayEqOnQ7()
    {
        lock (gate)
        {
            eq.Bind(Q7, DeviceEq.PresetOf("eq1"));
        }
    }

    /// <summary>Command <paramref name="command"/> fails from now on (or again answers), as a core that can't do it: for tests.</summary>
    public void Refuse(string command, bool refuse = true)
    {
        lock (gate)
        {
            if (refuse)
            {
                refused.Add(command);
            }
            else
            {
                refused.Remove(command);
            }
        }
    }

    /// <summary>The settings key of the output <c>deviceUid</c> names (an unknown uid is its own key); null for none.</summary>
    private static string? EqKey(JsonElement args)
    {
        if (!args.TryGetProperty("deviceUid", out var uid) || uid.ValueKind != JsonValueKind.String || uid.GetString() is not { Length: > 0 } u)
        {
            return null;
        }
        return DeviceList.FirstOrDefault(d => d.Uid == u)?.Key ?? u;
    }

    private static string? StringArg(JsonElement args, string name) =>
        args.TryGetProperty(name, out var v) && v.ValueKind == JsonValueKind.String ? v.GetString() : null;

    private byte[] EqAnswer(string command, JsonElement args)
    {
        // What plays on the output before the change: its signal path is answered when the EQ in it changed.
        var before = active ? SignalOf(Current) : null;
        EqChanged Changed()
        {
            var after = active ? SignalOf(Current) : null;
            string key = DeviceList.First(d => d.Uid == device).Key;
            eq.State = eq.State with
            {
                PlayingOn = active || finished ? key : null,
                EffectiveId = active || finished ? eq.State.PlayingId(key) : null,
            };
            bool moved = after is not null && (after.Eq != before?.Eq || after.EqLinear != before?.EqLinear || after.BitPerfect != before?.BitPerfect);
            return new EqChanged { State = eq.State, Signal = moved ? after : null };
        }
        byte[] Imported(IReadOnlyList<EqPreset> presets)
        {
            var ids = presets.Select(eq.Add).ToList();
            eq.PlaceNew(ids, EqKey(args));
            var c = Changed();
            return JsonSerializer.SerializeToUtf8Bytes(new EqImported { Ids = ids, State = c.State, Signal = c.Signal }, Json.EqImported);
        }
        string Exported(IReadOnlyList<string> ids, EqFormat format)
        {
            var presets = ids.Select(id => eq.State.Preset(id)?.Preset).OfType<EqPreset>().ToList();
            return presets.Count == 0 ? throw FakeEq.Error("eqNotFound") : FakeEq.Export(presets, format);
        }
        IReadOnlyList<string> Ids() => [.. args.GetProperty("ids").EnumerateArray().Select(i => i.GetString() ?? "")];
        EqFormat Format() => args.GetProperty("format").Deserialize(Json.EqFormat);
        byte[] Answer(EqChanged c) => JsonSerializer.SerializeToUtf8Bytes(c, Json.EqChanged);

        switch (command)
        {
            case "eq_state":
                return JsonSerializer.SerializeToUtf8Bytes(Changed().State, Json.EqState);
            case "eq_adopt":
                // (The stand-in's state is never an earlier version's.)
                return Answer(Changed());
            case "eq_save":
            {
                var preset = args.GetProperty("preset").Deserialize(Json.EqPreset) ?? throw CoreException.Other("eq_save: preset");
                if (StringArg(args, "id") is not { } id || !eq.Update(id, preset))
                {
                    eq.PlaceNew([eq.Add(preset)], EqKey(args));
                }
                if (args.TryGetProperty("persist", out var persist) && persist.ValueKind == JsonValueKind.True)
                {
                    eq.Writes++;
                }
                return Answer(Changed());
            }
            case "eq_delete":
                eq.Delete(StringArg(args, "id") ?? throw CoreException.Other("eq_delete: arguments"));
                return Answer(Changed());
            case "eq_set_bypass":
                eq.State = eq.State with { Bypass = args.GetProperty("bypass").GetBoolean() };
                return Answer(Changed());
            case "eq_bind_device":
            {
                var binding = args.GetProperty("binding").Deserialize(Json.DeviceEq) ?? throw CoreException.Other("eq_bind_device: binding");
                if (EqKey(args) is { } key)
                {
                    eq.Bind(key, binding);
                }
                else if (binding is { Mode: "preset", Id: { } id })
                {
                    if (eq.State.Preset(id) is null)
                    {
                        throw FakeEq.Error("eqNotFound");
                    }
                    eq.State = eq.State with { ActiveId = id };
                }
                return Answer(Changed());
            }
            case "eq_import_text":
                return Imported(FakeEq.ImportText(StringArg(args, "text") ?? "", StringArg(args, "name") ?? ""));
            case "eq_import_file":
            {
                string path = StringArg(args, "path") ?? throw CoreException.Other("eq_import_file: arguments");
                string text;
                try
                {
                    text = File.ReadAllText(path);
                }
                catch (Exception e) when (e is IOException or UnauthorizedAccessException or ArgumentException or NotSupportedException)
                {
                    throw FakeEq.Error("profileUnreadable", e.Message);
                }
                string name = System.IO.Path.GetFileNameWithoutExtension(path);
                foreach (string suffix in (string[])[" ParametricEQ", " GraphicEQ"])
                {
                    if (name.EndsWith(suffix, StringComparison.Ordinal))
                    {
                        name = name[..^suffix.Length];
                    }
                }
                return Imported(FakeEq.ImportText(text, name));
            }
            case "eq_headphones":
                return JsonSerializer.SerializeToUtf8Bytes([.. FakeEq.BuiltIn], Json.ListHeadphoneProfile);
            case "eq_add_headphone":
            {
                string? name = StringArg(args, "name");
                var p = FakeEq.BuiltIn.FirstOrDefault(b => b.Name == name) ?? throw FakeEq.Error("eqNotFound");
                return Imported([FakeEq.ProfilePreset(p.Name, p.Source)]);
            }
            case "eq_catalog":
                return JsonSerializer.SerializeToUtf8Bytes([.. FakeEq.Catalog], Json.ListCatalogEntry);
            case "eq_add_catalog":
            {
                int index = args.TryGetProperty("index", out var n) && n.ValueKind == JsonValueKind.Number ? n.GetInt32() : -1;
                if (index < 0 || index >= FakeEq.Catalog.Count)
                {
                    throw FakeEq.Error("eqNotFound");
                }
                var e = FakeEq.Catalog[index];
                if (e.Name != StringArg(args, "name") || e.Source != StringArg(args, "source"))
                {
                    throw FakeEq.Error("eqNotFound");
                }
                return Imported([FakeEq.ProfilePreset(e.Name, e.Source) with { Name = $"{e.Name} ({e.Source})" }]);
            }
            case "eq_export_text":
                return JsonSerializer.SerializeToUtf8Bytes(Exported(Ids(), Format()), Json.String);
            case "eq_export":
            {
                var ids = Ids();
                var format = Format();
                string text = Exported(ids, format);
                string path = StringArg(args, "path")
                    ?? System.IO.Path.Join(System.IO.Path.GetTempPath(), "BitSpring EQ exports", $"{eq.State.Preset(ids[0])?.Name ?? "BitSpring EQ"}.{format.Ext()}");
                try
                {
                    Directory.CreateDirectory(System.IO.Path.GetDirectoryName(path)!);
                    File.WriteAllText(path, text);
                }
                catch (Exception e) when (e is IOException or UnauthorizedAccessException or ArgumentException or NotSupportedException)
                {
                    throw FakeEq.Error("writeFailed", e.Message);
                }
                return JsonSerializer.SerializeToUtf8Bytes(path, Json.String);
            }
            default:
            {
                // eq_suggest: the Bluetooth headphones the stand-in's list has, by their name.
                string name = StringArg(args, "name") ?? "";
                string? found = StringArg(args, "transport") != "Bluetooth" ? null
                    : FakeEq.BuiltIn.Select(b => b.Name).Where(m => name.Contains(m, StringComparison.OrdinalIgnoreCase)
                        || (m.Split(' ', 2) is [_, var model] && model.Length >= 6 && name.Contains(model, StringComparison.OrdinalIgnoreCase))).MaxBy(m => m.Length);
                return found is null ? Null : JsonSerializer.SerializeToUtf8Bytes(found, Json.String);
            }
        }
    }
}
