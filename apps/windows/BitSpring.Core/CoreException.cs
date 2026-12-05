using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization.Metadata;

namespace BitSpring.Core;

/// <summary>
/// An error from the core, as the web UI got it: a <see cref="Code"/> (hifi_engine::UserError,
/// the <c>EngineError</c> of api.ts) and, for some codes, more fields (<c>detail</c>,
/// <c>device</c>, <c>khz</c>, ...), kept in <see cref="Json"/>. <c>"other"</c> is the code of
/// everything without one of its own: an unknown command, arguments that don't fit, a command
/// that broke, a failure of the door; its words are in <see cref="CoreMessage"/>.
/// </summary>
public sealed class CoreException : Exception
{
    /// <summary>The code: <c>"other"</c>, <c>"deviceBusy"</c>, <c>"rateRefused"</c>, ...</summary>
    public string Code { get; }

    /// <summary>The <c>message</c> field: the failing part's own words, for code <c>"other"</c>.</summary>
    public string? CoreMessage { get; }

    /// <summary>The whole error as a JSON object, <c>{"code": ..., ...}</c>, for the fields some codes carry.</summary>
    public string Json { get; }

    private CoreException(string code, string? message, string json)
        : base(message is null ? code : $"{code}: {message}")
    {
        Code = code;
        CoreMessage = message;
        Json = json;
    }

    /// <summary>
    /// Reads the error the core gave. A JSON object with a <c>code</c> is taken as it is. A few
    /// commands (<c>quality_check</c>) reject with plain text, which comes as a JSON string:
    /// that is code <c>"other"</c> with that message, as api.ts's <c>errorText</c> shows it.
    /// Anything else (which the core never sends) is code <c>"other"</c> with the text as the
    /// message.
    /// </summary>
    public static CoreException FromJson(ReadOnlySpan<byte> json)
    {
        try
        {
            var reader = new Utf8JsonReader(json);
            using var document = JsonDocument.ParseValue(ref reader);
            var root = document.RootElement;
            if (root.ValueKind == JsonValueKind.Object
                && root.TryGetProperty("code", out var code)
                && code.ValueKind == JsonValueKind.String)
            {
                string? message = root.TryGetProperty("message", out var m) && m.ValueKind == JsonValueKind.String ? m.GetString() : null;
                return new CoreException(code.GetString()!, message, Encoding.UTF8.GetString(json));
            }
            if (root.ValueKind == JsonValueKind.String)
            {
                return Other(root.GetString()!);
            }
        }
        catch (JsonException)
        {
            // Not JSON at all: said as it is, below.
        }
        return Other(Encoding.UTF8.GetString(json));
    }

    /// <summary><c>{"code":"other","message":...}</c>, for errors of the C# side itself.</summary>
    public static CoreException Other(string message)
    {
        var buffer = new MemoryStream();
        using (var writer = new Utf8JsonWriter(buffer))
        {
            writer.WriteStartObject();
            writer.WriteString("code", "other");
            writer.WriteString("message", message);
            writer.WriteEndObject();
        }
        return new CoreException("other", message, Encoding.UTF8.GetString(buffer.ToArray()));
    }

    /// <summary>The error read as <typeparamref name="T"/>: a type with the fields of its code.</summary>
    public T? Read<T>(JsonTypeInfo<T> type) => JsonSerializer.Deserialize(Json, type);
}
