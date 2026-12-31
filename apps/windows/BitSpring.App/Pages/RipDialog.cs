using Microsoft.UI.Xaml.Controls;

namespace BitSpring.App.Pages;

/// <summary>
/// "Verify the rip", asked before anything goes out: what is compared with whom, and that only the
/// lengths of the disc's tracks are sent (Library.svelte's question). Verify is its primary key.
/// </summary>
public sealed partial class RipDialog : BrandDialog
{
    public RipDialog(Session session)
        : base(session, session.Store.Strings.T("rip.check"), 480)
    {
        Content = Quiet(S.T("rip.ask"), 14);
        PrimaryButtonText = S.T("rip.go");
        CloseButtonText = S.T("pl.cancel");
        DefaultButton = ContentDialogButton.Primary;
    }
}
