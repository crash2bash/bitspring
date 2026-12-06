namespace BitSpring.Model;

/// <summary>
/// The library in words, as api.ts and Library.svelte put it (the Apple app's LibraryWords.swift):
/// resolutions ("24/96"), the untagged artist, an album's facts and format lines, the counts.
/// </summary>
public static class LibraryWords
{
    extension(Strings s)
    {
        /// <summary>"24/96", "16/44.1": the shorthand audiophiles read formats in. DSD (1 bit): "DSD64".</summary>
        public string Resolution(int? bits, int rate) =>
            bits == 1 ? Format.DsdName(rate) : $"{(bits is int b ? s.Num(b) : "?")}/{s.Khz(rate)}";

        /// <summary>An artist as shown: the untagged one in the UI language.</summary>
        public string ArtistLabel(string name) => name == Library.UnknownArtist ? s.T("lib.unknownArtist") : name;

        /// <summary>A group of the Artists or Genres index as shown.</summary>
        public string GroupLabel(string name) => name == Library.NoGenre ? s.T("lib.noGenre") : s.ArtistLabel(name);

        /// <summary>The tile's quality mark: "24/96" for hi-res (or any album whose bits are known), else the format's name (AlbumTile.svelte).</summary>
        public string AlbumBadge(Album a) =>
            (a.HiRes || a.MaxBits is not null) && a.MaxRate > 0 ? s.Resolution(a.MaxBits, a.MaxRate) : a.Format;

        /// <summary>Under an album's title: year, genre, how many tracks, how long.</summary>
        public string AlbumFacts(Album a) =>
            s.List(a.Year, a.Genre, s.Tn("lib.nTracks", a.TrackCount), s.LongDuration(a.Duration));

        /// <summary>The album's format line: "FLAC, 24/96 kHz, hi-res", "DSF, DSD64".</summary>
        public string AlbumFormat(Album a)
        {
            string? res = a.MaxBits is int bits ? s.Resolution(bits, a.MaxRate) + (bits == 1 ? "" : $" {s.T("unit.khz")}") : null;
            return s.List(a.Format, res, a.HiRes ? "hi-res" : null);
        }

        /// <summary>A track's format in the track list: "FLAC 24/96", "MP3 44.1 kHz" (TrackTable.svelte).</summary>
        public string TrackFormat(LibTrack t)
        {
            if (!t.Lossless || t.SampleRate <= 0)
            {
                return t.Format;
            }
            return t.Bits is not null ? $"{t.Format} {s.Resolution(t.Bits, t.SampleRate)}" : $"{t.Format} {s.Khz(t.SampleRate)} {s.T("unit.khz")}";
        }

        /// <summary>A track's format on its album's page, where the album line names the format: "24/192", or "MP3" for a lossy file.</summary>
        public string TrackBadge(LibTrack t) =>
            t.Lossless && t.SampleRate > 0 && t.Bits is not null ? s.Resolution(t.Bits, t.SampleRate) : t.Format;

        /// <summary>A DR figure as the lists show it: "13" (rounded), or nothing where it wasn't measured.</summary>
        public string DrFigure(Dynamics? d) => d?.Dr is double dr ? s.Num(Math.Round(dr, MidpointRounding.AwayFromZero), 0) : "";

        /// <summary>The album's dynamics as one line: "DR 9, loudness range 7 LU".</summary>
        public string DynamicsLine(Dynamics? d) => d is null ? "" : s.List(
            d.Dr is double dr ? s.T("dyn.dr", ("n", s.Num(Math.Round(dr, MidpointRounding.AwayFromZero), 0))) : null,
            d.Lra is double lra ? s.T("dyn.lra", ("n", s.Num(Math.Round(lra, MidpointRounding.AwayFromZero), 0))) : null);

        /// <summary>A folder of the Folders section: "3 folders, 72 tracks", or for a folder of files "12 tracks, 24/96" ("MP3" when lossy).</summary>
        public string FolderFacts(FolderNode f) =>
            f.Folders.Count > 0
                ? s.List(s.Tn("lib.nFolders", f.Folders.Count), s.Tn("lib.nTracks", f.TrackCount))
                : s.List(s.Tn("lib.nTracks", f.TrackCount), f.MaxBits is not null ? s.Resolution(f.MaxBits, f.MaxRate) : f.Format);
    }
}
