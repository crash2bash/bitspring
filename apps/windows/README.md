# BitSpring for Windows (native)

The native Windows app: WinUI 3 and C# on .NET 10, over the same Rust core as every other
BitSpring app, reached through the C door of `bitspring_windows.dll` (`crates/windows`). It
replaces the Tauri app on Windows (see the plan below): the website's installer and the Store's
package of the native app are prepared (`release/`, with the owner's release steps in
`release/README.md`); until the owner releases them, releases still ship the Tauri build.

## Builds

Which app a build is, is decided when it is built: `BitSpringChannel` in `Directory.Build.props`
(kept in the assembly, read as `App.Build`), and the version is `BitSpringVersion` there, the one
place for the exe, the installer, the MSIX and Settings → About.

| Channel | Folders | Updates | Streaming |
| --- | --- | --- | --- |
| `Dev` (every local build, the default) | `app.bitspring.dev`; `--folders=` may pick another's | none | yes |
| `Website` (the installer, `release/build-installer.ps1`) | `dev.local.hifi` (the Tauri app's) | its own (`crates/updater`): a notice 8 s after start and daily, Settings → About | yes |
| `Store` (the MSIX, `release/pack-msix.ps1`) | `app.bitspring.player` (the Tauri Store app's, in its package) | the Store | none: no Qobuz/TIDAL in the core, no Streaming section |

The website's and the Store's builds take the Tauri app's web UI settings over at their first
start, once (`WebImport`, `WebProfile`): a copy of the old WebView2 profile's Local Storage, read
by a WebView2 that is never shown; nothing there, or no WebView2, and the settings start empty.
On Windows 10 (1809 and later) the window has a solid ground where Mica is missing.

## What is here

| Project | What it is | In the Apple app |
| --- | --- | --- |
| `BitSpring.App` | The WinUI 3 app (Windows App SDK 2.7, unpackaged, the SDK carried inside, x64): the window with its own title bar on Mica, the sections, the Now Playing screen, the output panel (`Controls/OutputView`: the outputs, the volume where the DAC has none, exclusive access, DSD over DoP, the channel check), the Enhancers panel (`Controls/EnhancersView`), the settings page (`Pages/SettingsPage`, with the phone remote's code drawn by `Controls/QrView`), files in (the pickers, a drop, the command line), the Library (`Pages/LibraryPage`, the music folders dialog `Pages/FoldersDialog`, the artwork `Controls/CoverView`), the network's media servers and shared folders (`Pages/NetworkPage`, a computer's sign-in `Pages/NetworkSignInDialog`), the bar at the foot of the other sections (`Controls/NowBar`), and the Equalizer (`Pages/EqualizerPage` with its curve `Controls/EqCurveView` and number fields `Controls/NumField`, the headphone profiles `Pages/HeadphonesDialog`, a preset pasted as text `Pages/PasteDialog`; the headphone hint on the window). The brand's tokens and type are in `Theme/Brand.xaml`, the system's controls drawn neutral (switches, radio buttons, Segmented, sliders: porcelain, never the accent blue) in `Theme/Neutral.xaml`; Barlow is linked from the Apple app's resources. | the Xcode app target |
| `BitSpring.Core` | The binding: the C door (`Native`), `RustBackend` (start, calls on its own threads, events to every subscriber, shutdown), `CoreException`, `CoreFolders` (the native app's development folders; the Tauri app's, website and Store builds), the `IBackend` interface. Copies `bitspring_windows.dll` next to whatever references it. | `BitSpringCore` |
| `BitSpring.Model` | Everything the screens bind to, with no UI framework: `PlayerApi` (the commands, typed), the core's types with their JSON (source-generated), `PlayerStore` (its processing, the channel check, the volume and the levelling in `PlayerStore.Processing`) and `MarksStore`, the panels' and the page's models (`EnhancersPanel`, `OutputPanel`, `SettingsStore`; `Enhancers` holds the web UI's rules for them as plain functions, `Remote` the phone remote's status and its QR code), the library (`LibraryStore`, and under it `LibraryQuery`, `FolderTree` and `LibraryWords`: the web UI's search, orders, groups and folder tree as plain functions), `Readout`, `MeterBallistics` and `LevelMeters`, `Strings` (the web UI's translations), `Format`, `UiSettings` (`ui-settings.json`, shared with the other apps), `ResumeStore` (where listening stopped), and `FakeBackend`, the stand-in core. | `BitSpringModel` |
| `BitSpring.Tests` | xunit tests: the model over the stand-in, and the binding over the real DLL. | `Tests/` |

The translations are not copied here: the model's project links
`apps/desktop/src/lib/locales/*.json` into its output (`locales\`).

## Build and test

`build.ps1` builds the DLL with cargo, then the solution against it, then runs the tests. It
runs from any folder, with the `cargo` and `dotnet` (.NET 10 SDK) on the PATH:

```powershell
apps\windows\build.ps1                          # Debug
apps\windows\build.ps1 -Configuration Release   # target\release, .NET Release
apps\windows\build.ps1 -Channel Website         # the website's build (Debug: it never updates itself)
apps\windows\build.ps1 -Channel Store           # the Store build: cargo --no-default-features, in target\store
```

The installer and the Store package: `release\build-installer.ps1` and `release\pack-msix.ps1`
(`release/README.md`).

Or by hand: `cargo build -p bitspring-windows [--release]`, then
`dotnet build apps/windows/BitSpring.slnx` and `dotnet test apps/windows/BitSpring.slnx`. The
projects take the newer of `target\release` and `target\debug`'s DLL, or the one
`-p:BitSpringNativeDll=<path>` names. Without a DLL everything still builds; only the tests of
the real core fail.

The core starts once per process, so the tests of the real core share one start (in a temporary
folder, with no window), and nothing they call opens an audio output.

## Run the app

`BitSpring.App\bin\x64\<Configuration>\net10.0-windows10.0.26100.0\BitSpring.exe`, after a build.
It needs the .NET 10 runtime: where that is installed somewhere of its own rather than in
Program Files, set `DOTNET_ROOT` to it first.

- By default (or `--core`): the real core, and it plays. Paths on the command line (files,
  folders, CUE sheets) are queued as if dropped on the window, without a sound: with nothing on
  show the first of them waits, paused at its start, for Play. The app never starts playing
  by itself. One app per data folder: a second start of the same build hands its paths to the
  one running (queued the same way) and brings its window forward, unless that one runs with
  `--background` (`Program.cs`, `SingleInstance.cs`); runs on the stand-in and snapshots are
  never single and never hand anything over.
- `--folders=dev|website|store` (development builds only): whose folders the core keeps its data in (settings, library,
  playlists, the place listening stopped at). `dev`, the default, is the native app's own, so a
  development build never touches the data of a Tauri app installed on the same machine:

  | `--folders=` | Identifier | Data (settings, library) | Cache |
  | --- | --- | --- | --- |
  | `dev` (default) | `app.bitspring.dev` | `%APPDATA%\app.bitspring.dev` | `%LOCALAPPDATA%\app.bitspring.dev` |
  | `website` | `dev.local.hifi` (the Tauri app from the website) | `%APPDATA%\dev.local.hifi` | `%LOCALAPPDATA%\dev.local.hifi` |
  | `store` | `app.bitspring.player` (the Tauri app from the Store) | `%APPDATA%\app.bitspring.player` | `%LOCALAPPDATA%\app.bitspring.player` |

  `website` and `store` are the Tauri app's very folders: the native app run with them reads
  and writes that app's library and settings. The released builds take theirs by their channel
  (the website's installer, or the Store's MSIX with the old package identity), and no option
  changes them.
- `--fake`: the stand-in core, bit-perfect; `--fake=processing`, upsampled; `--fake=empty`,
  nothing queued and no library (the first start); `--fake=unplugged`, the DAC pulled out
  mid-track; `--fake=scanning`, a library scan under way, with a folder skipped and files that
  couldn't be read; `--fake=crash`, a report of an earlier run's error waiting. The stand-in has four outputs (the FiiO Q7 over USB, the system's speakers,
  Bluetooth headphones, a network player), answers the channel check with three silent seconds,
  the levelling with a library part measured, and the phone remote with a made-up address. The stand-in's library is the design mock's ten albums in two folders. Nothing
  is opened, nothing plays, nothing is kept. With it (in a development build), `--channel=website|store`
  shows another build's app (the Store's without Streaming) and `--update=available|latest|installing`
  the updater's states (the notice, About up to date, the download under way).

Where listening stopped is kept beside `ui-settings.json`, as the Android app keeps it:
`resume.json` (the queue, the entry, the position, what the queue calls its entries), written
when the queue or the state changes, and `resume-position.json` (the position alone), written
every 10 s while music plays. At the next start the queue comes back with its track paused at
the place, nothing opened in the core until Play; entries whose files are gone are left out.
A `ui-settings.json` that can't be read (damaged, or a newer version's) is moved aside to
`ui-settings.json.bad-<unix time>`, never written over.

For development: `--lang=<code>` sets the UI language (`ar` for right to left), `--size=<w>x<h>`
or `--size=min` the window's size, and `--snapshot <file.png>` writes the window as the screen
shows it (Mica included) after 3 s, then quits. Where the compositor's picture can't be had (a
process whose job object limits its UI, as some agent and CI shells start it, gets its content
shown black), `--snapshot-xaml <file.png>` writes XAML's own drawing of the content instead.
`--background` keeps the window out of sight: before it is shown it is made wholly transparent
and click-through (a layered window at alpha 0) and never to be activated, then shown without
activation at the bottom of the windows, so it never takes the focus or comes to the front; it is
left out of the taskbar and Alt+Tab. It stays on a screen, where it would open (off every screen
it would get 96 DPI and lay out at the wrong scale), so both snapshot options still draw it as it
is. Both imply it, so a snapshot never shows up on the screen of whoever is at the machine. `--section=library` (or `streaming`, `network`, `equalizer`) starts in that section, `--view=albums|artists|tracks|genres|folders|playlists`
in that part of the library. `--open=output` opens the output panel first, `--open=enhancers` the Enhancers panel,
`--open=settings` the settings page, `--open=folders` the music folders dialog,
`--open=album:<title>` that album's page, `--open=headphones` the equalizer's headphone
profiles (`--open=headphones:<search>` with that typed in), `--open=playlists` the playlists
(`--open=playlist:<name>` with that one open, `smart` the smart playlist's rules, `paste` the
"Paste a list" dialog, `picker` "Add to playlist" from an album's page), `--open=quality:<track>`
that track's quality check, `--open=abx` the blind test (`abx:result` answered through, on the
stand-in only), `--open=lyrics` the lyrics in the cover's place (`lyrics:none`, `lyrics:offline`,
`lyrics:plain`: the other states, on the stand-in), `--open=idle` Now Playing after Clear queue
(the stand-in's queue cleared), and `--open=streaming` the streaming section
(`streaming:signin` on the stand-in's signed-out TIDAL), `--open=network` the network section
at an album of the stand-in's media server (`network:signin` the sign-in its studio computer
asks for); `--scroll=end` scrolls the panel or the page to its
foot. With `--snapshot-xaml` a panel or dialog is drawn to `<file>-popup1.png` beside the
window's picture. On the stand-in, `--open=settings` shows the crossfade on (4 s) and the phone
remote on, `--open=enhancers` an output to copy from, and the equalizer section (or
`--open=headphones`) "Living room" playing on the FiiO Q7 with its fifth band chosen, as the
design mocks have them (`--fake=empty`: no preset yet, the equalizer's empty state); the real
core's phone remote is never switched on by an option. The stand-in also has the playlists of
the mock (one smart, one with two tracks missing, one from TIDAL), synced lyrics for the first
track, quality reports for the album's tracks, and Qobuz signed in with ten favourite albums
(TIDAL signed out). A sign-in page, LRCLIB and the services are never reached by an option: the
sign-in window (WebView2) opens only on the listener's Sign in, on the real core.

## How the UI uses the model

- **Construct.** The real core: `RustBackend.Start(CoreFolders.Standard(options.Folders), version, options.Channel, hwnd)`
  once, on the UI thread after the main window exists (the window's handle is what the
  system's media controls are bound to), with `UiSettings.InFolder(folders.Data)` and
  `new ResumeStore(folders.Data)`. The stand-in: `new FakeBackend(FakeScene.BitPerfect)` (or
  another scene) with `new UiSettings(fake.UiSettingsValues())`, then
  `store.AdoptQueue(fake.SampleQueue, fake.StartIndex)` and
  `store.RememberDurations(fake.SampleDurations)`, and no resume store. Either way:
  `new PlayerStore(new PlayerApi(backend), settings, strings, dispatcher, resume)`, then
  `await store.LoadAsync()` (which brings the place kept back, waiting) and
  `store.AddPathsAsync(commandLinePaths, play: false)` (`Session.StartAsync`).
- **Files in.** `store.AddPathsAsync(paths)`: the core's `expand_paths` (folders walked, CUE
  sheets as their tracks), appended to the queue, the first played if nothing is (the web page's
  `addPaths`). The pickers (`Opening`) are the Windows App SDK's, which take the window's id.
- **Close.** `Session.Shutdown()`: the place and the settings to disk (2 s at most), then
  `bitspring_shutdown`, which stops playing and gives the DAC back.
- **The UI thread.** Hand the stores an `IUiDispatcher` over the window's `DispatcherQueue`
  (`HasThreadAccess`, and `Post` as `TryEnqueue`). Every change to what the XAML binds to
  happens on it; tests use `InlineDispatcher`.
- **Calls go off it.** The backend's calls run on their own threads and complete there; the
  stores await them and come back with `await ui.Resume()`. A view never calls the backend
  itself: it binds to properties and runs the stores' commands (`PlayIndexCommand`,
  `TogglePauseCommand`, `NextCommand`, ...).
- **Events come to it.** The core's events (`player`, `marks`, `remote`) arrive on the core's
  threads; the store posts each to the dispatcher before acting on it.
- **Polling.** `store.SetVisible(true/false)` as the window is shown or hidden: the status is
  polled every 250 ms while music plays, every 2 s at rest, not at all out of sight.
- **The sleep timer.** The moon on Now Playing: `SleepInAsync(minutes)`, `SleepAfterTrackAsync()`,
  `SleepOffAsync()` (`set_sleep_timer`). It is the core's, which pauses the music and takes it off
  by itself, with the window minimised too. `status.sleep` says how long it still has (its end is
  on a clock only the core can read), and `SleepTime` counts down from that once a second while
  the window can be seen. It is not kept: it goes with the app.
- **The queue.** A row is moved up or down and taken out from its menu, by Alt+↑/↓ and Delete
  (`Move`, `Remove`). Taken out, the one playing stops; what is still opening keeps its place
  among the entries left.
- **Outputs coming and going.** The core's `outputs` event: the music moves to a DAC or
  headphones plugged in and pauses when its output goes (`OutputPlug`, `PlayerStore.Outputs`).
  With "Play when headphones are connected" (`playOnPlug`, off at first) what was paused, stopped
  or waiting then plays there.
- **The cover.** `Session.GoToSource`: back to where the queue was started (`CoverPlace`): the
  folder, the track list, the playlist, the album, or the Network section for a track found there.
- **The library.** `new LibraryStore(api, store, settings, dispatcher)` beside the player
  (`Session`), then `await library.LoadAsync()`, which follows the core's `library` event; and
  `library.SetVisible(...)` as its section shows or goes (the status is asked every 10 s, every
  second while a scan runs). The albums and tracks are fetched again only when the library's revision changes;
  the index, the rows and the folder tree are built off the UI thread, and a search or a filter
  only recomputes the lists. Artwork comes as files from the core's cover cache
  (`CoverPathAsync`), decoded at the size shown (`CoverView`). Playing from the library hands
  the store paths (`PlayAlbumAsync`, `PlayFromAsync`, `ShuffleAsync`, `EnqueueAsync`); the
  Now Playing menu and the bar at the foot come back with `Session.Goto`. A folder played from
  the Folders section goes on into the next one as its last track starts (`PlayOn`): the player
  asks `PlayerStore.FolderAfter`, which the library answers whether its page is open or not. The
  section bar shows `LibraryStore.RowTabs`, the tabs chosen in the settings (`LibTabs`). The core
  scans at each start and when the folders change; music copied in meanwhile comes with Rescan, in
  the music folders dialog (`RescanAsync`). A tile's foot has the listener's hearts (the album's
  own, how many of its tracks have one). An album page's menu says where its files are (the tip on
  "Show in Folders") and can leave that folder out of the library (`SkipFolderAsync`, asked first).
- **The album page's checks.** "Check quality" (`CheckQualityAsync`) and, for an album a CD could
  hold, "Verify the rip" (`CheckRipAsync`, `rip_check`): the whole album read and compared with
  other people's rips in the CUETools database. It is the one thing in the library that goes
  online, so the page asks first (`RipDialog`); answers from before (`rip_cached`) show as the
  album opens, and the tracks that differ say so in their rows.
- **The network.** `NetworkStore`: going back up lands where the folder's list was left (`Place`,
  told by the page, which has the list). A saved computer's user name and password are changed
  from its menu (`ChangeSignIn`, the sign-in form again).
- **Error reports.** Rust panics are written by the core to `crash.txt` in the data folder, and so
  is an exception nothing in the app caught (`CrashNotes`, from `App.NoteCrashes`). The next start
  says there is a report (`CrashStore`, the notice at the window's foot, the others waiting
  meanwhile): to read, to copy, to take to GitHub by hand, or to delete. The app sends it nowhere.
- **Enhancers, output, settings.** `session.Enhancers.SetOpen(true/false)` and
  `session.Output.SetOpen(...)` as their flyouts open and close: the levelling's progress and the
  output's volume are asked only while open. A pick goes to the panel (`PickUpsample`,
  `PickFilter`, ...), which keeps it as the output's own (`dspByDevice` in `ui-settings.json`)
  and sends `set_dsp`; a step down the core took (the filter, the DSD rate) is adopted and said
  in the panel. Turning DSD over DoP on or off restarts a DSD track in place; the channel check
  (`channel_test`) takes over the output for three seconds, then the track that was on starts
  again (one waiting, paused at its place, keeps waiting).
  The settings page binds to `SettingsStore`: smooth pause and seek (`set_fades`), folders played
  through, playing when headphones are connected, crossfade (`set_crossfade`), the language (the strings swapped live), star ratings and lyrics online
  (kept for stage 7), the phone remote (`remote_enable`, `remote_new_address`, asked about
  first). Updates: `UpdateStore` (`Session.Updates`) asks the core's `update_check` 8 s after
  start and daily, quietly; a newer version shows a notice at the window's foot (what's new,
  Install, Later), and Settings → About says the version, checks on request and shows the update
  again. `update_install` downloads and checks the installer (`update_progress` for the bar); then
  the window closes, the session writes what it keeps, and the core's shutdown starts the
  installer (`/P /UPDATE /R /ARGS`), which starts the app again. Only the website's release build
  updates itself: in the others `update_check` says it is off, and About shows the version alone.
- **Equalizer.** `EqStore` (built once, in `Session.Eq`) over the player's EQ state:
  `PlayerStore.LoadAsync` adopts the earlier versions' one EQ (`eq_adopt`, for the output the
  app started on) and reads `eq_state`; the page asks again (`EqStore.OpenAsync`) when it comes
  up. Each output plays its own preset or none. An edit is heard at once and written when its
  gesture ends (`eq_save` with `persist`), one in flight at a time and the latest of each preset
  queued; a quit sends what still waits (`EqStore.FlushForQuitAsync`, off the UI thread). Undo
  and redo keep 100 steps. The curve is drawn by `EqMath` (ported from
  eqmath.ts and tested against the engine's own numbers, the Apple app's
  `Reference/eq-reference.json`). Import (a file, pasted text, a headphone profile), export (five
  formats, or Equalizer APO text to the clipboard) and the impulse response go through the core;
  AutoEQ's catalog (`eq_catalog`) is asked for only when the headphone profiles open. The
  headphone hint (`eq_suggest`, for a Bluetooth output never set up) is a card on the window.
- **Meters.** `LevelMeters.Frame(nowMs, store.Playing)` once per rendered frame
  (`CompositionTarget.Rendering`), then draw `Ballistics`; no bindings involved.

## The plan

- **2**: the shell and the Player on the stand-in's data (2a: the binding and the model; 2b: the WinUI app and Now Playing)
- **3**: live playback, and the system media controls (SMTC)
- **4**: the library (albums, artists, tracks, genres, folders; the album page; the music folders; the bar at the foot)
- **5**: enhancers, output, settings
- **6**: equalizer
- **7**: playlists, lyrics, quality, ABX, streaming
- **8**: settings import, MSIX with the old Store identity, the website installer, the updater, and the release switch (prepared: the owner releases it, `release/README.md`)
