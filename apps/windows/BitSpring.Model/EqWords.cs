namespace BitSpring.Model;

/// <summary>What the equalizer just did, for the line under the editor (Equalizer.svelte's <c>note</c>), worded by the screen.</summary>
public abstract record EqNote
{
    /// <summary><c>eq.imported</c>: this many presets came in.</summary>
    public sealed record Imported(int Count) : EqNote;

    /// <summary><c>eq.saved</c>: written there (a path, or a file's name).</summary>
    public sealed record Saved(string Path) : EqNote;

    /// <summary><c>eq.copied</c></summary>
    public sealed record Copied : EqNote;
}

/// <summary>
/// The equalizer in words (Equalizer.svelte's <c>signed</c>, <c>presetMeta</c>, the curve's labels
/// and readout, the band's name for the screen reader): what the screen writes, in the UI language.
/// </summary>
public static class EqWords
{
    extension(Strings s)
    {
        /// <summary>
        /// "+3.5", "−2", "0": a gain as the editor writes it. The sign is that of what is shown: an
        /// automatic preamp of −0.00001 reads "0", not "−0".
        /// </summary>
        public string Signed(double v, int maxFraction = 1)
        {
            double scale = Math.Pow(10, maxFraction);
            double shown = EqMath.Round(v * scale) / scale;
            return (shown > 0 ? "+" : shown < 0 ? "−" : "") + s.Num(Math.Abs(shown), maxFraction);
        }

        /// <summary>A number to type over: no grouping ("2230", "2230,5"), in the UI language's decimals.</summary>
        public string PlainNum(double n, int maxFraction = 1) =>
            n.ToString(maxFraction > 0 ? "0." + new string('#', maxFraction) : "0", s.Locale.NumberCulture);

        /// <summary>"10 bands, curve, linear phase": what a preset is made of.</summary>
        public string PresetMeta(EqPreset p) => s.List(
            s.Tn("eq.bandsCount", p.Bands.Count),
            p.Curve.Count == 0 ? null : s.T("eq.withCurve"),
            p.Phase == EqPhase.Linear ? s.T("eq.phase.linearShort") : null);

        /// <summary>"1.25 kHz", "440 Hz": a frequency as the curve's readout writes it.</summary>
        public string Hertz(double f) => f >= 1000
            ? $"{s.Num(f / 1000, 2)} {s.T("unit.khz")}"
            : $"{s.Num(f, f < 100 ? 1 : 0)} {s.T("unit.hz")}";

        /// <summary>"1k", "200": a label under the curve.</summary>
        public string HertzTick(double f) => f >= 1000 ? $"{s.Num(f / 1000)}k" : s.Num((int)f);

        /// <summary>"Band 3, Peak, 1,000 Hz, +3 dB, Q 1.41": a band as the curve's dot is read out.</summary>
        public string BandLabel(EqBand b, int i)
        {
            List<string> parts = [s.T("eq.band", ("n", s.Num(i + 1))), s.T($"eq.kind.{b.Kind.Key()}"), $"{s.Num(b.Freq, 1)} {s.T("unit.hz")}"];
            if (b.Kind.HasGain())
            {
                parts.Add($"{s.Signed(b.Gain)} {s.T("unit.db")}");
            }
            parts.Add($"Q {s.Num(b.Q, 2)}");
            return string.Join(", ", parts);
        }

        /// <summary>The balance: "0", "R 1.5", "L 2".</summary>
        public string BalanceText(double balance) =>
            balance == 0 ? "0" : $"{(balance > 0 ? "R" : "L")} {s.Num(Math.Abs(balance))}";

        /// <summary>The balance as a screen reader says it: "centre", "1.5 dB to the right".</summary>
        public string BalanceSpoken(double balance) =>
            balance == 0 ? s.T("eq.centre") : s.T(balance > 0 ? "eq.towardsRight" : "eq.towardsLeft", ("db", s.Num(Math.Abs(balance))));

        /// <summary>The line under the editor after a command.</summary>
        public string EqNoteText(EqNote note) => note switch
        {
            EqNote.Imported i => s.Tn("eq.imported", i.Count),
            EqNote.Saved saved => s.T("eq.saved", ("path", saved.Path)),
            _ => s.T("eq.copied"),
        };

        /// <summary>
        /// A help sentence cut after its name, for a label beside a control that already names it
        /// (the Apple app's <c>splitHelp</c>): "Minimum phase, like an analog equalizer: no
        /// pre-ringing, and every change is heard at once." is ("Minimum phase", "No pre-ringing,
        /// and every change is heard at once."). Null when the sentence has no such name.
        /// </summary>
        public (string Name, string After)? SplitHelp(string help)
        {
            int cut = help.IndexOfAny([',', ':', '，', '：']);
            if (cut <= 0 || cut > 24)
            {
                return null;
            }
            int colon = help.IndexOfAny([':', '：']);
            int after = colon >= 0 ? colon : cut;
            string rest = help[(after + 1)..].Trim();
            if (rest.Length == 0)
            {
                return null;
            }
            rest = char.ToUpper(rest[0], s.Locale.NumberCulture) + rest[1..];
            return (help[..cut], rest);
        }

        /// <summary>"for FiiO Q7": the editor's line beside the preset's name (the Enhancers panel's heading, in lower case in the languages that start it so mid-sentence).</summary>
        public string ForOutput(string name)
        {
            string heading = s.T("enh.forDevice", ("device", s.DeviceLabel(name)));
            return LowerFirst.Contains(s.Locale.Code) && heading.Length > 0
                ? char.ToLower(heading[0], s.Locale.NumberCulture) + heading[1..]
                : heading;
        }
    }

    /// <summary>The languages whose "For …" heading reads in lower case after a name (the Apple app's <c>lowercasedFirst</c>).</summary>
    private static readonly HashSet<string> LowerFirst = ["en", "nl", "da", "nb", "sv", "fi", "pt-br", "es", "it", "fr", "ro", "pl", "cs", "hu", "tr"];
}
