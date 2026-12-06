using BitSpring.Core;
using BitSpring.Model;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.Web.WebView2.Core;

namespace BitSpring.App.Pages;

/// <summary>
/// A service's sign-in page in a window of the app's own (native.rs's login window; the Apple
/// app's sheet): the listener types their login and password into the service's own page, which
/// the app never reads. When the page goes to the address the core waits for, that address is
/// the answer (sent once, the navigation itself stopped); the window closed before then is a
/// "no", sent once (<see cref="SignInRule"/>) and only while the core is still up. Owned by the
/// main window for the app's whole life (<see cref="MainWindow"/>), opened only by the listener's
/// Sign in on the real core.
/// </summary>
/// <remarks>
/// Nothing of the sign-in stays (as Android's SignInSheet): the page runs in an InPrivate profile
/// whose data lives in the core's local (not roaming) folder, and its browsing data is cleared
/// before the window goes, so a Sign out then Sign in can't quietly reuse the old account.
/// </remarks>
public sealed partial class LoginWindow : Window
{
    /// <summary>How long the clearing may hold the window's closing up.</summary>
    private static readonly TimeSpan ClearWait = TimeSpan.FromSeconds(2);

    private readonly SignInRule rule;
    private readonly StreamingStore streaming;
    private readonly Func<bool> coreUp;
    private readonly WebView2 web = new();
    private bool quiet;
    private bool closing;
    private bool cleared;

    /// <param name="coreUp">Whether the core still listens (not after the app began to close): the "no" is said only then.</param>
    public LoginWindow(LoginPage page, StreamingStore streaming, Strings strings, Func<bool> coreUp)
    {
        rule = new SignInRule(page);
        this.streaming = streaming;
        this.coreUp = coreUp;
        Title = strings.T("stream.signIn", ("service", Streaming.ServiceName(streaming.Service)));
        Content = new Grid { Children = { web } };
        AppWindow.Resize(new Windows.Graphics.SizeInt32(520, 720));
        // The listener's own close: the browsing data goes first, then the window.
        AppWindow.Closing += OnClosing;
        Closed += OnClosed;
        _ = OpenAsync(page.Url);
    }

    /// <summary>Closed because the model has its answer (or none is waited for): nothing more is said to the core.</summary>
    public void CloseQuietly()
    {
        quiet = true;
        _ = CloseClearedAsync();
    }

    /// <summary>
    /// The app is closing (on the UI thread, which can't wait here): the window goes at once,
    /// saying nothing, so it can't keep the process alive after the core is shut down. Its
    /// profile is InPrivate: nothing of it was kept anyway.
    /// </summary>
    public void CloseNow()
    {
        quiet = true;
        cleared = true;
        Close();
    }

    private async Task OpenAsync(string url)
    {
        try
        {
            string data = Path.Join(CoreFolders.Standard(Session.Current.Options.Folders).LocalData, "WebView2");
            var environment = await CoreWebView2Environment.CreateWithOptionsAsync(null, data, new CoreWebView2EnvironmentOptions());
            var options = environment.CreateCoreWebView2ControllerOptions();
            options.IsInPrivateModeEnabled = true;
            await web.EnsureCoreWebView2Async(environment, options);
            if (closing)
            {
                return;
            }
            web.CoreWebView2.NavigationStarting += OnNavigationStarting;
            web.CoreWebView2.NewWindowRequested += (_, e) =>
            {
                // (A page's pop-up opens here, in the same window: the sign-in stays in one place.)
                e.Handled = true;
                if (OnAddress(e.Uri))
                {
                    web.CoreWebView2.Navigate(e.Uri);
                }
            };
            web.CoreWebView2.Navigate(url);
        }
        catch (Exception)
        {
            // No WebView2 runtime: the sign-in is given up, as if the window were closed.
            Close();
        }
    }

    private void OnNavigationStarting(CoreWebView2 sender, CoreWebView2NavigationStartingEventArgs e) =>
        e.Cancel = !OnAddress(e.Uri);

    /// <summary>A navigation about to happen: the answer when it is the address waited for. Whether to let it go on.</summary>
    private bool OnAddress(string url)
    {
        var (send, allow) = rule.Navigation(url);
        if (send is not null && coreUp())
        {
            _ = streaming.LoginRedirectedAsync(send);
        }
        return allow;
    }

    private void OnClosing(AppWindow sender, AppWindowClosingEventArgs e)
    {
        if (cleared)
        {
            return;
        }
        e.Cancel = true;
        _ = CloseClearedAsync();
    }

    /// <summary>The cookies and the storage of every site the page visited go, then the window (a moment at most).</summary>
    private async Task CloseClearedAsync()
    {
        if (closing)
        {
            return;
        }
        closing = true;
        try
        {
            if (web.CoreWebView2 is { } core)
            {
                await core.Profile.ClearBrowsingDataAsync().AsTask().WaitAsync(ClearWait);
            }
        }
        catch (Exception)
        {
            // (Gone already, or too slow: the profile is InPrivate, nothing of it is kept.)
        }
        cleared = true;
        Close();
    }

    private void OnClosed(object sender, WindowEventArgs args)
    {
        closing = true;
        bool tell = rule.Closed();
        web.Close();
        if (tell && !quiet && coreUp())
        {
            _ = streaming.LoginClosedAsync();
        }
    }
}
