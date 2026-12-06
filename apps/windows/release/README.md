# Moving Windows installs from Tauri to the native app

Windows copies of BitSpring were the Tauri app: the website's (NSIS installer, identifier
`dev.local.hifi`, updated by Tauri's updater) and the Microsoft Store's (MSIX `BitSpring.BitSpring`,
identifier `app.bitspring.player`, updated by the Store). The native app (WinUI 3,
`apps/windows`) takes both places over in place, with the same data folders, so the library,
playlists, marks and EQ carry over as they are, and the web UI's settings are taken over at its
first start (`WebSettingsImport.cs`, `WebProfile.cs`: a copy of the old WebView2 profile's Local
Storage, read once by a WebView2 that is never shown).

The build decides which app it is: `BitSpringChannel` in `../Directory.Build.props`.

| Channel | Data folders | Updates | Streaming | Made by |
|---|---|---|---|---|
| `Dev` (every local build) | `app.bitspring.dev` (`--folders=` may change them) | none | yes | `../build.ps1` |
| `Website` | `dev.local.hifi`, the Tauri app's | its own updater (`crates/updater`) | yes | `build-installer.ps1` |
| `Store` | `app.bitspring.player`, in the package (LocalCache) | the Store | no Qobuz/TIDAL, no Streaming section | `pack-msix.ps1` |

The version is `BitSpringVersion` in the same file (0.28.0), one place for the exe, the
installer, the package (0.28.0.0) and Settings → About.

## The chain an installed copy follows

| Installed | Reads | Gets |
|---|---|---|
| Tauri up to 0.27.6 (website) | `bitspring.app/updates/windows.json`, then `releases/latest/download/latest.json` | the release's `windows-x86_64`: the native app's installer, run by Tauri's updater with `/P /UPDATE /R /ARGS` |
| Native 0.28.0+ (website) | the same two, `windows-native-x86_64` | later native versions (Settings → About, a notice 8 s after start and daily) |
| Tauri (Store) | the Store | the native MSIX, same identity |

No bridge release is needed on Windows (the Mac needed one): the Tauri updater runs any NSIS
installer the key signed, and the native installer takes its arguments, closes the app the
way Tauri's installer did (Restart Manager), installs over the Tauri files in place and starts
the app again. Installed Tauri copies look for `windows-x86_64-nsis`, then `windows-x86_64`;
the native app only ever reads `windows-native-x86_64`, so a Tauri copy can't be sent anything
the native app doesn't expect, and the other way round. Once a release has served
`windows-native-x86_64`, `updater-manifest.mjs` refuses a later `--win-sig` run that would drop it.
The native updater takes a manifest's version only if it is one (`0.28.1`, `0.30.0-beta.1`:
`crates/updater` `valid_version`), since it names the folder the download goes to
(`%TEMP%\BitSpring-<version>-update`); such folders earlier updates left behind are deleted a
minute after the next start of the website build.

The Tauri app's program is not `BitSpring.exe`: `tauri.conf.json` has no `mainBinaryName`, so
tauri-cli 2.12 kept the cargo package's name (`interface/rust.rs` `get_binaries`,
`rust/desktop.rs` `rename_app`), and an installed Tauri copy is
`%LOCALAPPDATA%\BitSpring\hifi-desktop.exe`, as its uninstall key's `MainBinaryName` says (the
Store's Tauri package copies the same file in as `BitSpring.exe`). Its Start menu and desktop
shortcuts, and any taskbar pin, start that file; the native installer deletes it and points them
at `BitSpring.exe` (below).

Windows 10 1809 (10.0.17763) is the floor for both: the Windows App SDK 2.7 runtime's own
package says `MinVersion="10.0.17763.0"`, the same as the Tauri Store package and the app's
`TargetPlatformMinVersion`, so no Windows the Tauri app ran on is left behind.

## What the installer does (installer.nsi)

Built from Tauri's own template (tauri-bundler 2.10, Apache-2.0 OR MIT; its 17 language files
are copied in `languages/`, the Tauri app's 7 more come from `apps/desktop/src-tauri/nsis`):

- per user, in `%LOCALAPPDATA%\BitSpring` or wherever `HKCU\Software\local\BitSpring` says the
  Tauri app went; the same uninstall key (`HKCU\...\Uninstall\BitSpring`, same values, Publisher
  now `BitSpring` instead of Tauri's `local`); the same shortcuts (`Start menu\Programs\BitSpring.lnk`,
  `Desktop\BitSpring.lnk`) with the same AppUserModelID `dev.local.hifi`, which the website build
  also gives its window, so pins stay pins;
- `/P`, `/S`, `/UPDATE`, `/NS`, `/R`, `/ARGS` as Tauri's installer; no downgrades without
  someone to ask; the Tauri app's `hooks.nsh` (the old "Hifi" install) runs first;
- closes either program if it runs from the folder (the native `BitSpring.exe`, the Tauri app's
  `hifi-desktop.exe` or whatever the key's `MainBinaryName` names): in update mode it first waits
  up to 10 s for each to end by itself, then Restart Manager with all of them registered;
- removes the Tauri app's files (`hifi-desktop.exe`, under the name the key registered, `LICENSE`,
  `NOTICE`), and from then on exactly what the last install listed in `bitspring-files.txt`;
- points every shortcut that started the Tauri app's program at `BitSpring.exe`, in every mode,
  `/UPDATE` included (the user's shortcuts stay where they are, nothing new is made in update
  mode): `Start menu\Programs\BitSpring.lnk`, `Desktop\BitSpring.lnk` and every `.lnk` in
  `%APPDATA%\Microsoft\Internet Explorer\Quick Launch\User Pinned\TaskBar` (taskbar pins), with
  the AppUserModelID `dev.local.hifi` set again (`shortcuts.nsh`, `RetargetShortcut`; its icon
  too, when it was taken from the old program);
- the uninstaller (outside update mode) also deletes `HKCU\Software\local\BitSpring` (where the
  app was, the installer's language), as Tauri's does;
- left out: the reinstall page (an install always goes over the one there is), WebView2's
  bootstrapper (the native app doesn't need WebView2; the settings import skips quietly without
  it), and the uninstaller's "Delete the application data" (the data always stays).

The app inside is self-contained (.NET 10 and the Windows App SDK, ReadyToRun, not trimmed, not
NativeAOT). The Windows App SDK parts it never uses are left out (`BitSpring.App.csproj`: AI,
machine learning with ONNX Runtime and DirectML, search, widgets), and the stand-in's demo covers
go into Debug builds only:

| 0.28.0 | Before | After |
|---|---|---|
| Published folder (Website) | 574 files, 306.7 MB | 499 files, 247.4 MB |
| `BitSpring-windows-setup.exe` | 79.5 MB | 61.1 MB |
| `BitSpring_0.28.0.0_x64.msix` | 116.7 MB | 92.4 MB |

The biggest left: the Windows SDK projection (`Microsoft.Windows.SDK.NET.dll`, 56 MB), the core
(18 MB), WinUI (30 MB with its controls), .NET itself.

## One app at a time, and the first start

- A second start of the same build (a file opened from Explorer, the shortcut clicked again)
  hands its command line to the app that runs and ends (`Program.cs`, `SingleInstance.cs`: the
  Windows App SDK's `AppInstance`, keyed on the data folder, so the Dev, Website and Store builds
  never meet). The running app queues the files and folders it names, never plays them, and
  comes forward, unless it runs with `--background`. A path relative to the second start's
  working folder is left out: the running app can't know that folder.
- The settings import reads the old profile before the main window opens, so that the app starts
  on the old output, exclusive mode, processing and language rather than switching them under a
  running player. It takes a second or two; when it takes longer (WebView2's first start on the
  machine), a small window says what it waits for (`ImportWindow.cs`). It gives up after 25 s for
  that start and tries again at the next for as long as the old profile's localStorage is there;
  only a read that failed for good (no WebView2 runtime, a profile it can't open) counts toward
  the three tries after which it stops asking.

## Keys

- Tauri updater: the owner's key (as for the Mac: `~/.tauri/hifi-updater.key`, password in the
  owner's keychain). It signs `BitSpring-windows-setup.exe`, which installed Tauri copies and the
  native app both check against the public key in `apps/desktop/src-tauri/tauri.conf.json`
  (`plugins.updater.pubkey`; `crates/app-native/build.rs` compiles it into the native core).
  Never in CI, never in this repository.
- Store: Partner Center signs the package; the identity is `apps/desktop/src-tauri/msstore/identity.json`.
- No Authenticode signature (the Tauri installer had none either): SmartScreen may ask on a
  first manual install, as it did.

## The owner's release steps

1. Set `BitSpringVersion` in `apps/windows/Directory.Build.props` (and keep the Tauri app's
   version below it: an installed Tauri copy must see the native version as newer).
2. Website installer: run the `Windows website installer` workflow (or
   `apps\windows\release\build-installer.ps1` on a Windows machine with NSIS 3); take
   `BitSpring-windows-setup.exe` from its artifact. Its `install-over` job is the rehearsal below:
   it must be green.
3. Sign it for the updater: `npx tauri signer sign -f ~/.tauri/hifi-updater.key BitSpring-windows-setup.exe`
   (in `apps/desktop`), giving `BitSpring-windows-setup.exe.sig`.
4. `latest.json`: `node apps/desktop/scripts/updater-manifest.mjs --version 0.28.0 --notes notes.md
   --mac-sig <BitSpring.app.tar.gz.sig> --win-native-sig BitSpring-windows-setup.exe.sig [--linux-sig …]
   [--changed …] > latest.json`. `--win-native-sig` replaces `--win-sig`: `windows-x86_64` and
   `windows-native-x86_64` both point at the one installer.
5. GitHub release `v0.28.0` with the installer, its `.sig`, `latest.json` and the other
   platforms' assets; mark it Latest.
6. `bitspring.app/updates/windows.json`: the same manifest (the website's copy, read first by
   Tauri copies and the native app alike; a copy without `windows-native-x86_64` is passed over
   by the native app, never by Tauri copies, so update it together with the release).
7. Store: run the `Microsoft Store package` workflow (or `apps\windows\release\pack-msix.ps1`),
   check its install, launch and App Certification Kit results, and upload
   `BitSpring_0.28.0.0_x64.msix` from its artifact to Partner Center as the new package of the
   existing product (9NDVJBXLSHVM).

## Files here

- `publish-app.ps1 -Channel Website|Store -Out <folder>`: the core (cargo, release; the Store's
  without streaming and the updater) and the app published into one folder.
- `build-installer.ps1`: publishes the website build, writes `bitspring-files.txt`, runs makensis.
  Out: `target\windows-release\BitSpring-windows-setup.exe`.
- `installer.nsi`, `shortcuts.nsh`, `languages/`: the installer (`shortcuts.nsh` holds the
  shortcut helpers, apart so they can be tried on shortcuts of their own).
- `pack-msix.ps1`, `AppxManifest.xml`: publishes the Store build, lays it out with the Tauri Store
  app's logos, merges the PRIs into `resources.pri` (a packaged app reads its XAML there), lists
  the Windows App SDK's classes in the manifest (it is carried inside the package), packs.
  Out: `target\windows-release\BitSpring_<version>.0_x64.msix`, unsigned.

## What was rehearsed, and what wasn't

On the development machine (which has the Tauri app installed, both builds; nothing was installed
or uninstalled there):

- the installer and the package were built (`makensis /WX`: no warnings; `makeappx` checked the
  manifest); neither was run;
- `RetargetShortcut` (`shortcuts.nsh`), compiled into a small test program and run on shortcuts
  made for it in a temporary folder: a shortcut to `hifi-desktop.exe` (any case) goes to
  `BitSpring.exe` with its icon and gets the AppUserModelID, one to another program is left alone;
- the published Website and Store builds ran from their folders with `--fake --background
  --snapshot`: they start, and the Store's has no Streaming;
- the settings import against a synthetic WebView2 profile made by the tests
  (`Stage8Tests.WebProfileTests`), never the real one;
- the updater against a server on 127.0.0.1 with a throwaway minisign key
  (`cargo test -p bitspring-updater`): it verified the download and stopped at "would run the
  installer with /P /UPDATE /R /ARGS";
- `updater-manifest.mjs --win-native-sig` (`node --test scripts/updater-manifest.test.mjs`).

In CI only (`.github/workflows`):

- `windows-website.yml`, `install-over`: the Tauri app of the latest release installed, its
  program checked to be `hifi-desktop.exe`, started and closed as a user closes it (so WebView2
  writes its localStorage out), a taskbar pin to it added; the native installer run over it with
  the Tauri updater's arguments; then checked: `hifi-desktop.exe` gone and no unused Windows App
  SDK parts or demo covers in the folder, the uninstall key (`MainBinaryName` now `BitSpring.exe`),
  the Start menu and desktop shortcuts and the pin starting `BitSpring.exe` with the AppUserModelID
  `dev.local.hifi`, the app started again (`--background`) from there, on the Tauri app's data
  folder, the import done (no `ui-settings.import-tries`) with what the web UI saves at every
  start (`lyrics`, `npFace`) in `ui-settings.json`; then uninstalled (data kept,
  `HKCU\Software\local\BitSpring` gone);
- `msstore.yml`, `msix`: a copy of the MSIX signed with a throwaway certificate, installed,
  launched; the App Certification Kit, which must say PASS (a runner without the kit fails too:
  `windows-latest` has it);
- `msstore.yml`, `store-upgrade`: the Tauri Store package of the same commit (`npm run
  build:msstore`, 0.27.x) and the native one, both signed with one throwaway certificate; the
  Tauri one installed, used and closed as a user closes it; the native one installed over it as an
  update of the same package family; every file of the old data folder (`LocalCache\Roaming\
  app.bitspring.player`, a file of the test's own among them) still there, the web UI's settings
  taken over (`lyrics`, `npFace`, no tries left), the native app up after 35 s and 10 s more, the
  screen not blank, then closed.

Not rehearsed anywhere: a real Tauri copy updating itself through its updater (that needs a
release signed with the owner's key); the Store delivering the update (Partner Center's step;
the rehearsal installs the two packages by hand); Windows 10 (the CI runners are Windows Server
2025; the app falls back from Mica to a solid background where Mica is missing); two instances
on a screen (the single-instance logic is tested in `Stage8Tests.SingleInstanceTests`; the hand-over
itself, `AppInstance.RedirectActivationToAsync`, never ran here).
