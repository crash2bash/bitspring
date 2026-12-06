namespace BitSpring.Core;

/// <summary>
/// What each build of the app (<see cref="AppBuild"/>, set at build time by
/// <c>BitSpringChannel</c> in apps/windows/Directory.Build.props) is: its folders, whether it
/// updates itself, has the streaming services, takes the old web UI's settings over, and lets the
/// command line pick other folders.
/// </summary>
/// <remarks>
/// <list type="table">
/// <listheader><term>Build</term><description>Folders · updates · streaming · settings import · <c>--folders=</c></description></listheader>
/// <item><term>Development</term><description><c>app.bitspring.dev</c> · no · yes · no · yes</description></item>
/// <item><term>Website</term><description><c>dev.local.hifi</c> · yes · yes · yes · no</description></item>
/// <item><term>Store</term><description><c>app.bitspring.player</c> · no (the Store does) · no · yes · no</description></item>
/// </list>
/// </remarks>
public static class Channels
{
    /// <summary>
    /// The build named <paramref name="name"/> (<c>Dev</c>, <c>Website</c>, <c>Store</c>, in any
    /// case; the assembly's <c>BitSpringChannel</c>); anything else is the development build,
    /// which updates nothing and touches no released app's folders.
    /// </summary>
    public static AppBuild Parse(string? name) => name?.Trim().ToLowerInvariant() switch
    {
        "website" => AppBuild.Website,
        "store" => AppBuild.Store,
        _ => AppBuild.Development,
    };

    /// <summary>The name <c>bitspring_start</c> takes for the build: <c>dev</c>, <c>website</c>, <c>store</c>.</summary>
    public static string CoreName(this AppBuild build) => build switch
    {
        AppBuild.Website => "website",
        AppBuild.Store => "store",
        _ => "dev",
    };

    /// <summary>
    /// The build updates itself (the website's; the core still says no in a debug build). The
    /// Store's is updated by the Store, and a development build is nobody's install.
    /// </summary>
    public static bool UpdatesItself(this AppBuild build) => build == AppBuild.Website;

    /// <summary>Qobuz and TIDAL: not in the Store's build (its core is built without them, as the Tauri Store app was).</summary>
    public static bool HasStreaming(this AppBuild build) => build != AppBuild.Store;

    /// <summary>
    /// The first start takes over the settings the Tauri app's web UI kept in its WebView2 profile
    /// (the builds that replace a Tauri app: the website's and the Store's).
    /// </summary>
    public static bool ImportsWebSettings(this AppBuild build) => build != AppBuild.Development;

    /// <summary>
    /// <c>--folders=</c> is heard: only by the development build. A released build keeps to its
    /// own folders, whatever a shortcut's command line says.
    /// </summary>
    public static bool LetsFoldersChange(this AppBuild build) => build == AppBuild.Development;
}
