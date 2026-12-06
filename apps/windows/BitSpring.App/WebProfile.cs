using System.Runtime.InteropServices;
using System.Text.Json;
using BitSpring.Model;
using Microsoft.Web.WebView2.Core;
using Windows.Storage.Streams;

namespace BitSpring.App;

/// <summary>
/// The Tauri app's web UI kept its settings in localStorage, in its WebView2 profile: Tauri gave
/// WebView2 the user data folder <c>%LOCALAPPDATA%\&lt;identifier&gt;</c>, and WebView2 keeps the profile
/// in <c>EBWebView</c> inside it (for the Store's app Windows redirects
/// that folder into the package, and the same package sees it at that path), origin
/// <c>http://tauri.localhost</c>. This reads them once for <see cref="WebImport"/>, the way the
/// Mac app does: only <c>EBWebView\Default\Local Storage</c> is copied, into a user data folder of
/// its own in the temporary folder (the old profile is never opened, let alone changed), and a WebView2 that is
/// never shown opens a blank page of that origin there and reads localStorage.
/// </summary>
/// <remarks>
/// The blank page is served the way Tauri served its pages (wry's WebResourceRequested
/// handler for <c>http://tauri.localhost/*</c>), so the origin is exactly the old one; nothing is
/// loaded from anywhere. The WebView2 runs with its background networking off.
/// </remarks>
internal static partial class WebProfile
{
    /// <summary>The origin the Tauri app's pages had on Windows (wry, http scheme).</summary>
    public const string Origin = "http://tauri.localhost";

    /// <summary>The folder WebView2 keeps a user data folder's profile in.</summary>
    private const string Profile = "EBWebView";

    /// <summary>The Tauri app's WebView2 user data folder for the build whose local data folder is <paramref name="localData"/>: that folder itself (Tauri's <c>app_local_data_dir</c>).</summary>
    public static string UserDataOf(string localData) => localData;

    private const string Blank = "<!doctype html><meta charset=\"utf-8\"><title></title>";

    private const string BrowserArguments =
        "--disable-background-networking --disable-component-update --disable-sync --disable-domain-reliability --no-first-run";

    /// <summary>
    /// localStorage of <see cref="Origin"/> in the WebView2 user data folder <paramref name="userData"/>:
    /// <see cref="WebStorage.None"/> when there is none. Throws when it can't be read (no
    /// WebView2 runtime, a profile it can't open): <see cref="WebImport"/> tries again at a later
    /// start. On the UI thread (WebView2 wants one with a message loop).
    /// </summary>
    public static async Task<WebStorage> ReadAsync(string userData, CancellationToken cancel)
    {
        string source = Path.Join(userData, Profile, "Default", "Local Storage");
        if (!Directory.Exists(source))
        {
            return WebStorage.None;
        }
        string copy = Path.Join(Path.GetTempPath(), "BitSpring-web-import-" + Guid.NewGuid().ToString("N"));
        try
        {
            CopyFolder(source, Path.Join(copy, Profile, "Default", "Local Storage"));
            var values = await WithPageAsync(copy, cancel, async core =>
            {
                string answer = await core.ExecuteScriptAsync(
                    "JSON.stringify(Object.fromEntries(Object.keys(localStorage).map(k => [k, localStorage.getItem(k)])))");
                // ExecuteScriptAsync answers JSON: here a string holding the object's JSON.
                string json = JsonSerializer.Deserialize(answer, WebJson.Default.String) ?? "{}";
                return JsonSerializer.Deserialize(json, WebJson.Default.DictionaryStringString) ?? [];
            });
            return new WebStorage { Values = values };
        }
        finally
        {
            DeleteSoon(copy);
        }
    }

    /// <summary>
    /// For the tests (debug builds): a new profile in the user data folder <paramref name="userData"/> whose
    /// localStorage of <see cref="Origin"/> holds <paramref name="values"/>, as the Tauri app's web
    /// UI would have left it.
    /// </summary>
    public static async Task MakeAsync(string userData, IReadOnlyDictionary<string, string> values, CancellationToken cancel)
    {
        string script = "(() => { const v = " + JsonSerializer.Serialize(new Dictionary<string, string>(values), WebJson.Default.DictionaryStringString)
            + "; localStorage.clear(); for (const k in v) localStorage.setItem(k, v[k]); return localStorage.length; })()";
        await WithPageAsync(userData, cancel, async core =>
        {
            await core.ExecuteScriptAsync(script);
            return true;
        });
    }

    /// <summary>
    /// Opens a never-shown WebView2 on the profile <paramref name="userData"/>, at a blank page of
    /// <see cref="Origin"/>, runs <paramref name="use"/> there, then closes it and waits for its
    /// browser to end (so that what it wrote is on disk and the folder can go).
    /// </summary>
    private static async Task<T> WithPageAsync<T>(string userData, CancellationToken cancel, Func<CoreWebView2, Task<T>> use)
    {
        // (Throws when there is no runtime: nothing more is tried.)
        _ = CoreWebView2Environment.GetAvailableBrowserVersionString();
        nint hwnd = Win32Hidden.Create();
        CoreWebView2Controller? controller = null;
        var exited = new TaskCompletionSource();
        try
        {
            var options = new CoreWebView2EnvironmentOptions { AdditionalBrowserArguments = BrowserArguments };
            var environment = await CoreWebView2Environment.CreateWithOptionsAsync(null, userData, options);
            environment.BrowserProcessExited += (_, _) => exited.TrySetResult();
            controller = await environment.CreateCoreWebView2ControllerAsync(CoreWebView2ControllerWindowReference.CreateFromWindowHandle((ulong)hwnd));
            controller.IsVisible = false;
            var core = controller.CoreWebView2;
            core.Settings.IsScriptEnabled = true;
            core.Settings.AreDevToolsEnabled = false;
            // (Nothing is looked up anywhere: the page is ours, and empty.)
            core.Settings.IsReputationCheckingRequired = false;
            core.Settings.IsPasswordAutosaveEnabled = false;
            core.Settings.IsGeneralAutofillEnabled = false;
            core.AddWebResourceRequestedFilter(Origin + "/*", CoreWebView2WebResourceContext.All);
            core.WebResourceRequested += (_, e) =>
            {
                var stream = new InMemoryRandomAccessStream();
                using (var writer = new DataWriter(stream.GetOutputStreamAt(0)))
                {
                    writer.WriteString(Blank);
                    writer.StoreAsync().AsTask().GetAwaiter().GetResult();
                    writer.DetachStream();
                }
                e.Response = environment.CreateWebResourceResponse(stream, 200, "OK", "Content-Type: text/html; charset=utf-8");
            };
            var loaded = new TaskCompletionSource<bool>();
            core.NavigationCompleted += (_, e) => loaded.TrySetResult(e.IsSuccess);
            core.Navigate(Origin + "/index.html");
            using (cancel.Register(() => loaded.TrySetCanceled()))
            {
                if (!await loaded.Task)
                {
                    throw new InvalidOperationException("the blank page of " + Origin + " didn't load");
                }
            }
            cancel.ThrowIfCancellationRequested();
            return await use(core);
        }
        finally
        {
            if (controller is not null)
            {
                controller.Close();
                // (Its browser writes localStorage out as it ends: a moment, at most a few seconds.)
                await Task.WhenAny(exited.Task, Task.Delay(TimeSpan.FromSeconds(5), CancellationToken.None));
            }
            Win32Hidden.Destroy(hwnd);
        }
    }

    private static void CopyFolder(string from, string to)
    {
        Directory.CreateDirectory(to);
        foreach (string file in Directory.EnumerateFiles(from))
        {
            // (Read with sharing: the old app's files are only read, whoever else has them open.)
            using var input = new FileStream(file, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
            using var output = File.Create(Path.Join(to, Path.GetFileName(file)));
            input.CopyTo(output);
        }
        foreach (string folder in Directory.EnumerateDirectories(from))
        {
            CopyFolder(folder, Path.Join(to, Path.GetFileName(folder)));
        }
    }

    /// <summary>Deletes the copy; a file the ended browser still held goes on a later try, or with the temporary folder.</summary>
    private static void DeleteSoon(string folder)
    {
        _ = Task.Run(async () =>
        {
            for (int attempt = 0; attempt < 10 && Directory.Exists(folder); attempt++)
            {
                try
                {
                    Directory.Delete(folder, recursive: true);
                }
                catch (Exception e) when (e is IOException or UnauthorizedAccessException)
                {
                    await Task.Delay(500);
                }
            }
        });
    }

    /// <summary>A window for the WebView2 to belong to: a top-level popup, never shown, never in the taskbar.</summary>
    private static partial class Win32Hidden
    {
        private const uint WsPopup = 0x80000000;
        private const uint WsExToolWindow = 0x00000080;
        private const uint WsExNoActivate = 0x08000000;

        public static nint Create()
        {
            nint hwnd = CreateWindowExW(WsExToolWindow | WsExNoActivate, "STATIC", "", WsPopup, 0, 0, 1, 1, 0, 0, 0, 0);
            return hwnd != 0 ? hwnd : throw new InvalidOperationException("no window for the WebView2: " + Marshal.GetLastPInvokeError());
        }

        public static void Destroy(nint hwnd) => DestroyWindow(hwnd);

        [LibraryImport("user32.dll", SetLastError = true, StringMarshalling = StringMarshalling.Utf16)]
        private static partial nint CreateWindowExW(uint exStyle, string className, string windowName, uint style, int x, int y, int width, int height, nint parent, nint menu, nint instance, nint param);

        [LibraryImport("user32.dll")]
        [return: MarshalAs(UnmanagedType.Bool)]
        private static partial bool DestroyWindow(nint hwnd);
    }
}

/// <summary>The JSON the profile reader reads and writes (source-generated, as the model's).</summary>
[System.Text.Json.Serialization.JsonSerializable(typeof(string))]
[System.Text.Json.Serialization.JsonSerializable(typeof(Dictionary<string, string>))]
internal sealed partial class WebJson : System.Text.Json.Serialization.JsonSerializerContext;
