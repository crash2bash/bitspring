# BitSpring for Windows (native)

The native Windows app: WinUI 3 and C# on .NET 10, over the same Rust core as every other
BitSpring app, reached through the C door of `bitspring_windows.dll` (`crates/windows`). It
replaces the Tauri app on Windows step by step (see the plan below); until the switch, releases
still ship the Tauri build.

## What is here

| Project | What it is | In the Apple app |
| --- | --- | --- |
| `BitSpring.Core` | The binding: the C door (`Native`), `RustBackend` (start, calls on its own threads, events to every subscriber, shutdown), `CoreException`, `CoreFolders` (the Tauri app's folders, website and Store builds), the `IBackend` interface. Copies `bitspring_windows.dll` next to whatever references it. | `BitSpringCore` |
| `BitSpring.Model` | Everything the screens bind to, with no UI framework: `PlayerApi` (the commands, typed), the core's types with their JSON (source-generated), `PlayerStore` and `MarksStore`, `Readout`, `MeterBallistics` and `LevelMeters`, `Strings` (the web UI's translations), `Format`, `UiSettings` (`ui-settings.json`, shared with the other apps), and `FakeBackend`, the stand-in core. | `BitSpringModel` |
| `BitSpring.Tests` | xunit tests: the model over the stand-in, and the binding over the real DLL. | `Tests/` |

The WinUI app project comes with stage 2b. The translations are not copied here: the model's
project links `apps/desktop/src/lib/locales/*.json` into its output (`locales\`).

## Build and test

`build.ps1` builds the DLL with cargo, then the solution against it, then runs the tests. It
runs from any folder, with the `cargo` and `dotnet` (.NET 10 SDK) on the PATH:

```powershell
apps\windows\build.ps1                          # Debug
apps\windows\build.ps1 -Configuration Release   # target\release, .NET Release
apps\windows\build.ps1 -Store                   # the Store build: cargo --no-default-features
```

Or by hand: `cargo build -p bitspring-windows [--release]`, then
`dotnet build apps/windows/BitSpring.slnx` and `dotnet test apps/windows/BitSpring.slnx`. The
projects take the newer of `target\release` and `target\debug`'s DLL, or the one
`-p:BitSpringNativeDll=<path>` names. Without a DLL everything still builds; only the tests of
the real core fail.

The core starts once per process, so the tests of the real core share one start (in a temporary
folder, with no window), and nothing they call opens an audio output.

## How the UI uses the model

- **Construct.** The real core: `RustBackend.Start(CoreFolders.Standard(AppBuild.Website), version, hwnd)`
  once, after the main window exists, and `UiSettings.InFolder(folders.Data)`. The stand-in:
  `new FakeBackend(FakeScene.BitPerfect)` (or `Processing`) with
  `new UiSettings(fake.UiSettingsValues())`, then `store.AdoptQueue(fake.SampleQueue, fake.StartIndex)`
  and `store.RememberDurations(fake.SampleDurations)`. Either way:
  `new PlayerStore(new PlayerApi(backend), settings, Strings.ForSystem(Dictionaries.Locate()), dispatcher)`,
  then `await store.LoadAsync()`.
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
- **Meters.** `LevelMeters.Frame(nowMs, store.Playing)` once per rendered frame
  (`CompositionTarget.Rendering`), then draw `Ballistics`; no bindings involved.

## The plan

- **2**: the shell and the Player on the stand-in's data (2a: this binding and model; 2b: the WinUI app)
- **3**: live playback, and the system media controls (SMTC)
- **4**: the library
- **5**: enhancers, output, settings
- **6**: equalizer
- **7**: playlists, lyrics, quality, ABX, streaming
- **8**: settings import, MSIX with the old Store identity, the website installer, the updater, and the release switch
