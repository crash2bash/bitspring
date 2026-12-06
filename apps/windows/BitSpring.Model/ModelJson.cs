using System.Text.Json.Serialization;

namespace BitSpring.Model;

/// <summary>
/// Every type the model reads from the core or writes to it, for System.Text.Json's source
/// generator: no reflection, so the app stays trimmable and NativeAOT-ready. camelCase keys, as
/// the Rust side serialises them; nulls are written, which the core reads as absent.
/// </summary>
[JsonSourceGenerationOptions(PropertyNamingPolicy = JsonKnownNamingPolicy.CamelCase)]
[JsonSerializable(typeof(Status))]
[JsonSerializable(typeof(NowPlaying))]
[JsonSerializable(typeof(List<Device>))]
[JsonSerializable(typeof(List<string>))]
[JsonSerializable(typeof(List<double>))]
[JsonSerializable(typeof(Marks))]
[JsonSerializable(typeof(long))]
[JsonSerializable(typeof(DspSettings))]
[JsonSerializable(typeof(Dictionary<string, DspEntry>))]
[JsonSerializable(typeof(DspResult))]
[JsonSerializable(typeof(EqState))]
[JsonSerializable(typeof(EqPreset))]
[JsonSerializable(typeof(EqChanged))]
[JsonSerializable(typeof(EqImported))]
[JsonSerializable(typeof(DeviceEq))]
[JsonSerializable(typeof(List<HeadphoneProfile>))]
[JsonSerializable(typeof(List<CatalogEntry>))]
[JsonSerializable(typeof(EqFormat))]
[JsonSerializable(typeof(Lyrics))]
[JsonSerializable(typeof(RemoteCommand))]
[JsonSerializable(typeof(EngineError))]
[JsonSerializable(typeof(List<ExpandedFile>))]
[JsonSerializable(typeof(SavedPlace))]
[JsonSerializable(typeof(SavedPosition))]
[JsonSerializable(typeof(string))]
[JsonSerializable(typeof(LibraryStatus))]
[JsonSerializable(typeof(List<Album>))]
[JsonSerializable(typeof(List<LibTrack>))]
[JsonSerializable(typeof(List<LibrarySubfolder>))]
[JsonSerializable(typeof(DynamicsUpdate))]
[JsonSerializable(typeof(OutputVolume))]
[JsonSerializable(typeof(Signal))]
[JsonSerializable(typeof(LoudnessStatus))]
[JsonSerializable(typeof(RemoteStatus))]
public sealed partial class ModelJson : JsonSerializerContext;
