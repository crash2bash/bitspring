# Moving website Mac installs from Tauri to the Swift app

Website copies of BitSpring for Mac were the Tauri app (bundle id `dev.local.hifi`), updated by
Tauri's updater. The Swift app keeps the same bundle id, so it finds the same
`~/Library/Application Support/dev.local.hifi` (library, playlists, marks, EQ) and takes the
web view's settings over at its first start (`WebSettingsImport`). From then on Sparkle updates it.

## The chain an installed copy follows

| Installed | Reads | Gets |
|---|---|---|
| 0.26.1 and older | `releases/latest/download/latest.json` | 0.27.1 (Tauri), the release marked Latest |
| 0.27.1 (Tauri) | `bitspring.app/updates/darwin.json` | 0.27.2 (Tauri bridge) |
| 0.27.2 on macOS 14+ | `bitspring.app/updates/darwin-swift.json` first | 0.27.3 (Swift) |
| 0.27.2 on macOS 13 or older | `darwin.json` | nothing newer: the Swift app needs macOS 14, the Tauri build for macOS 12 and 13 (`../mac-legacy`) is downloaded once by hand |
| Tauri 0.30.1+ on macOS 12 or 13 | `bitspring.app/updates/darwin-legacy.json` first | later builds for macOS 12 and 13 |
| Tauri 0.30.1+ on macOS 14+ | `darwin-swift.json` first | nothing newer (it stays on 0.27.3): the Swift DMG by hand |
| Swift 0.27.3+ | `bitspring.app/updates/sparkle.xml` (Sparkle) | later Swift versions |

The bridge is the Tauri app of `codex/macos-swift-update-compatibility` (commit 79cbbec, which
adds the `darwin-swift` target for macOS 14+) built with version 0.27.2. Old copies never see
`darwin-swift`: a Swift archive can't reach a Mac that can't run it. Keep v0.27.1 the release
marked Latest on GitHub (or give any later Latest release a `latest.json`), or copies older
than 0.27.1 lose their way to the bridge.

## Keys

- Tauri updater: `~/.tauri/hifi-updater.key`, password in the Keychain (service
  `hifi-updater-key`). Signs both tarballs: installed Tauri copies check it.
- Sparkle (EdDSA): Keychain account `bitspring-macos-website`, copy in
  `~/.sparkle/bitspring-macos-website.key`. The public half is `SUPublicEDKey` in
  `../../project-website.yml`. Losing it means Swift copies can never update themselves again:
  keep a copy off this Mac.
- Developer ID and notarisation: Xcode's cloud signing for team ZYVJ4SQ3GZ (`xcodebuild
  -exportArchive` with `destination upload`).

## Files here

- `package-final.sh <repo>`: from a staging folder holding `bridge/developer-id/BitSpring.app`
  and `native/export-final/BitSpring.app` (both notarised and stapled): checks Gatekeeper,
  makes the two tarballs, signs them for Tauri, writes `darwin.json` (bridge),
  `darwin-swift.json` and the Sparkle appcast, and SHA256SUMS.txt. Needs Sparkle's tools in
  `native/sparkle-tools` (from Sparkle's release archive).
- `sign-tauri-package.py`: signs one tarball with the Tauri key and checks the signature with
  `signature-verifier` (a minisign check, built with `cargo build` in its folder).
- `verify-sparkle.swift`: checks an archive's Sparkle signature against the public key.
- `rehearsal/`: the end-to-end run of 2026-12-04 (`rehearse.py`): a 0.27.2 bridge pointed at
  a local feed offered 0.27.3, installed it and restarted as the Swift app with the library,
  playlists, marks and EQ unchanged and 14 web settings carried over. It runs the apps under
  `sandbox-exec` with a profile that denies the real `dev.local.hifi` folders, /Applications
  and Core Audio (write one for your own home folder), and drives them through an accessibility
  helper built from `menus.m`.

The built artifacts of 2026-12-04 are not in git: `target/mac-migration-release.MCS2II/final/`
in the worktree of `codex/macos-swift-update-compatibility`.
