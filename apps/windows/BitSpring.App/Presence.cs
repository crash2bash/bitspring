using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Data;

namespace BitSpring.App;

/// <summary>
/// Whether a value is there, as the bindings need it. A compiled binding (x:Bind) never calls a
/// function whose argument went back to null: it keeps what it showed before (an InfoBar stays
/// open, an empty line keeps its room). A converter on a plain property path does get the null,
/// so a value that may be null is bound through one of these, never through a function
/// (App.xaml has them by name: TextShown, SetShown, NullShown, IsSet, AnyShown, NoneShown).
/// The main window, a Window and not an element, can't look converters up: it binds to the
/// stores' plain yes/no properties instead.
/// </summary>
public sealed partial class Presence : IValueConverter
{
    public PresenceTest Test { get; set; }

    public object Convert(object value, Type targetType, object parameter, string language)
    {
        bool yes = Test switch
        {
            PresenceTest.Text => value is string { Length: > 0 },
            PresenceTest.Null => value is null,
            PresenceTest.Any => value is System.Collections.IEnumerable list && list.GetEnumerator().MoveNext(),
            PresenceTest.None => value is System.Collections.IEnumerable list && !list.GetEnumerator().MoveNext(),
            _ => value is not null,
        };
        return targetType == typeof(bool) || targetType == typeof(bool?) ? yes : yes ? Visibility.Visible : Visibility.Collapsed;
    }

    public object ConvertBack(object value, Type targetType, object parameter, string language) =>
        throw new NotSupportedException();
}

public enum PresenceTest
{
    /// <summary>Not null.</summary>
    Set,
    /// <summary>Words, not null nor empty.</summary>
    Text,
    /// <summary>Null.</summary>
    Null,
    /// <summary>A list with something in it.</summary>
    Any,
    /// <summary>A list that is there and empty (a null list is neither).</summary>
    None,
}
