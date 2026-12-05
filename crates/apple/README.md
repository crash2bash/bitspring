# bitspring-apple

`libbitspring_apple.a`, the static library the Swift apps (Mac and iPhone, SwiftUI) link: the C
door between Swift and the command layer's door (`native.rs` in `apps/desktop/src-tauri/src`,
built without Tauri as `bitspring-native`; see `crates/tauri-shim/README.md`). Both halves of
the contract live here and change together:

- `src/door.rs`: the Rust half (`bitspring_start`, `bitspring_invoke`, `bitspring_free`,
  `bitspring_shutdown`).
- `include/bitspring.h` and `include/module.modulemap`: the C half, written by hand, which Swift
  imports as the module `BitSpringFFI`.

The Swift side over it is `apps/apple/BitSpringKit` (target `BitSpringCore`: `RustBackend`,
`CoreFolders`, `CoreError`). On any target but macOS and iOS the crate is an empty library, so
`cargo build --workspace` on Windows and Linux builds it without complaint.

## The contract

| C | What it does |
|---|---|
| `bitspring_start(data_dir, cache_dir, local_data_dir, document_dir?, download_dir?, version, on_event, context)` | Once per process, on the main thread: starts the core. `NULL` on success, else the error JSON. A second call is such an error. |
| `bitspring_invoke(command, args_json?, &ok)` | Runs a command by its web UI name with its JSON arguments (`NULL` or `""` for none); returns the answer or the error JSON, never `NULL`; `ok` says which. |
| `bitspring_free(json)` | Gives back a string the two above returned. |
| `bitspring_shutdown()` | The process is ending: playback stops, the DAC goes back to the system. |
| `on_event(name, payload_json, context)` (Swift, called by Rust) | Each event (`player`, `library`, `marks`, `remote`, `pad`, `streaming-login`) with its JSON payload and the `context` given to `start`, untouched. |

An error is JSON, the shape the web UI got: `{"code": ..., ...}`, and
`{"code":"other","message":...}` for an unknown command, arguments that don't fit, a command
that broke, a required argument left `NULL`, text that isn't UTF-8, or a failure of the door
itself. A few commands
(`quality_check`) reject with plain text, which arrives as a JSON string: read it as `other`
with that message (`CoreError` does).

Who frees what:

- A string Rust returns (`bitspring_start`'s error, every `bitspring_invoke` answer) belongs to
  the caller until it goes back through `bitspring_free`, once. Never `free()` it.
- A string the caller passes is only read during the call; Rust copies what it keeps.
- The strings `on_event` gets are valid only during that call; copy what you keep.
- `context` is never read or freed by Rust: it comes back to `on_event` as it was given, for the
  rest of the process (BitSpringKit passes a retained `EventHub` it never releases).

Strings are NUL-terminated UTF-8; paths are taken as the file system's bytes, whatever they are.
Nothing unwinds into Swift: every entry point runs under `catch_unwind`, and a panic becomes an
`other` error (the command layer catches its own panics too, and the crash report has them).

## Threads

- `bitspring_start` once, on the main thread, as Tauri's setup ran (`RustBackend.start` is
  `@MainActor`). The system media controls (`apple_media.rs`) hook up from there and do their
  work on the main dispatch queue, so the main thread must keep running its queue (any app
  does). Start-up already sends events: they reach whoever is subscribed then, which in
  BitSpringKit is nobody, so screens ask for the state when they appear.
- `bitspring_invoke` from any thread but the main one, as many at once as you like: it blocks
  until the command is done, and some take seconds (a device switching rates, a sign-in page
  left open for minutes). `RustBackend.invoke` runs it on a concurrent dispatch queue of its
  own, off the main thread and off Swift's cooperative pool.
- `on_event` runs on the core's own threads (the queue thread on every change of the playback
  state, the library scanner, ...), never the main one, several at once possible, and possibly
  while the core is in the middle of something. Hand the event on and return; never call
  `bitspring_invoke` from inside it and wait. `RustBackend` yields it to every `AsyncStream`
  subscribed.

## Folders

The paths passed to `start` must be the ones Tauri gave the old app, or users lose their
library, playlists and settings. Tauri 2.12.5 (the version this repo builds the Tauri app
against) resolves them on macOS **and iOS** in `src/path/desktop.rs` (`mod desktop` is used on
every target but Android), through the `dirs` 7 crate (`src/mac.rs`, also used on iOS), which
starts from `$HOME` (`dirs-sys` 0.5: the environment variable, and on macOS the user database if
it is unset). No `appDirectoriesOverride` is set in any `tauri*.conf.json`, so the `app_*`
folders are `<dirs folder>/<identifier>`:

| `start` argument | Tauri call | Resolves to |
|---|---|---|
| `data_dir` | `app_data_dir()` | `dirs::data_dir()` = `$HOME/Library/Application Support`, + `/<identifier>` |
| `cache_dir` | `app_cache_dir()` | `dirs::cache_dir()` = `$HOME/Library/Caches`, + `/<identifier>` |
| `local_data_dir` | `app_local_data_dir()` | `dirs::data_local_dir()` = `$HOME/Library/Application Support`, + `/<identifier>` (the same as `data_dir`) |
| `document_dir` | `document_dir()` | `$HOME/Documents` |
| `download_dir` | `download_dir()` | `$HOME/Downloads` |

With the identifiers and homes of the three apps in use:

| | Mac, from the website | Mac App Store (sandboxed) | iPhone |
|---|---|---|---|
| identifier | `dev.local.hifi` (`tauri.conf.json`) | `app.bitspring.player` (`tauri.appstore.conf.json`) | `app.bitspring.player` (`tauri.ios.conf.json`) |
| `$HOME` | `/Users/<user>` | `/Users/<user>/Library/Containers/app.bitspring.player/Data` | the app's container, `/var/mobile/Containers/Data/Application/<UUID>` (changes on updates and restores) |
| `data_dir`, `local_data_dir` | `~/Library/Application Support/dev.local.hifi` | `$HOME/Library/Application Support/app.bitspring.player` | `$HOME/Library/Application Support/app.bitspring.player` |
| `cache_dir` | `~/Library/Caches/dev.local.hifi` | `$HOME/Library/Caches/app.bitspring.player` | `$HOME/Library/Caches/app.bitspring.player` |
| `document_dir` | `~/Documents` | `$HOME/Documents` | `$HOME/Documents` (what Files shows as BitSpring) |
| `download_dir` | `~/Downloads` | `$HOME/Downloads` | `$HOME/Downloads` (passed though iOS has no such folder; the command layer uses it on computers only) |

`CoreFolders.standard(bundleIdentifier:)` in BitSpringKit works these out the same way, from
`$HOME` as the running app sees it. The identifier to pass is the old Tauri app's: a sandboxed
app only finds its old container if its own bundle id is the same, while the website's Mac app
may change its bundle id and still pass `dev.local.hifi` to find its folders.

## Building

```sh
crates/apple/build.sh [--debug] [--store] [--host-only]
```

Builds the library for `aarch64-apple-darwin`, `x86_64-apple-darwin` (joined with `lipo`),
`aarch64-apple-ios` and `aarch64-apple-ios-sim`, and wraps them, with the header and module map
in `Headers/BitSpringFFI/`, as
`apps/apple/BitSpringKit/Frameworks/BitSpringCore.xcframework` (git ignores it; SwiftPM wants a
binary target inside its package). `--debug` builds the dev profile (quick, and still plays in
real time: the root `Cargo.toml` optimises the engine and the image decoders in it), `--store`
the App Store variant (`--no-default-features`: no Qobuz/TIDAL, no updater; the iPhone never has
streaming anyway), and `--host-only` only this Mac's own macOS slice, for quick work on the Mac.
Deployment targets: macOS 14, iOS 17 (as the Swift package's platforms). Then:

```sh
cd apps/apple/BitSpringKit && swift test
```

A static library carries no list of what it links against: the system frameworks it needs are
named in `Package.swift` (`linkerSettings`), as rustc lists them
(`cargo rustc -p bitspring-apple --target <target> -- --print native-static-libs`). Check that
list when a dependency changes.
