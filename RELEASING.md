# Releasing

How BitSpring's versions and GitHub releases are numbered, for every platform. Each platform's
own build and publishing steps stay with it (see [Where each platform's steps
are](#where-each-platforms-steps-are)).

## Versions: a shared minor, a patch of each platform's own

Up to 0.28.2 all platforms drew from one sequence: whoever released first took the next number,
so Android went 0.27.9 → 0.27.11 → 0.28.1 and a Mac build ready as 0.28.1 had to become 0.28.2.
From 0.29.0 on:

- **Each platform counts its own versions.** Android, Mac, iPhone, Windows and Linux each go up
  one at a time, without asking the others which number is free. Two platforms may well release
  the same version: Android 0.29.1 and Mac 0.29.1 are two different releases.
- **MINOR is shared: it says which line of the app a build belongs to.** It goes up for a change
  meant for every platform (usually the Rust core under `crates/`); each platform's first release
  that carries it is `0.N.0`. A platform that hasn't caught up yet keeps releasing patches of the
  line it is on.
- **PATCH is the platform's own**: fixes, and features of that platform alone.
- **A platform's channels share its number.** Android's website, Google Play and 4PDA builds all
  take `apps/android/version.properties`; the Mac's website DMG and Mac App Store builds count as
  one line too (the App Store simply ships some of its patches, after review).
- **A version only ever goes up** on its platform: Android and Windows refuse to install a lower
  one over a higher one, and the updaters never offer it.

Each platform's first release under this scheme is **0.29.0**, whatever it was before (Linux
0.27.10, Android 0.28.1, Mac 0.28.2...).

### The lines

Add a row when a minor goes up, in the same pull request as the first release of that line. Two
pull requests raising the minor at once then meet as a conflict here, before anything is built.

| Line | What it brings |
| --- | --- |
| 0.30 | Network sources on every app: DLNA/UPnP media servers and SMB shares, browsed and played, saved to playlists; passwords and sign-ins kept by the system's keychain. |
| 0.29 | Per-platform versions begin. Android: native DSD over BitSpring's own USB driver. Android, Mac, Windows: the equalizer's presets restored from a backup file. |

## Tags and GitHub releases

- **Tag: `<platform>-v<version>`**: `android-v0.29.0`, `mac-v0.29.0`, `ios-v0.29.0`,
  `windows-v0.29.0`, `linux-v0.29.0`. The platform goes first: `v0.29.0-android` would read as a
  pre-release, lower than 0.29.0, to anything that compares versions. Older tags stay
  `v<version>`.
- **A platform's release carries that platform's files only.** No more copying the other
  platforms' installers forward: the site finds each platform's latest file by tag.
- **Name it `BitSpring <version> for <Platform>`**, with the usual **What's new** section the
  site takes its notes from (`apps/website/scripts/releases.mjs`).
- **Create it with `--latest=false`.** `v0.27.1` stays the release marked Latest: copies of 0.26.1
  and older look for `releases/latest/download/latest.json` and find the way to the current Mac
  app through it (`apps/apple/release/mac-migration/README.md`). Links to download files go
  through [bitspring.app/download](https://bitspring.app/download/), never through
  `releases/latest/download`.

- **Tag the commit the files were built from**, and push the tag before the release:
  `gh release create` without an existing tag would tag whatever `main` is at by then.

```bash
git tag android-v0.29.0 <commit the APK was built from>
```

```bash
git push origin android-v0.29.0
```

```bash
gh release create android-v0.29.0 --verify-tag --latest=false --title "BitSpring 0.29.0 for Android" --notes-file notes.md BitSpring-android.apk BitSpring-0.29.0-fdroid.apk
```

Android's release carries two APKs: `BitSpring-android.apk` (the website's, what people
install from GitHub) and `BitSpring-<version>-fdroid.apk`, the `play` build for F-Droid's
reproducible-build check. That one is built by the `F-Droid build` workflow when the tag is pushed,
and signed on the Mac before the release (`apps/android/README.md`, F-Droid). Publishing the
release runs the workflow's check against it; F-Droid's bot picks the version up from the tag
within a day or two.

## After every release

1. The platform's update feed on the site, if it has one: `apps/website/public/updates/sparkle.xml`
   (Mac), `windows.json`, `linux.json`. Android's `android.json` is made at build time from the
   release itself.
2. `npm run releases` in `apps/website`: rebuilds the release notes page and the download links
   from GitHub. Commit both JSON files it writes.
3. Merge: Vercel deploys the site, and installed copies find the update.

## Where each platform's steps are

| Platform | Version is set in | Steps |
| --- | --- | --- |
| Android | `apps/android/version.properties` | `apps/android/README.md` |
| Mac (website and App Store) | `apps/apple/project-website.yml`, `apps/apple/project.yml` | `apps/apple/README.md` |
| iPhone | `apps/apple/project.yml` | `apps/apple/README.md` |
| Windows | `apps/windows/Directory.Build.props` | `apps/windows/release/README.md` |
| Linux (Tauri) | `apps/desktop/src-tauri/tauri.conf.json` and `apps/desktop/package.json` | [below](#linux) |

### Linux

1. Set the version in both `apps/desktop/src-tauri/tauri.conf.json` and `apps/desktop/package.json`:
   a change to `package.json` starts the `Linux app` workflow (`.github/workflows/linux.yml`), which
   builds and tests the AppImage and the `.deb` (or run it by hand).
2. Its builds carry no updater signature (the key stays off CI): sign the AppImage locally,
   `npx tauri signer sign -f ~/.tauri/hifi-updater.key --app-version <version>
   BitSpring-linux.AppImage` in `apps/desktop`.
3. Tag the commit the workflow built (`linux-v<version>`, pushed), then `gh release create
   linux-v<version> --verify-tag --latest=false` with `BitSpring-linux.AppImage`, its `.sig` and
   `BitSpring-linux.deb`.
4. The feed: `node scripts/updater-manifest.mjs --platform linux --version <version> --notes notes.md
   --linux-sig BitSpring-linux.AppImage.sig > ../website/public/updates/linux.json` (in
   `apps/desktop`), then [after every release](#after-every-release).
