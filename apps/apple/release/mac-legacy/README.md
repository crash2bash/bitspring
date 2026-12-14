# BitSpring for macOS 12 and 13

The Swift app needs macOS 14. Macs that stay on macOS 12 or 13 get the Tauri app instead: the
same command layer and engine (`apps/desktop/src-tauri/src`, which the Swift app also compiles
through `crates/tauri-shim`), with the web interface the Windows and Linux apps use. It is a
website build only: it goes to no store.

It rides along with a Mac release, under the same tag and version, as three files:

| File | For |
|---|---|
| `BitSpring-mac-legacy.dmg` | downloading (the site's "macOS 12 or 13" option) |
| `BitSpring-mac-legacy.app.tar.gz` | copies of this build, through `/updates/darwin-legacy.json` |
| `BitSpring-mac-swift.app.tar.gz` (the release's own) | Tauri copies on macOS 14+, through `/updates/darwin-swift.json` |

The Swift app's files and size don't change: this is a second build of the Tauri app, with
`src-tauri/tauri.legacy-mac.conf.json` on top of its usual configuration.

## Why macOS 12

The interface runs in the system's WKWebView, so the floor is the Safari it needs: Vite builds
for Safari 16.4, and the CSS uses container queries (16) and `color-mix()` (16.2). macOS 11 can
have Safari 16.6, but a virtual machine on Apple silicon can't run macOS 11, so it couldn't be
tested; macOS 12 and 13 can. Rust, Tauri and the Core Audio code would go lower.

macOS 12.0 itself shipped with Safari 15, so the real requirement is macOS 12 with Safari 16.4 or
later from Software Update. On an older engine the app shows a page saying so (a plain script in
`apps/desktop/src/app.html`, on the Mac only) instead of an empty window.

## Making it

```bash
apps/apple/release/mac-legacy/build.sh /Volumes/Dev/BitSpring-release/<version> \
  /Volumes/Dev/BitSpring-release/<version>/final/BitSpring-mac-swift.app.tar.gz
```

after the Swift release of the same version (its `final/` folder and `notes-mac.md`). It:

1. builds the universal app with `MACOSX_DEPLOYMENT_TARGET=12.0` and checks that both
   architectures say `minos 12.0` and that no dependency was built for a newer macOS;
2. wraps it in an Xcode archive, signed for development with hardened runtime (as the Swift app,
   no entitlements), and exports it with `method developer-id`, `destination upload`: Xcode's
   cloud signing puts the team's Developer ID on it (no such certificate is on this Mac) and
   sends it to notarisation;
3. waits for `xcodebuild -exportNotarizedApp` (a minute or two), then checks the stapled ticket
   and Gatekeeper's verdict ("Notarized Developer ID");
4. makes the DMG and the updater archive, signs the archive and a copy of the Swift archive with
   the Tauri key (`~/.tauri/hifi-updater.key`, password in the Keychain under
   `hifi-updater-key`), and writes `darwin-legacy.json` and `darwin-swift.json`
   (`apps/desktop/scripts/updater-manifest.mjs`).

Everything lands in `<release folder>/legacy/final`. Then: add the three files to the Mac
release on GitHub, put both feeds in `apps/website/public/updates/`, and run the site's release
index (`apps/website/scripts/releases.mjs`), which shows the download option once the DMG is
published.

## How updates go

- `darwin.json` stays on 0.27.2. Tauri's updater doesn't look at `LSMinimumSystemVersion`, and
  Tauri copies on macOS 10.13 to 11 read that feed too: a build that needs macOS 12 there would
  install and then not open. Copies of 0.27.x on macOS 12 or 13 so get this build once by hand
  (the site's download, or a link in an issue).
- This build asks `darwin-legacy.json` on macOS 12 and 13 and `darwin-swift.json` on 14 or later,
  then `darwin.json` (`apps/desktop/src-tauri/src/update_on.rs`).
- So keep `darwin-swift.json` on the newest Swift release: someone on macOS 14 who installs this
  build moves to the Swift app at the next Swift version above it. At the same version they stay
  on this build until the next Mac release.
- Both apps use `dev.local.hifi` and the same folder in Application Support, so a Mac upgraded to
  macOS 14 later keeps its library, playlists and settings when it moves to the Swift app.
