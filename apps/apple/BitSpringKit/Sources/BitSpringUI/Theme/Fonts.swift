import CoreText
import Foundation
import SwiftUI

/// Barlow for text, Barlow Semi Condensed for numbers and headings (the brand's type, as on
/// Android and the web). They come with the package and are registered for the process once,
/// before the first view draws; a script they don't cover (Cyrillic, Greek, Arabic, CJK) falls
/// back to the system font by itself. System chrome (tab bar, menus, alerts) stays in the
/// system font.
public enum BrandFonts {
    /// The six files in Resources/Fonts, by PostScript name (Barlow Semi Condensed Regular: the
    /// web UI's Latin subset, @fontsource's WOFF unpacked).
    static let files = [
        "Barlow-Regular", "Barlow-Medium", "Barlow-SemiBold",
        "BarlowSemiCondensed-Regular", "BarlowSemiCondensed-Medium", "BarlowSemiCondensed-SemiBold",
    ]

    private static let registered: Bool = {
        for name in files {
            guard let url = Bundle.module.url(forResource: name, withExtension: "ttf", subdirectory: "Fonts") else { continue }
            // (Already registered, by a preview run before: not an error worth stopping for.)
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
        return true
    }()

    /// Register the fonts (once; later calls do nothing).
    public static func register() {
        _ = registered
    }

    /// The licence that comes with a font family (`Barlow-OFL`, `BarlowSemiCondensed-OFL`), as
    /// its text file has it.
    static func licence(_ file: String) -> String? {
        guard let url = Bundle.module.url(forResource: file, withExtension: "txt", subdirectory: "Fonts") else { return nil }
        return try? String(contentsOf: url, encoding: .utf8)
    }

    /// The repository's NOTICE, which the app bundle carries (project.yml): the third-party
    /// notices, such as the WavPack DSD decoder's BSD licence, which asks binaries to carry it.
    /// None outside the app (previews, tests).
    static func notices() -> String? {
        guard let url = Bundle.main.url(forResource: "NOTICE", withExtension: nil) else { return nil }
        return try? String(contentsOf: url, encoding: .utf8)
    }
}

/// The app's type: one scale (Android's Type.kt), each style growing with Dynamic Type from the
/// text style it stands beside.
public enum BrandType {
    /// "192", "32": the readout's big numbers.
    public static let digits = Font.custom("BarlowSemiCondensed-SemiBold", size: 52, relativeTo: .largeTitle).monospacedDigit()
    /// "kHz", "bit" beside the digits.
    public static let unit = Font.custom("BarlowSemiCondensed-Medium", size: 20, relativeTo: .title3)
    /// The track's title on the player.
    public static let title = Font.custom("BarlowSemiCondensed-SemiBold", size: 26, relativeTo: .title)
    /// A screen's heading.
    public static let heading = Font.custom("BarlowSemiCondensed-SemiBold", size: 28, relativeTo: .title)
    /// A group's heading inside a screen.
    public static let section = Font.custom("BarlowSemiCondensed-SemiBold", size: 18, relativeTo: .headline)
    /// The rates in one line under the cover.
    public static let rates = Font.custom("BarlowSemiCondensed-Medium", size: 17, relativeTo: .body)
    public static let body = Font.custom("Barlow-Regular", size: 14, relativeTo: .subheadline)
    public static let bodyLarge = Font.custom("Barlow-Regular", size: 16, relativeTo: .body)
    public static let label = Font.custom("Barlow-Medium", size: 14, relativeTo: .subheadline)
    public static let labelLarge = Font.custom("Barlow-Medium", size: 16, relativeTo: .body)
    public static let small = Font.custom("Barlow-Regular", size: 13, relativeTo: .footnote)
    public static let smallMedium = Font.custom("Barlow-Medium", size: 13, relativeTo: .footnote)
    public static let caption = Font.custom("Barlow-Regular", size: 12, relativeTo: .caption)
    /// Times and dB figures: Barlow's own digits, all one width so they don't shuffle.
    public static let figures = Font.custom("Barlow-Regular", size: 12, relativeTo: .caption).monospacedDigit()
}
