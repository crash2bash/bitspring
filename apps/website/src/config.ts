import downloads from "./downloads.json";

// Where each build of the app is published. While a link is null, every button for it says
// "coming soon"; fill them in at release and all pages in every language pick them up.
//
// The release index records the most recent build separately for each installer.
export const LINKS: {
  /** Mac App Store page, e.g. https://apps.apple.com/app/id0000000000 */
  macAppStore: string | null;
  /** Direct .dmg download. */
  macFile: string | null;
  /** The .dmg for macOS 12 and 13 (the Tauri app); its option is left out while null. */
  macLegacyFile: string | null;
  /** App Store page for iPhone and iPad (the same apps.apple.com URL if it is a universal purchase). */
  iosAppStore: string | null;
  /** Microsoft Store page, e.g. https://apps.microsoft.com/detail/9XXXXXXXXXXX */
  windowsStore: string | null;
  /** Direct installer .exe download. */
  windowsFile: string | null;
  /** Google Play page: updates through the store, without streaming or "All files access". */
  androidStore: string | null;
  /** Direct .apk download. */
  android: string | null;
  /** AppImage: runs on any distribution; updates itself. */
  linuxFile: string | null;
  /** .deb package for Ubuntu, Debian and their relatives. */
  linuxDeb: string | null;
} = {
  macAppStore: null,
  macFile: downloads.macFile.url,
  macLegacyFile: (downloads as Record<string, { url: string } | undefined>).macLegacyFile?.url ?? null,
  iosAppStore: "https://apps.apple.com/app/id6841891518",
  windowsStore: "https://apps.microsoft.com/detail/9NDVJBXLSHVM",
  windowsFile: downloads.windowsFile.url,
  androidStore: "https://play.google.com/store/apps/details?id=app.bitspring.player",
  android: downloads.android.url,
  linuxFile: downloads.linuxFile.url,
  linuxDeb: downloads.linuxDeb.url,
};

// Public origin of the site, e.g. "https://bitspring.app". Used at build time for hreflang,
// canonical and og:image URLs, which search engines and link previews want absolute.
export const SITE_URL = "https://bitspring.app";
