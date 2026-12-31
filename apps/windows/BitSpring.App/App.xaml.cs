using System.Reflection;
using BitSpring.Core;
using BitSpring.Model;
using Microsoft.UI.Xaml;

namespace BitSpring.App;

/// <summary>
/// The app: reads the command line (<see cref="StartOptions"/>), takes the old web UI's settings
/// over on the first start of a build that replaces the Tauri app (<see cref="WebImport"/>), and
/// opens the main window; then takes what a second start of the same build hands over
/// (<see cref="Program"/>, <see cref="SingleInstance"/>).
/// </summary>
public partial class App : Application
{
    private MainWindow? window;

    public App()
    {
        InitializeComponent();
    }

    /// <summary>The build this is (BitSpringChannel in Directory.Build.props, kept in the assembly's metadata).</summary>
    public static AppBuild Build { get; } = Channels.Parse(
        typeof(App).Assembly.GetCustomAttributes<AssemblyMetadataAttribute>().FirstOrDefault(a => a.Key == "BitSpringChannel")?.Value);

    protected override async void OnLaunched(LaunchActivatedEventArgs args)
    {
        if (Build == AppBuild.Website)
        {
            // The installer's shortcuts carry the Tauri app's AppUserModelID (its identifier): with
            // the same one the window groups under them in the taskbar, and a pinned BitSpring stays one.
            _ = SetCurrentProcessExplicitAppUserModelID(CoreFolders.WebsiteIdentifier);
        }
        // (The first argument is the program itself.)
        var options = StartOptions.Parse(Environment.GetCommandLineArgs()[1..], Build);
        if (options.Snapshot is { } snapshot)
        {
            // A snapshot runs unattended: what stops it is written beside where the picture was to go.
            UnhandledException += (_, e) => File.WriteAllText(snapshot + ".error.txt", e.Exception.ToString());
        }
        else if (options is { Core: CoreChoice.Real, DebugTask: null })
        {
            NoteCrashes(CoreFolders.Standard(options.Folders).Data);
        }
        if (options.DebugTask is { } task)
        {
            // (A release build has none of these tasks: it only quits, and never opens a window for them.)
#if DEBUG
            await DebugTasks.RunAsync(task);
#else
            _ = task;
#endif
            Exit();
            return;
        }
#if DEBUG
        if (options.Open == "importing" && options.Snapshot is { } importingShot)
        {
            // (A look at the window the import shows, out of sight like every snapshot.)
            var look = new ImportWindow(options);
            look.ShowInBackground();
            await Snapshot.TakeAsync(look, look.Handle, importingShot, xaml: true);
            return;
        }
#endif
        ImportWindow? waiting = null;
        if (options.Core == CoreChoice.Real && options.Channel.ImportsWebSettings())
        {
            // The first start of the website's or the Store's build: the Tauri app's settings,
            // read before the main window (and the core, which reads none of them) start, so
            // that they are the ones it starts with: its output, exclusive mode, processing and
            // language aren't things to change under a running player. A read takes a second or
            // two; one that takes longer (WebView2's first start on the machine: up to the
            // time-box) shows a small window saying what it waits for, so that a start is never
            // a long nothing.
            var folders = CoreFolders.Standard(options.Folders);
            if (WebImport.Needed(folders.Data))
            {
                var importing = WebImport.RunAsync(folders.Data, cancel => WebProfile.ReadAsync(WebProfile.UserDataOf(folders.LocalData), cancel));
                if (!options.Background && await Task.WhenAny(importing, Task.Delay(ImportWindow.After)) != importing)
                {
                    waiting = new ImportWindow(options);
                    waiting.Activate();
                }
                await importing;
            }
        }
        window = new MainWindow(options);
        if (options.Background)
        {
            // Out of sight: shown (so that XAML lays out and draws) but never activated.
            window.ShowInBackground();
        }
        else
        {
            window.Activate();
        }
        // (After the main window is there: the last window closing ends the app.)
        waiting?.Close();
        TakeEarlySecondStarts();
    }

    /// <summary>
    /// Keeps a note of what brings the app down, for the listener to read at the next start and
    /// pass on if they choose (<see cref="CrashNotes"/>; the core notes its own errors in the same
    /// file): what the UI thread didn't catch, and what no other thread did. The app goes down as
    /// it would have.
    /// </summary>
    private void NoteCrashes(string dataFolder)
    {
        string system = $"Windows ({Environment.OSVersion.Version}), {System.Runtime.InteropServices.RuntimeInformation.OSArchitecture}";
        UnhandledException += (_, e) => CrashNotes.Note(dataFolder, Session.Version, system, "UI", e.Exception);
        AppDomain.CurrentDomain.UnhandledException += (_, e) =>
        {
            if (e.ExceptionObject is Exception error)
            {
                CrashNotes.Note(dataFolder, Session.Version, system, Thread.CurrentThread.Name ?? "unnamed", error);
            }
        };
    }

    // MARK: Second starts

    private static readonly Lock SecondStarts = new();

    /// <summary>The UI thread's queue, once the main window is there; till then second starts wait in <see cref="early"/>.</summary>
    private static Microsoft.UI.Dispatching.DispatcherQueue? ui;

    private static readonly List<StartOptions> early = [];

    /// <summary>
    /// Another start of this build handed its command line over (<see cref="Program"/>): on a
    /// thread of the system's. Its files and folders are queued, never played, and the window
    /// comes forward (<see cref="SingleInstance"/>), on the UI thread.
    /// </summary>
    internal static void OnSecondStart(Microsoft.Windows.AppLifecycle.AppActivationArguments activation)
    {
        if (activation.Data is not Windows.ApplicationModel.Activation.ILaunchActivatedEventArgs launch)
        {
            return;
        }
        var asked = SingleInstance.Forwarded(launch.Arguments ?? "", Build);
        Microsoft.UI.Dispatching.DispatcherQueue? queue;
        lock (SecondStarts)
        {
            queue = ui;
            if (queue is null)
            {
                early.Add(asked);
                return;
            }
        }
        queue.TryEnqueue(() => ((App)Current).window?.TakeSecondStart(asked));
    }

    private void TakeEarlySecondStarts()
    {
        StartOptions[] waitingStarts;
        lock (SecondStarts)
        {
            ui = window!.DispatcherQueue;
            waitingStarts = early.ToArray();
            early.Clear();
        }
        foreach (var asked in waitingStarts)
        {
            window!.TakeSecondStart(asked);
        }
    }

    [System.Runtime.InteropServices.LibraryImport("shell32.dll", StringMarshalling = System.Runtime.InteropServices.StringMarshalling.Utf16)]
    private static partial int SetCurrentProcessExplicitAppUserModelID(string appId);
}

#if DEBUG
/// <summary>The tests' tasks (<see cref="StartOptions.DebugTask"/>): no window, no core; a line of result in <c>&lt;folder&gt;\result.txt</c>.</summary>
internal static class DebugTasks
{
    public static async Task RunAsync((string Task, string Folder, string? Values) task)
    {
        string result;
        try
        {
            Directory.CreateDirectory(task.Folder);
            if (task.Task == "web-profile-make")
            {
                var values = System.Text.Json.JsonSerializer.Deserialize(File.ReadAllText(task.Values ?? throw new ArgumentException("--web-values is missing")), WebJson.Default.DictionaryStringString) ?? [];
                using var cancel = new CancellationTokenSource(TimeSpan.FromSeconds(30));
                await WebProfile.MakeAsync(task.Folder, values, cancel.Token);
                result = "made " + values.Count;
            }
            else
            {
                string data = Path.Join(task.Folder, "data");
                string userData = WebProfile.UserDataOf(Path.Join(task.Folder, "local"));
                var outcome = await WebImport.RunAsync(data, cancel => WebProfile.ReadAsync(userData, cancel), TimeSpan.FromSeconds(30));
                result = outcome.ToString();
            }
        }
        catch (Exception e)
        {
            result = "error " + e;
        }
        File.WriteAllText(Path.Join(task.Folder, "result.txt"), result);
    }
}
#endif
