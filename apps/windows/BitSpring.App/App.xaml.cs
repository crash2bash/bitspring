using Microsoft.UI.Xaml;

namespace BitSpring.App;

/// <summary>The app: reads the command line (<see cref="StartOptions"/>) and opens the main window.</summary>
public partial class App : Application
{
    private MainWindow? window;

    public App()
    {
        InitializeComponent();
    }

    protected override void OnLaunched(LaunchActivatedEventArgs args)
    {
        // (The first argument is the program itself.)
        var options = StartOptions.Parse([.. Environment.GetCommandLineArgs().Skip(1)]);
        if (options.Snapshot is { } snapshot)
        {
            // A snapshot runs unattended: what stops it is written beside where the picture was to go.
            UnhandledException += (_, e) => File.WriteAllText(snapshot + ".error.txt", e.Exception.ToString());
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
}
