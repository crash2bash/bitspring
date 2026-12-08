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

The version is `BitSpringVersion` in the same file (0.29.0), one place for the exe, the
installer, the package (0.29.0.0) and Settings → About.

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
(`%TEMP%\BitSpring-<version>-update`); such folders earlier updates left behind, for versions up
to the running one, are deleted a minute after the next start of the website build (a newer
version's is a download that may be running). Unlike Tauri's updater, it installs nothing whose
signature doesn't name the version it was signed for (`--app-version`, below), that being the
manifest's version and newer than the running one: the manifest isn't signed, and every Tauri
installer the key signed carries no version, so without that a manifest that isn't ours could
offer an old one under a new number (Tauri's installer goes back a version without asking). The
installer, once verified, waits for the app's shutdown in a folder of its own with a random name
inside that one, held open so that nothing can change, move or delete it before it runs.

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
- needs room for the whole app beside the one there (about 250 MB; it says so and stops when
  there isn't) and extracts it into `.bitspring-new` in the folder first;
- then, right before the swap (so that an app started meanwhile is caught too), closes either
  program if it runs from the folder (the native `BitSpring.exe`, the Tauri app's
  `hifi-desktop.exe` or whatever the key's `MainBinaryName` names): in update mode it first waits
  up to 10 s for each to end by itself, then Restart Manager with all of them registered, passed
  over when it can't help (no session, say, while another installer holds it), as in Tauri's.
  Unlike Tauri's, it then checks that none runs from the folder, by the processes' own paths
  (`running.nsh`, `IsRunningFrom`; a file check can't tell: Windows lets a running program be
  renamed, and a write-open also fails for a read-only file or one a scanner holds), and stops
  ("BitSpring is running!") if one still does after 10 s;
- checks that every file `bitspring-files.txt` names was extracted, then swaps the app in by
  renames, the old files kept in `.bitspring-old` until every new one is in place and moved back
  should one not move (`files.nsh`, `SwapInFiles`): a failed install leaves the app that was
  there whole. Should an install stop half way all the same (the power going), the next one first
  puts back whatever of its `.bitspring-old` is missing from the folder and keeps the rest as
  `.bitspring-earlier-<n>` until an install gets to its end (`RecoverBackup`). The old
  files are the Tauri app's program (`hifi-desktop.exe`, under the name the key registered;
  always, so that a Tauri installer run over the native app is cleaned up too), whatever else has
  a new file's name (the Tauri app's `LICENSE`, `NOTICE`), and exactly what the last install
  listed in `bitspring-files.txt`, a line that could reach outside the folder or name more than
  one file (`..`, `*`, `?`, `:`, a leading slash or backslash) skipped (`SafeListLine`, the
  uninstaller's too);
- starts the app (`/R`, the finish page) as the signed-in user: when the installer runs elevated
  (as administrator, or started by an elevated program), the app is made a child of Explorer and
  gets its unelevated token, as Tauri's `nsis_tauri_utils::RunAsUser` did; failing that, Explorer
  is asked to start it (without `/ARGS` then). Not elevated, or with UAC off: `Exec`, as before
  (`run-as-user.nsh`);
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

`<version>` below is `BitSpringVersion` as the build has it (0.29.0 now): the signature, the
manifest, the tag and the package's name all carry that one number, or installed copies are not
offered the update.

1. Set `BitSpringVersion` in `apps/windows/Directory.Build.props` (and keep the Tauri app's
   version below it: an installed Tauri copy must see the native version as newer).
2. Website installer: run the `Windows website installer` workflow (or
   `apps\windows\release\build-installer.ps1` on a Windows machine with NSIS 3); take
   `BitSpring-windows-setup.exe` from its artifact. Its `install-over` job is the rehearsal below:
   it must be green.
3. Sign it for the updater, with the version: `npx tauri signer sign -f ~/.tauri/hifi-updater.key
   --app-version <version> BitSpring-windows-setup.exe` (in `apps/desktop`), giving
   `BitSpring-windows-setup.exe.sig`. Without `--app-version` the native app refuses the
   installer, and `updater-manifest.mjs --win-native-sig` refuses the signature.
4. The feed: `node apps/desktop/scripts/updater-manifest.mjs --platform windows --version <version>
   --notes notes.md --win-native-sig BitSpring-windows-setup.exe.sig > windows.json`.
   `windows-x86_64` and `windows-native-x86_64` both point at the one installer, under the tag
   `windows-v<version>`.
5. GitHub release `windows-v<version>` with the installer and its `.sig`, on a tag pushed to the
   commit the installer was built from, created with `--verify-tag --latest=false`: `v0.27.1` stays the release marked Latest, and the other platforms' files are
   no longer carried along (root `RELEASING.md`).
6. `apps/website/public/updates/windows.json`: the manifest of step 4 (read first by Tauri copies
   and the native app alike; a copy without `windows-native-x86_64` is passed over by the native
   app, never by Tauri copies, so update it together with the release).
7. Store: run the `Microsoft Store package` workflow (or `apps\windows\release\pack-msix.ps1`),
   check its install, launch and App Certification Kit results, and upload
   `BitSpring_<version>.0_x64.msix` from its artifact to Partner Center as the new package of the
   existing product (9NDVJBXLSHVM).

## Files here

- `publish-app.ps1 -Channel Website|Store -Out <folder>`: the core (cargo, release; the Store's
  without streaming and the updater) and the app published into one folder.
- `build-installer.ps1`: publishes the website build, writes `bitspring-files.txt`, runs makensis.
  Out: `target\windows-release\BitSpring-windows-setup.exe`.
- `installer.nsi`, `shortcuts.nsh`, `files.nsh`, `running.nsh`, `run-as-user.nsh`, `languages/`:
  the installer (`shortcuts.nsh` holds the shortcut helpers, `files.nsh` the file list's check,
  the swap and its recovery, `running.nsh` the running check, `run-as-user.nsh` the unelevated
  start, apart so they can be tried on their own).
- `tests\files-test.ps1` (with `files-test.nsi`): builds a small program around `files.nsh` and
  `running.nsh` and tries them on folders of its own under `%TEMP%` (below); CI runs it too.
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
- `tests\files-test.ps1`: `SwapInFiles` over a Tauri layout, over a native one with a tampered
  list (`..`, wildcards, rooted and drive paths: all skipped, nothing outside touched), with an
  old file and then a stray under a new name held open so they can't move (everything put back),
  with a file missing from the extraction (nothing moved); `RecoverBackup` after a swap that
  stopped half way (missing files back, the rest kept until the next install got to its end);
  `SafeListLine`; `IsRunningFrom` on a running program (a copy of `PING.EXE`: yes) and on ones
  that aren't, held open without write sharing or read-only (no). Also, by hand, the swap with
  the real 589-line list (about 2 s); one running check takes well under a second;
- `ExecAsShellChild` (`run-as-user.nsh`), the same way: the program it started had Explorer as
  its parent and got its arguments; the elevated case itself (the token Explorer passes on) was
  not, the machine's session being unelevated;
- the updater against a server on 127.0.0.1 with a throwaway minisign key
  (`cargo test -p bitspring-updater`): it verified the download (signed with a version) and
  stopped at "would run the installer with /P /UPDATE /R /ARGS"; it refused a signature without
  a version, for another version, or for one not newer than the running one; the staged file
  can't be written, moved or deleted while held, yet a held copy of `cmd.exe` runs;
- `updater-manifest.mjs --win-native-sig` (`node --test scripts/updater-manifest.test.mjs`).

In CI only (`.github/workflows`):

- `windows-website.yml`, `install-over`: the Tauri app of `TAURI_FIXTURE_TAG` (v0.27.1, the last
  release with the Tauri Windows installer; a manual run's `tauri_tag` overrides it) installed, its
  program checked to be `hifi-desktop.exe`, started and closed as a user closes it (so WebView2
  writes its localStorage out), a taskbar pin to it added; the native installer run over it with
  the Tauri updater's arguments; then checked: `hifi-desktop.exe` gone and no unused Windows App
  SDK parts or demo covers in the folder, the uninstall key (`MainBinaryName` now `BitSpring.exe`),
  the Start menu and desktop shortcuts and the pin starting `BitSpring.exe` with the AppUserModelID
  `dev.local.hifi`, the app started again (`--background`) from there, on the Tauri app's data
  folder, the import done (no `ui-settings.import-tries`) with what the web UI saves at every
  start (`lyrics`, `npFace`) in `ui-settings.json`; then the native installer over its own
  install (`/S /UPDATE`): a file only the old list named gone, a file of the user's kept, the list
  the one shipped, nothing left of the swap; then once more with `bitspring_windows.dll` held open
  without delete sharing: the install stops and every file there is as it was; then uninstalled
  (data kept, `HKCU\Software\local\BitSpring` gone);
- `windows-website.yml`, `nsis`: `tests\files-test.ps1`, as above;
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
