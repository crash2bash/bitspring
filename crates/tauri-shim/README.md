# bitspring-tauri-shim

A small stand-in for the parts of [Tauri 2](https://tauri.app)'s Rust API that BitSpring's
command layer uses. It lets the same source files build twice:

| Package | Sources | `tauri` is | For |
|---|---|---|---|
| `hifi-desktop` (`apps/desktop/src-tauri`) | `apps/desktop/src-tauri/src` | Tauri itself | Windows, Linux (and for now Mac, iPhone, Android) with the Svelte UI in a web view |
| `bitspring-native` (`crates/app-native`) | the same files | this crate, renamed `tauri` in its `Cargo.toml` | native UIs: Jetpack Compose on Android, SwiftUI on Mac and iPhone (`crates/apple`), WinUI 3 on Windows (`crates/windows`) |

## Why imitate Tauri

The phones are moving to native UIs, without a web view and so without Tauri. Their UI must
call exactly the commands the web UI calls (97 of them, about 11 000 lines in
`apps/desktop/src-tauri/src`), with the same JSON in and out
(`apps/desktop/src/lib/api.ts`), while the desktop keeps the Tauri app. Moving the command layer
into a Tauri-free crate would touch every file that open pull requests edit, and two copies
would drift apart. So the files stay where they are, written against Tauri's API, and this
crate gives the second build the few pieces of that API they use. One command layer, two shells.

## What it covers

Only what the command layer uses, under Tauri's names and paths:

- `AppHandle` (cheap `Clone`, `Send + Sync`), with `package_info()` and `run_on_main_thread`
  (Apple platforms: the main dispatch queue; elsewhere it runs at once).
- `Manager`: `manage`, `state`, `try_state`, `path()` (`app_data_dir`, `app_cache_dir`,
  `app_local_data_dir`, `document_dir`, `download_dir`), `package_info`.
- `State<'_, T>` (derefs to `T`).
- `Emitter::emit(name, payload)`: the payload as JSON goes to the shell's event callback.
- `async_runtime::{spawn_blocking, block_on, JoinHandle}`: the closure runs at once on the
  calling thread (every call already runs on a thread of the shell's that waits for it), and
  awaiting gives the same `Result` Tauri's `JoinHandle` gives (a panic becomes an error).
- `http` (re-exported, for `cover_response`'s `Response`), `Url`, `Result`, `Error`.
- `#[command]` / `#[command(async)]` and `generate_handler![...]`, from
  `bitspring-tauri-shim-macros`, plus `command_names![...]` (not in Tauri).

`#[command]` keeps the function and adds `__cmd__<name>(&AppHandle, &Value) -> Result<Value,
Value>` next to it: `State` and `AppHandle` arguments are handed over, every other argument is
read from the JSON object under its name in camelCase (as Tauri reads it; a missing key is
`None` for an `Option`, an error otherwise), an `async fn` is driven to its end, and the answer
becomes JSON (`Ok(v)` → `Ok(v)`, `Err(e)` → `Err(e)`, a plain value → `Ok`). Whether the
answer is a `Result` is decided by its type, not its syntax (commands return through aliases
such as `CmdResult<T>`), the way Tauri's own macro decides it. `generate_handler!` gives a
function `(&AppHandle, command, args) -> Option<Result<Value, Value>>` that finds the command
by name (`None`: no such command).

What it doesn't cover (windows, web views, menus, plugins, URI schemes, Tauri's builder and
run loop) stays out of the second build: the sources put it behind
`#[cfg(not(native_shell))]`. When the compiler asks for something new, prefer that gate if it
is about the window or the web view; add it here if the command layer itself needs it.

## How the native build fits together

- `crates/app-native/Cargo.toml`: `[lib] path` is `apps/desktop/src-tauri/src/lib.rs`;
  `tauri = { package = "bitspring-tauri-shim", ... }`; the same other dependencies as the Tauri
  app; features `streaming` and `updater` (Android's own APK updater; the store build turns
  both off with `--no-default-features`).
- `crates/app-native/build.rs` sets `native_shell`, `mobile` or `desktop` (as tauri-build
  would) and `system_media` (as the Tauri app's build.rs does).
- `apps/desktop/src-tauri/src/native.rs` (only under `native_shell`) is the door:
  `native::start(config, on_event)`, `native::invoke(command, args_json)`,
  `native::shutdown()`, and the commands only a native UI needs (`cover_path`,
  `streaming_login_result`). Its module comment says how a shell uses them.
- `start_up` in lib.rs is the launch sequence both shells run; `with_commands!` in lib.rs is
  the one command list both shells register.

## Adding a command

1. Write it as for Tauri: `#[tauri::command]` (or `#[tauri::command(async)]`) on a function in
   `apps/desktop/src-tauri/src`.
2. Add its path to `with_commands!` in `lib.rs`. That is all: the Tauri app and the native
   build both take their list from there. (`every_command_is_listed` in
   `crates/app-native/tests/door.rs` fails for a command left out.)
3. A command only a native UI needs goes in `native.rs`, and on the list of `native_commands!`
   there.

Check both builds: `cargo build -p hifi-desktop`, `cargo test -p bitspring-native`, for the
phone `cargo check -p bitspring-native --target aarch64-linux-android`, and on Windows
`cargo test -p bitspring-windows` (the C door the WinUI 3 app loads).

To see what a command answers, without any UI:

```text
cargo run -p bitspring-native --example invoke -- <data_dir> <command> '<json args>'
```
