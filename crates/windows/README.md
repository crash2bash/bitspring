# bitspring-windows

`bitspring_windows.dll`, the library the Windows app (WinUI 3, C#) loads: the C door between C#
and the command layer's door (`native.rs` in `apps/desktop/src-tauri/src`, built without Tauri as
`bitspring-native`; see `crates/tauri-shim/README.md`). Both halves of the contract live here
and change together:

- `src/door.rs`: the Rust half (`bitspring_start`, `bitspring_invoke`, `bitspring_free`,
  `bitspring_shutdown`).
- `include/bitspring_windows.h`: the C half, written by hand. C# doesn't read headers: its
  `[LibraryImport]` declarations follow this one.
- `tests/door.rs`: the four functions called as C# calls them (C strings in, pointers out, every
  answer freed).

On any target but Windows the crate is an empty library, so `cargo build --workspace` on a Mac
or Linux builds it without complaint.

## The contract

| C | What it does |
|---|---|
| `bitspring_start(data_dir, cache_dir, local_data_dir, document_dir?, download_dir?, version, channel?, hwnd?, on_event, context?)` | Once per process, on the UI thread, after the main window exists: starts the core. `NULL` on success, else the error JSON. A second call is such an error and changes nothing. |
| `bitspring_invoke(command, args_json?, &ok?)` | Runs a command by its web UI name with its JSON arguments (`NULL` or `""` for none); returns the answer or the error JSON, never `NULL`; `ok` says which. |
| `bitspring_free(json?)` | Gives back a string the two above returned. `NULL` does nothing. |
| `bitspring_shutdown()` | The process is ending: playback stops, the DAC goes back to the system. |
| `on_event(name, payload_json, context)` (C#, called by Rust) | Each event (`player`, `library`, `marks`, `remote`, `streaming-login`) with its JSON payload and the `context` given to `start`, untouched. |

`?` marks what may be `NULL`. `hwnd` is the main window's `HWND`
(`WindowNative.GetWindowHandle(window)`): the system media controls (SMTC: the media keys, the
player in the volume flyout and on the lock screen) bind to it. `NULL` means no system media
controls; nothing else changes (the tests start that way). `channel` is the build the app is: `dev`
(the default for `NULL`), `website` or `store` (anything else is an error); only `website` lets
`update_check` and `update_install` work, and only in a release DLL built with the `updater`
feature (see Building).

In C# every function is a `static partial` method with `[LibraryImport("bitspring_windows",
StringMarshalling = StringMarshalling.Utf8)]`, but the returned strings are `IntPtr` (or `byte*`),
not `string`: the marshaller would free them with the wrong allocator. Read them with
`Marshal.PtrToStringUTF8`, then hand them to `bitspring_free`. `bool` is C's, one byte: declare
`ok` as `[MarshalAs(UnmanagedType.U1)] out bool` (the default for `bool` is the four-byte Win32
`BOOL`), or as a `byte*`. The callback is a static method marked
`[UnmanagedCallersOnly(CallConvs = new[] { typeof(CallConvCdecl) })]`, passed as a
`delegate* unmanaged[Cdecl]<byte*, byte*, nint, void>`; `context` is whatever the app likes,
typically `GCHandle.ToIntPtr` of a handle it never frees. An exception must not leave the
callback (in an `[UnmanagedCallersOnly]` method it ends the process): catch everything there.

An error is JSON, the shape the web UI got: `{"code": ..., ...}`, and
`{"code":"other","message":...}` for an unknown command, arguments that don't fit, a command
that broke, a required argument left `NULL` or empty, text that isn't UTF-8, or a failure of the
door itself. A few commands (`quality_check`) reject with plain text, which arrives as a JSON
string: read it as `other` with that message.

Who frees what:

- A string Rust returns (`bitspring_start`'s error, every `bitspring_invoke` answer) belongs to
  the caller until it goes back through `bitspring_free`, once. Never `Marshal.FreeHGlobal`,
  `FreeCoTaskMem` or `free()` it: Rust's allocator made it.
- A string the caller passes is only read during the call; Rust copies what it keeps.
- The strings `on_event` gets are valid only during that call; copy what you keep.
- `context` is never read or freed by Rust: it comes back to `on_event` as it was given, for the
  rest of the process.

Strings are NUL-terminated UTF-8, paths included: Windows names files in UTF-16, C# converts
them to UTF-8 on the way in, and the door makes a path of the text (bytes that aren't UTF-8 are
an `other` error; an empty path counts as missing). Nothing unwinds into C#: every entry point
runs under `catch_unwind`, and a panic becomes an `other` error (the command layer catches its
own panics too, and the crash report has them).

## Threads

- `bitspring_start` once, on the UI thread, after the main window exists (in `OnLaunched`, once
  `MainWindow` is made), as Tauri's setup ran: the system media controls bind to that window
  there. Start-up already sends events: they reach whoever is subscribed then, so screens ask
  for the state when they appear.
- `bitspring_invoke` from any thread but the UI thread (`Task.Run`), as many at once as you
  like: it blocks until the command is done, and some take seconds (a device switching rates, a
  sign-in page left open for minutes).
- `on_event` runs on the core's own threads (the queue thread on every change of the playback
  state, the library scanner, ...), never the UI thread, several at once possible, and possibly
  while the core is in the middle of something. Copy the strings, hand the event on to the UI's
  `DispatcherQueue` (`TryEnqueue`), and return; never call `bitspring_invoke` from inside it and
  wait.
- `bitspring_shutdown` last, when the app closes.

## Folders

The paths passed to `start` must be the ones Tauri gave the old Windows app, or users lose
their library, playlists and settings. Tauri 2.12.5 (the version in `Cargo.lock`) resolves them
on Windows in `src/path/desktop.rs` (`mod desktop` is used on every target but Android): each
`app_*` folder is a `dirs` folder plus `/<identifier>`, as no `appDirectoriesOverride` is set in
any `tauri*.conf.json`. `dirs` 7.0.0 (`src/win.rs`) asks `dirs-sys` 0.5.0 (`src/lib.rs`,
`known_folder`), which calls `SHGetKnownFolderPath(<FOLDERID>, 0, NULL)`:

| `start` argument | Tauri call | `dirs` call | Known folder | Resolves to |
|---|---|---|---|---|
| `data_dir` | `app_data_dir()` | `data_dir()` | `FOLDERID_RoamingAppData` | `C:\Users\<user>\AppData\Roaming\<identifier>` |
| `cache_dir` | `app_cache_dir()` | `cache_dir()` (= `data_local_dir()`) | `FOLDERID_LocalAppData` | `C:\Users\<user>\AppData\Local\<identifier>` |
| `local_data_dir` | `app_local_data_dir()` | `data_local_dir()` | `FOLDERID_LocalAppData` | `C:\Users\<user>\AppData\Local\<identifier>` (the same as `cache_dir`) |
| `document_dir` | `document_dir()` | `document_dir()` | `FOLDERID_Documents` | `C:\Users\<user>\Documents`, or wherever the user moved it (OneDrive) |
| `download_dir` | `download_dir()` | `download_dir()` | `FOLDERID_Downloads` | `C:\Users\<user>\Downloads`, or wherever the user moved it |

With the identifiers of the two Windows apps in use:

| | Website (NSIS installer) | Microsoft Store (MSIX) |
|---|---|---|
| identifier | `dev.local.hifi` (`tauri.conf.json`) | `app.bitspring.player` (`tauri.msstore.conf.json`) |
| package | none | `BitSpring.BitSpring`, publisher `CN=35D6AEDE-C6FC-4C44-9EF3-67BAA17F4042`, family name `BitSpring.BitSpring_dv0qw4az5s52m` (`src-tauri/msstore/identity.json`) |
| `data_dir` to pass | `%APPDATA%\dev.local.hifi` | `%APPDATA%\app.bitspring.player` |
| `cache_dir`, `local_data_dir` to pass | `%LOCALAPPDATA%\dev.local.hifi` | `%LOCALAPPDATA%\app.bitspring.player` |
| where `data_dir`'s files really are | the same | `%LOCALAPPDATA%\Packages\BitSpring.BitSpring_dv0qw4az5s52m\LocalCache\Roaming\app.bitspring.player` |
| where `cache_dir`'s files really are | the same | `%LOCALAPPDATA%\Packages\BitSpring.BitSpring_dv0qw4az5s52m\LocalCache\Local\app.bitspring.player` |
| `document_dir`, `download_dir` | `Documents`, `Downloads` | `Documents`, `Downloads` (not redirected) |

In C#: `Environment.GetFolderPath(SpecialFolder.ApplicationData)`, `LocalApplicationData` and
`MyDocuments` ask `SHGetKnownFolderPath` for the same three folders with the same flags; Downloads
has no `SpecialFolder`, so call `SHGetKnownFolderPath(FOLDERID_Downloads)` itself. Then join the
old identifier, whatever the new app is called.

The Store build is packaged (MSIX) and runs with full trust (`runFullTrust`,
`Windows.FullTrustApplication` in `msstore/AppxManifest.xml`). Windows redirects such an app's
writes under `AppData` into the package's own folder,
`%LOCALAPPDATA%\Packages\<package family name>\LocalCache\{Roaming,Local}`, and shows the
package that folder merged into the usual paths. So the Tauri Store app asked for, and wrote to,
`%APPDATA%\app.bitspring.player`, but its files are in `LocalCache` (a machine with the Store app
installed shows `library.json` in `LocalCache\Roaming\app.bitspring.player` and `covers` in
`LocalCache\Local\app.bitspring.player`). Two things follow for the native MSIX:

- It must keep the same package identity (`Name` and `Publisher` in the manifest, hence the same
  family name): Windows finds the redirected files by it, and a Store update of the same package
  keeps them. A new identity starts with empty folders.
- It must pass the same unredirected paths (`%APPDATA%\app.bitspring.player`, ...), as a packaged
  desktop app, and not `ApplicationData.Current.LocalFolder` (that is the package's
  `LocalState`, where the Tauri app wrote nothing).

The website build isn't packaged: its folders are the plain ones, and an unpackaged native app
that passes them finds everything.

## Building

```text
cargo build -p bitspring-windows --release
```

gives `target\release\bitspring_windows.dll`, which goes next to the app's executable (C#
finds `bitspring_windows` there). For the Microsoft Store build add `--no-default-features`: no
Qobuz/TIDAL, as the Tauri Store build (`npm run build:msstore`, which passes the same flag; the
Store updates the app itself; build it into its own `--target-dir`, as `apps\windows\build.ps1`
does, so the two DLLs never overwrite each other). The `updater` feature is the native app's
updater (`crates/updater`, used by `update_on.rs`): Tauri's manifests, the platform key
`windows-native-x86_64`, the Tauri updater's public key (read from `tauri.conf.json` at build
time by `crates/app-native/build.rs`). `update_install` downloads and checks the installer;
`bitspring_shutdown` then starts it with the Tauri updater's arguments (`/P /UPDATE /R /ARGS`).

Check the exports (four functions, nothing else) from a Developer PowerShell for VS:

```text
dumpbin /exports target\release\bitspring_windows.dll
```

Tests: `cargo test -p bitspring-windows` (the door), `cargo test -p bitspring-native` (the
commands) and `cargo test -p bitspring-updater` (manifests, signatures, downloads, against a local
server and a throwaway key); CI runs both on Windows (`.github/workflows/windows-native.yml`).
