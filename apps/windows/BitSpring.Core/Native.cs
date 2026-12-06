using System.Runtime.CompilerServices;
using System.Runtime.InteropServices;

namespace BitSpring.Core;

/// <summary>
/// The four functions of bitspring_windows.dll, declared as crates/windows/include/bitspring_windows.h
/// has them (crates/windows/README.md has the rules). Strings go in as UTF-8; the strings the
/// door returns come back as <c>byte*</c>, not <c>string</c>: the marshaller would free them with
/// its own allocator, and Rust's made them. Each goes back through <see cref="Free"/>, once.
/// </summary>
internal static unsafe partial class Native
{
    private const string Library = "bitspring_windows";

    /// <summary>
    /// <c>bitspring_start</c>: NULL when the core started, else the error as JSON. Once per
    /// process. <paramref name="onEvent"/> and <paramref name="context"/> are kept by the core for
    /// the rest of the process. <paramref name="channel"/>: <c>dev</c> (also NULL), <c>website</c> or <c>store</c>.
    /// </summary>
    [LibraryImport(Library, EntryPoint = "bitspring_start", StringMarshalling = StringMarshalling.Utf8)]
    [UnmanagedCallConv(CallConvs = [typeof(CallConvCdecl)])]
    internal static partial byte* Start(
        string dataDir,
        string cacheDir,
        string localDataDir,
        string? documentDir,
        string? downloadDir,
        string version,
        string? channel,
        nint hwnd,
        delegate* unmanaged[Cdecl]<byte*, byte*, nint, void> onEvent,
        nint context);

    /// <summary>
    /// <c>bitspring_invoke</c>: the answer or the error as JSON, never NULL; <paramref name="ok"/>
    /// says which. Blocks until the command is done. <c>bool</c> is C's, one byte.
    /// </summary>
    [LibraryImport(Library, EntryPoint = "bitspring_invoke", StringMarshalling = StringMarshalling.Utf8)]
    [UnmanagedCallConv(CallConvs = [typeof(CallConvCdecl)])]
    internal static partial byte* Invoke(string command, string? argsJson, [MarshalAs(UnmanagedType.U1)] out bool ok);

    /// <summary><c>bitspring_free</c>: gives back a string the two above returned. NULL does nothing.</summary>
    [LibraryImport(Library, EntryPoint = "bitspring_free")]
    [UnmanagedCallConv(CallConvs = [typeof(CallConvCdecl)])]
    internal static partial void Free(byte* json);

    /// <summary><c>bitspring_shutdown</c>: playback stops and the DAC goes back to the system.</summary>
    [LibraryImport(Library, EntryPoint = "bitspring_shutdown")]
    [UnmanagedCallConv(CallConvs = [typeof(CallConvCdecl)])]
    internal static partial void Shutdown();

    /// <summary>The bytes of a string the door returned (UTF-8 JSON), which goes back to it.</summary>
    internal static byte[] Take(byte* json)
    {
        try
        {
            return MemoryMarshal.CreateReadOnlySpanFromNullTerminated(json).ToArray();
        }
        finally
        {
            Free(json);
        }
    }
}
