using BitSpring.Model;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;

namespace BitSpring.App.Pages;

/// <summary>
/// A computer's shared folders (SMB, docs/network-sources.md): its address, the account (both
/// empty: a guest), the share for one that doesn't list its own, a name for the list. Empty for
/// "Add a computer"; for one that asked for a sign-in, its address and name filled in, and the share
/// that was being opened. Connect
/// checks it with the core and saves it (the password is kept by the core, not here); what went
/// wrong is said under the fields and the form stays. Done, <see cref="Added"/> is the computer.
/// </summary>
public sealed partial class NetworkSignInDialog : BrandDialog
{
    private readonly TextBox address = new();
    private readonly TextBox user = new();
    private readonly PasswordBox password = new();
    private readonly TextBox share = new();
    private readonly TextBox name = new();
    private readonly TextBlock error = new() { FontSize = 13, TextWrapping = TextWrapping.WrapWholeWords, Visibility = Visibility.Collapsed };
    private bool busy;

    public NetworkSignInDialog(Session session, NetSignIn ask)
        : base(session, TitleOf(session.Store.Strings, ask), 480)
    {
        var s = S;
        address.Header = s.T("net.address");
        address.PlaceholderText = s.T("net.addressHint");
        address.Text = ask.Host;
        user.Header = s.T("net.user");
        user.PlaceholderText = s.T("net.optional");
        password.Header = s.T("net.password");
        password.PlaceholderText = s.T("net.optional");
        share.Header = s.T("net.share");
        share.PlaceholderText = s.T("net.optional");
        share.Text = ask.Share ?? "";
        name.Header = s.T("net.name");
        name.PlaceholderText = s.T("net.optional");
        name.Text = ask.Name ?? "";
        error.Foreground = (Brush)Application.Current.Resources["AlarmBrush"];
        var guest = Quiet(s.T("net.guestHint"), 13);
        var shareHint = Quiet(s.T("net.shareHint"), 13);
        Content = new ScrollViewer
        {
            Content = new StackPanel { Spacing = 10, Children = { address, user, password, guest, share, shareHint, name, error } },
        };
        PrimaryButtonText = s.T("net.connect");
        CloseButtonText = s.T("pl.cancel");
        DefaultButton = ContentDialogButton.Primary;
        IsPrimaryButtonEnabled = ask.Host.Length > 0;
        address.TextChanged += (_, _) => IsPrimaryButtonEnabled = !busy && address.Text.Trim().Length > 0;
        PrimaryButtonClick += OnConnect;
        // (A computer that asked: its address is known, the account is what's wanted.)
        Opened += (_, _) => (ask.IsNew ? address : user).Focus(FocusState.Programmatic);
    }

    /// <summary>The computer connected and saved; null while not (or cancelled).</summary>
    public NetServer? Added { get; private set; }

    private static string TitleOf(Strings s, NetSignIn ask) =>
        ask.IsNew ? s.T("net.add") : s.T("net.signInTitle", ("server", ask.Name ?? ask.Host));

    private async void OnConnect(ContentDialog sender, ContentDialogButtonClickEventArgs args)
    {
        args.Cancel = true;
        if (busy || address.Text.Trim().Length == 0)
        {
            return;
        }
        busy = true;
        IsPrimaryButtonEnabled = false;
        error.Visibility = Visibility.Collapsed;
        var (server, problem) = await Session.Network.AddComputerAsync(address.Text, user.Text, password.Password, name.Text, share.Text);
        busy = false;
        if (server is not null)
        {
            Added = server;
            Hide();
            return;
        }
        error.Text = problem ?? "";
        error.Visibility = Ui.ShownIf(error.Text);
        IsPrimaryButtonEnabled = address.Text.Trim().Length > 0;
    }
}
