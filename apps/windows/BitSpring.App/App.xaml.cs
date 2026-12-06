using System.Reflection;
using BitSpring.Core;
using BitSpring.Model;
using Microsoft.UI.Xaml;

namespace BitSpring.App;

/// <summary>
/// The app: reads the command line (<see cref="StartOptions"/>), takes the old web UI's settings
/// over on the first start of a build that replaces the Tauri app (<see cref="WebImport"/>), and
/// opens the main window.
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
        var options = StartOptions.Parse([.. Environment.GetCommandLineArgs().Skip(1)], Build);
        if (options.Snapshot is { } snapshot)
        {
            // A snapshot runs unattended: what stops it is written beside where the picture was to go.
            UnhandledException += (_, e) => File.WriteAllText(snapshot + ".error.txt", e.Exception.ToString());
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
        if (options.Core == CoreChoice.Real && options.Channel.ImportsWebSettings())
        {
            // The first start of the website's or the Store's build: the Tauri app's settings,
            // read before the window (and the core, which reads none of them) start.
            var folders = CoreFolders.Standard(options.Folders);
            await WebImport.RunAsync(folders.Data, cancel => WebProfile.ReadAsync(WebProfile.UserDataOf(folders.LocalData), cancel));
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
