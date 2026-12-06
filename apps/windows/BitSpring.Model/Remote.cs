using System.Globalization;
using System.Text;

namespace BitSpring.Model;

/// <summary>
/// The phone remote (<c>remote_status</c>, <c>remote_enable</c>, <c>remote_new_address</c>): on
/// or off, and where a phone finds it. Switched on, the core listens on the local network.
/// </summary>
public sealed record RemoteStatus
{
    public bool Enabled { get; set; }
    /// <summary>The address a phone opens, while the remote is on and listening.</summary>
    public string? Url { get; set; }
    /// <summary>The address as a QR code: SVG markup, made by the core (<see cref="QrCode"/> reads it).</summary>
    public string? Qr { get; set; }
    /// <summary>Why it didn't start, as the core says it.</summary>
    public string? Error { get; set; }
}

/// <summary>
/// The phone remote's QR code as the core makes it (remote.rs's <c>qr_svg</c>, the <c>qrcode</c>
/// crate's SVG): a light square of <see cref="Size"/> units with dark rectangles on it. Read from
/// that markup so the screen draws it with its own means; the crate writes one <c>&lt;path&gt;</c>
/// of rectangles, each <c>M{x} {y}h{w}v{h}H{x}V{y}</c>. The Apple app's QrCode.swift.
/// </summary>
public sealed record QrCode(int Size, IReadOnlyList<QrCode.Module> Dark)
{
    /// <summary>A dark rectangle, in the square's units.</summary>
    public readonly record struct Module(int X, int Y, int Width, int Height);

    /// <summary>The code in <paramref name="svg"/>, or null when it isn't the crate's markup.</summary>
    public static QrCode? Read(string? svg)
    {
        if (svg is null || Attribute("viewBox", svg) is not { } box || Attribute("d", svg) is not { } d)
        {
            return null;
        }
        int[] numbers = [.. box.Split(' ', StringSplitOptions.RemoveEmptyEntries).Select(n => int.TryParse(n, NumberStyles.None, CultureInfo.InvariantCulture, out int v) ? v : -1)];
        if (numbers.Length != 4 || numbers[2] <= 0 || numbers[2] != numbers[3])
        {
            return null;
        }
        var modules = new List<Module>();
        // "M4 4h1v1H4V4M5 4h1v1H5V4": each M opens one rectangle.
        foreach (string part in d.Split('M', StringSplitOptions.RemoveEmptyEntries))
        {
            int at = 0;
            if (Number(part, ref at) is not int x || !Take(part, ref at, ' ') || Number(part, ref at) is not int y
                || !Take(part, ref at, 'h') || Number(part, ref at) is not int w
                || !Take(part, ref at, 'v') || Number(part, ref at) is not int h)
            {
                return null;
            }
            modules.Add(new Module(x, y, w, h));
        }
        return new QrCode(numbers[2], modules);
    }

    /// <summary>
    /// A picture in the crate's markup that looks like a code (its three finder squares and a
    /// fixed field of modules) but says nothing: what the stand-in core shows for its remote, as
    /// the design mock draws it. 25 modules a side, 8 units each, a quiet zone of four.
    /// </summary>
    public static string Picture()
    {
        const int n = 25, unit = 8, quiet = 4;
        const int total = (n + 2 * quiet) * unit;
        long seed = 7;
        double Next() => (seed = seed * 16807 % 2147483647) / 2147483647.0;
        (int X, int Y)[] finders = [(0, 0), (n - 7, 0), (0, n - 7)];
        var d = new StringBuilder();
        for (int y = 0; y < n; y++)
        {
            for (int x = 0; x < n; x++)
            {
                bool on;
                int finder = Array.FindIndex(finders, f => x - f.X is >= 0 and < 7 && y - f.Y is >= 0 and < 7);
                if (finder >= 0)
                {
                    int dx = x - finders[finder].X, dy = y - finders[finder].Y;
                    on = dx is 0 or 6 || dy is 0 or 6 || (dx is >= 2 and <= 4 && dy is >= 2 and <= 4);
                }
                else if (finders.Any(f => x >= f.X - 1 && x <= f.X + 7 && y >= f.Y - 1 && y <= f.Y + 7))
                {
                    on = false;
                }
                else
                {
                    on = Next() < 0.48;
                }
                if (on)
                {
                    int px = (x + quiet) * unit, py = (y + quiet) * unit;
                    d.Append(CultureInfo.InvariantCulture, $"M{px} {py}h{unit}v{unit}H{px}V{py}");
                }
            }
        }
        return $"""<?xml version="1.0" standalone="yes"?><svg xmlns="http://www.w3.org/2000/svg" version="1.1" width="{total}" height="{total}" viewBox="0 0 {total} {total}" shape-rendering="crispEdges"><rect x="0" y="0" width="{total}" height="{total}" fill="#fff"/><path fill="#000" d="{d}"/></svg>""";
    }

    private static string? Attribute(string name, string svg)
    {
        string open = $" {name}=\"";
        int start = svg.IndexOf(open, StringComparison.Ordinal);
        if (start < 0)
        {
            return null;
        }
        start += open.Length;
        int end = svg.IndexOf('"', start);
        return end < 0 ? null : svg[start..end];
    }

    private static int? Number(string s, ref int at)
    {
        int start = at;
        while (at < s.Length && char.IsAsciiDigit(s[at]))
        {
            at++;
        }
        return at > start && int.TryParse(s.AsSpan(start, at - start), NumberStyles.None, CultureInfo.InvariantCulture, out int n) ? n : null;
    }

    private static bool Take(string s, ref int at, char c)
    {
        if (at < s.Length && s[at] == c)
        {
            at++;
            return true;
        }
        return false;
    }
}
