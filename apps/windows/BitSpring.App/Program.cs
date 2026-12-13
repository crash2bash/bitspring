using System.Runtime.InteropServices;
using Microsoft.Windows.AppLifecycle;

namespace BitSpring.App;

/// <summary>
/// The app's entry (the XAML compiler's own is turned off: DISABLE_XAML_GENERATED_MAIN in the
/// project). Before anything starts it settles which BitSpring this is (<see cref="SingleInstance"/>):
/// a second start of the same build hands its command line to the one running and ends here,
/// without a window; the first goes on to the XAML compiler's start-up, unchanged. A start again
/// (<c>--after=</c>: a restore of the settings) first waits for the app it replaces to close.
/// </summary>
public static partial class Program
{
    /// <summary>How long a second start waits for the running app to take its command line.</summary>
    private const uint RedirectTimeoutMs = 10_000;

    [STAThread]
    private static int Main(string[] args)
    {
        WinRT.ComWrappersSupport.InitializeComWrappers();
        var options = StartOptions.Parse(args, App.Build);
        if (options.After is { } closing)
        {
            WaitForExit(closing);
        }
        if (SingleInstance.KeyFor(options) is { } key)
        {
            var instance = AppInstance.FindOrRegisterForKey(key);
            if (!instance.IsCurrent)
            {
                RedirectTo(instance);
                return 0;
            }
            // (Raised on a thread of the system's: App marshals it to the UI thread.)
            instance.Activated += (_, e) => App.OnSecondStart(e);
        }
        XamlGeneratedProgram.XamlGeneratedMain();
        return 0;
    }

    /// <summary>
    /// The app that started this one again (a restore of the settings) closing: waited for, as
    /// long as it takes to put its place and settings on the disk and shut the core down, so
    /// that this start is the app, not a second start handed over to it, and its core doesn't
    /// meet the old one in the same folders. One that has gone already, or never ends, is waited
    /// for no longer.
    /// </summary>
    private static void WaitForExit(int processId)
    {
        try
        {
            using var closing = System.Diagnostics.Process.GetProcessById(processId);
            _ = closing.WaitForExit(RestartWaitMs);
        }
        catch (Exception e) when (e is ArgumentException or InvalidOperationException or System.ComponentModel.Win32Exception)
        {
            // Gone already (or not ours to wait for): on with the start.
        }
    }

    /// <summary>How long a start again (<see cref="StartOptions.After"/>) waits for the app closing.</summary>
    private const int RestartWaitMs = 30_000;

    /// <summary>
    /// Hands this start's activation (its command line) to <paramref name="running"/>, as the
    /// Windows App SDK's sample does: from a thread of its own, this one waiting with COM calls
    /// still dispatched (it is the STA the activation came in on).
    /// </summary>
    private static void RedirectTo(AppInstance running)
    {
        var activation = AppInstance.GetCurrent().GetActivatedEventArgs();
        // This start has the user's click behind it: the running app may take the foreground.
        _ = AllowSetForegroundWindow(running.ProcessId);
        nint done = CreateEventW(0, bManualReset: true, bInitialState: false, null);
        try
        {
            _ = Task.Run(() =>
            {
                try
                {
                    running.RedirectActivationToAsync(activation).AsTask().Wait();
                }
                catch (Exception)
                {
                    // The running app is ending or hung: this start ends anyway (it never opens a second app on the same data).
                }
                finally
                {
                    _ = SetEvent(done);
                }
            });
            _ = CoWaitForMultipleObjects(CwmoDispatchCalls, RedirectTimeoutMs, 1, [done], out _);
        }
        finally
        {
            _ = CloseHandle(done);
        }
    }

    private const uint CwmoDispatchCalls = 0x1;

    [LibraryImport("user32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static partial bool AllowSetForegroundWindow(uint processId);

    [LibraryImport("kernel32.dll", StringMarshalling = StringMarshalling.Utf16)]
    private static partial nint CreateEventW(nint attributes, [MarshalAs(UnmanagedType.Bool)] bool bManualReset, [MarshalAs(UnmanagedType.Bool)] bool bInitialState, string? name);

    [LibraryImport("kernel32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static partial bool SetEvent(nint handle);

    [LibraryImport("kernel32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static partial bool CloseHandle(nint handle);

    [LibraryImport("ole32.dll")]
    private static partial int CoWaitForMultipleObjects(uint flags, uint timeoutMs, uint count, nint[] handles, out uint index);
}
