using System.ComponentModel;
using BitSpring.Model;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;

namespace BitSpring.App.Pages;

/// <summary>
/// The music folders dialog. Its keys don't close it: "Add folder" opens the folder picker,
/// "Skip a folder…" starts the walk (and is "Back" while it is on); only Close does. The library
/// store does the work and says how it went (<see cref="LibraryStore.FolderList"/>, its scan).
/// </summary>
public sealed partial class FoldersDialog : ContentDialog
{
    private readonly Session session;

    public FoldersDialog(Session session)
    {
        this.session = session;
        InitializeComponent();
        Library.PropertyChanged += OnLibraryChanged;
        Closed += (_, _) =>
        {
            Library.PropertyChanged -= OnLibraryChanged;
            Library.EndSkip();
        };
        SetSkipKey();
    }

    public LibraryStore Library => session.Library;

    private void OnLibraryChanged(object? sender, PropertyChangedEventArgs e)
    {
        if (e.PropertyName is nameof(LibraryStore.SkipChoices) or nameof(LibraryStore.Strings) or nameof(LibraryStore.Status))
        {
            SetSkipKey();
        }
    }

    /// <summary>"Skip a folder…", or "Back" during the walk; none while there is no folder to skip in.</summary>
    private void SetSkipKey()
    {
        var s = Library.Strings;
        bool walking = Library.SkipChoices is not null;
        bool any = Library.Status is { Folders.Count: > 0 };
        SecondaryButtonText = walking ? s.T("lib.back") : any ? s.T("lib.skipFolder") : "";
    }

    private void OnAddFolder(ContentDialog sender, ContentDialogButtonClickEventArgs args)
    {
        args.Cancel = true;
        _ = Opening.AddLibraryFoldersAsync(session);
    }

    private void OnSkipKey(ContentDialog sender, ContentDialogButtonClickEventArgs args)
    {
        args.Cancel = true;
        _ = Library.SkipChoices is null ? Library.StartSkipAsync() : Library.SkipBackAsync();
    }

    private void OnRescan(object sender, RoutedEventArgs e) => _ = Library.RescanAsync();

    private void OnRemove(object sender, RoutedEventArgs e)
    {
        if ((sender as FrameworkElement)?.Tag is string path)
        {
            _ = Library.RemoveFolderAsync(path);
        }
    }

    private void OnInclude(object sender, RoutedEventArgs e)
    {
        if ((sender as FrameworkElement)?.Tag is string path)
        {
            _ = Library.IncludeFolderAsync(path);
        }
    }

    private void OnSkip(object sender, RoutedEventArgs e)
    {
        if ((sender as FrameworkElement)?.Tag is LibrarySubfolder folder)
        {
            _ = Library.SkipAsync(folder);
        }
    }

    /// <summary>A folder with folders inside: into it.</summary>
    private void OnChoiceClick(object sender, ItemClickEventArgs e)
    {
        if (e.ClickedItem is SkipChoice { Folder.HasSubfolders: true } choice)
        {
            _ = Library.EnterAsync(choice.Folder);
        }
    }
}
