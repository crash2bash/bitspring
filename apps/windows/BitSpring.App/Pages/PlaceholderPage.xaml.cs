using System.ComponentModel;
using BitSpring.Model;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Navigation;

namespace BitSpring.App.Pages;

/// <summary>The Library and Equalizer sections until their stages: their empty states' words, in the UI's language.</summary>
public sealed partial class PlaceholderPage : Page
{
    public const string Library = "library";
    public const string Equalizer = "equalizer";

    private string which = Library;

    public PlaceholderPage()
    {
        InitializeComponent();
        Loaded += (_, _) => Session.Current.Store.PropertyChanged += OnStoreChanged;
        Unloaded += (_, _) => Session.Current.Store.PropertyChanged -= OnStoreChanged;
    }

    protected override void OnNavigatedTo(NavigationEventArgs e)
    {
        which = e.Parameter as string ?? Library;
        Show();
    }

    private void OnStoreChanged(object? sender, PropertyChangedEventArgs e)
    {
        if (e.PropertyName == nameof(PlayerStore.Strings))
        {
            Show();
        }
    }

    private void Show()
    {
        var s = Session.Current.Store.Strings;
        if (which == Equalizer)
        {
            Glyph.Glyph = "";
            Heading.Text = s.T("eq.emptyTitle");
            Body.Text = s.T("eq.emptyText");
        }
        else
        {
            Glyph.Glyph = "";
            Heading.Text = s.T("lib.empty");
            Body.Text = s.T("lib.emptyDesktop");
        }
    }
}
