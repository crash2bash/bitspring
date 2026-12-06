using System.Runtime.CompilerServices;
using System.Runtime.InteropServices;

namespace BitSpring.Core;

/// <summary>
/// The Rust core, through the C door of bitspring_windows.dll: the command layer the web UI used
/// to reach through Tauri, with the same commands, arguments, answers and events.
/// </summary>
/// <remarks>
/// One per process: <see cref="Start"/> once, on the UI thread, after the main window exists;
/// then <see cref="InvokeAsync"/> from anywhere, as often and as many at once as needed; and
/// <see cref="Shutdown"/> when the app closes.
/// </remarks>
public sealed unsafe class RustBackend : IBackend
{
    private static readonly CallThreads Calls = new();

    private readonly EventHub hub;

    private RustBackend(EventHub hub)
    {
        this.hub = hub;
    }

    /// <summary>
    /// Starts the core with its <paramref name="folders"/> (<see cref="CoreFolders.Standard"/>)
    /// and the app's <paramref name="version"/> ("0.28.0"), as the <paramref name="build"/> it is (the
    /// website's updates itself; see <see cref="Channels"/>). <paramref name="hwnd"/> is the main
    /// window's handle (<c>WindowNative.GetWindowHandle</c>): the system media controls bind to
    /// it; 0 means none. Once per process: a second start throws (<see cref="CoreException"/>,
    /// code <c>"other"</c>) and changes nothing. Events sent while starting reach nobody yet:
    /// subscribe, then ask for the state.
    /// </summary>
    public static RustBackend Start(CoreFolders folders, string version, AppBuild build = AppBuild.Development, nint hwnd = 0)
    {
        var hub = new EventHub();
        // The core keeps this handle, and calls back with it from its threads, for the rest of
        // the process: it is never freed, not even when the start fails (threads started before
        // the failure may still send).
        nint context = GCHandle.ToIntPtr(GCHandle.Alloc(hub));
        byte* error = Native.Start(
            folders.Data,
            folders.Cache,
            folders.LocalData,
            folders.Documents,
            folders.Downloads,
            version,
            build.CoreName(),
            hwnd,
            &OnEvent,
            context);
        if (error != null)
        {
            throw CoreException.FromJson(Native.Take(error));
        }
        return new RustBackend(hub);
    }

    /// <inheritdoc/>
    public Task<byte[]> InvokeAsync(string command, string? argsJson = null)
    {
        // (Continuations run elsewhere: the call threads are kept for blocking calls.)
        var answer = new TaskCompletionSource<byte[]>(TaskCreationOptions.RunContinuationsAsynchronously);
        Calls.Run(() =>
        {
            try
            {
                byte[] json = Native.Take(Native.Invoke(command, argsJson, out bool ok));
                if (ok)
                {
                    answer.SetResult(json);
                }
                else
                {
                    answer.SetException(CoreException.FromJson(json));
                }
            }
            catch (Exception e)
            {
                // The DLL missing or not loadable, say: the caller hears of it as of any failure.
                answer.SetException(e);
            }
        });
        return answer.Task;
    }

    /// <inheritdoc/>
    public IDisposable Subscribe(Action<CoreEvent> onEvent) => hub.Subscribe(onEvent);

    /// <summary>
    /// The app is closing: playback stops and the DAC goes back to the system, and no event
    /// reaches a subscriber any more. The core still answers afterwards, but nothing should play.
    /// </summary>
    public void Shutdown()
    {
        Native.Shutdown();
        hub.Finish();
    }

    /// <summary>
    /// The core's event callback, on the core's threads. The strings are valid only during this
    /// call: <see cref="CoreEvent"/> copies them. Nothing may leave it: an exception thrown out of
    /// an <see cref="UnmanagedCallersOnlyAttribute"/> method ends the process.
    /// </summary>
    [UnmanagedCallersOnly(CallConvs = [typeof(CallConvCdecl)])]
    private static void OnEvent(byte* name, byte* payloadJson, nint context)
    {
        try
        {
            if (GCHandle.FromIntPtr(context).Target is EventHub hub)
            {
                hub.Send(new CoreEvent(
                    Marshal.PtrToStringUTF8((nint)name) ?? "",
                    Marshal.PtrToStringUTF8((nint)payloadJson) ?? "null"));
            }
        }
        catch
        {
            // The hub keeps its subscribers' failures to itself; what is left (a bad handle, no
            // memory) has nowhere to go from the core's thread.
        }
    }
}
