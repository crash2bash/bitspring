using BitSpring.Model;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;

namespace BitSpring.App.Pages;

/// <summary>
/// A preset pasted as text: the core reads it (Equalizer APO, AutoEQ, …) under the name typed,
/// or "My EQ" in the UI's language; it plays on the output, and the dialog closes. A refusal is
/// said here and the dialog stays.
/// </summary>
public sealed partial class PasteDialog : ContentDialog
{
    /// <summary>What a preset in Equalizer APO's words looks like (the web's placeholder: a file's lines, in no language).</summary>
    private const string Sample = "Preamp: -6.4 dB\nFilter 1: ON LSC Fc 105 Hz Gain 6.0 dB Q 0.70\nFilter 2: ON PK Fc 2700 Hz Gain -3.1 dB Q 1.41";

    private readonly Session session;
    private bool busy;

    public PasteDialog(Session session)
    {
        this.session = session;
        InitializeComponent();
        PresetText.PlaceholderText = Sample;
        Opened += (_, _) => PresetText.Focus(FocusState.Programmatic);
    }

    public PlayerStore Store => session.Store;

    private void OnTextChanged(object sender, TextChangedEventArgs e) => IsPrimaryButtonEnabled = !busy && PresetText.Text.Trim().Length > 0;

    private async void OnImport(ContentDialog sender, ContentDialogButtonClickEventArgs args)
    {
        args.Cancel = true;
        if (busy || PresetText.Text.Trim().Length == 0)
        {
            return;
        }
        busy = true;
        IsPrimaryButtonEnabled = false;
        var s = Store.Strings;
        bool ok = await session.Eq.ImportTextAsync(PresetText.Text, NameBox.Text, s.T("eq.defaultName"));
        busy = false;
        if (ok)
        {
            Hide();
            return;
        }
        ErrorText.Text = session.Eq.Error is { } error ? s.ErrorText(error) : "";
        ErrorText.Visibility = Ui.ShownIf(ErrorText.Text);
        IsPrimaryButtonEnabled = PresetText.Text.Trim().Length > 0;
    }
}
