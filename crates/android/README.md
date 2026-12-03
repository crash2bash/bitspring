# bitspring-android

`libbitspring.so`, the library the Android app (Jetpack Compose, `apps/android`) loads: the JNI
glue between the Kotlin object `dev.local.hifi.core.Native` and the command layer's door
(`native.rs` in `apps/desktop/src-tauri/src`, built without Tauri as `bitspring-native`; see
`crates/tauri-shim/README.md`). Both halves of the contract live here and change together:

- `src/glue.rs`: the Rust half (`Java_dev_local_hifi_core_Native_*`).
- `kotlin/dev/local/hifi/core/Native.kt`: the Kotlin half. The app's Gradle build adds
  `crates/android/kotlin` as a source folder; it depends on nothing in the app.

On any target but Android the crate is an empty library, so `cargo build --workspace` on a
computer builds it without complaint.

## The contract

| Kotlin (`Native`, all `@JvmStatic`) | What it does |
|---|---|
| `start(context, dataDir, cacheDir, localDataDir, documentDir?, downloadDir?, version)` | Once per process: hands the VM and the Application context to `ndk-context`, finds `onEvent`, starts the core. Throws `CoreException` on failure, a second call included. |
| `invoke(command, argsJson): ByteArray` | Runs a command by its web UI name with its JSON arguments (`""` for none); the answer as UTF-8 JSON bytes. Throws `CoreException`. |
| `shutdown()` | The process is ending: the DAC goes back to the system. |
| `onEvent(name, payload)` (Kotlin, called by Rust) | Each event (`player`, `library`, `marks`, `remote`, `streaming-login`) with its JSON payload, forwarded to `Native.listener`. |

`CoreException.message` is the error as JSON, the shape the web UI got: `{"code": ..., ...}`,
and `{"code":"other","message":...}` for an unknown command, arguments that don't fit, a
command that broke, or a failure of the glue itself.

Answers are bytes, not a `String`: a library answer runs to megabytes, and JNI strings are
modified UTF-8, which turns every emoji in a title into a slow special case. Decode them with
whatever JSON reader the app uses, straight from the bytes.

The paths passed to `start` must be the ones Tauri gave the old app, or existing users lose
their library, playlists and settings. Tauri 2.12.5 (the version this repo builds the Tauri app
against) resolves them on Android in `app.tauri.PathPlugin`
(`mobile/android/src/main/java/app/tauri/PathPlugin.kt`) through `src/path/android.rs`, with no
identifier appended (the `appDirectoriesOverride` config is not set in `tauri.conf.json`):

| `Config` field | Tauri call → plugin command | Kotlin to pass | On a phone |
|---|---|---|---|
| `dataDir` | `app_data_dir()` → `getDataDir` | `context.dataDir.absolutePath` | `/data/user/0/dev.local.hifi` |
| `cacheDir` | `app_cache_dir()` → `getCacheDir` | `context.cacheDir.absolutePath` | `/data/user/0/dev.local.hifi/cache` |
| `localDataDir` | `app_local_data_dir()` → `getDataDir` | `context.dataDir.absolutePath` (same as `dataDir`) | `/data/user/0/dev.local.hifi` |
| `documentDir` | `document_dir()` → `getDocumentDir` | `context.getExternalFilesDir(Environment.DIRECTORY_DOCUMENTS)?.absolutePath` | `/storage/emulated/0/Android/data/dev.local.hifi/files/Documents` |
| `downloadDir` | `download_dir()` → `getDownloadDir` | `context.getExternalFilesDir(Environment.DIRECTORY_DOWNLOADS)?.absolutePath` | `/storage/emulated/0/Android/data/dev.local.hifi/files/Download` |

(Tauri asks the Activity, the new app may ask the Application: for these calls they answer the
same. `getExternalFilesDir` is null when shared storage isn't mounted; Tauri then gave an error,
which the Tauri app turned into `None`, as `null` does here.) `App.kt`'s `system.txt` and
`crash.txt` go to `dataDir` (Application `dataDir`), the folder `crash.rs` reads through
`app_data_dir()`: they agree.

## Threading

- `start` once, from any thread Java made (the class loader of a thread Java made sees the
  app's classes; `onEvent` is found then). Set `Native.listener` before it: start-up already
  sends events. Call it from `Application.onCreate` or soon after: loading `Native` loads the
  library, which also holds the native methods of `MainActivity`, `PlaybackService` and
  `UsbAudio`; they must not be called before.
- `invoke` from background threads, as many at once as you like; never from the main thread (it
  blocks until the command is done, and some take seconds: a device switching rates, a sign-in
  page left open).
- `onEvent` runs on the core's own threads (the queue thread on every change of the playback
  state, the library scanner, ...), never the main one, and possibly while the core is in the
  middle of something. Hand the event on (a channel, a `MutableSharedFlow`) and return; never call
  `invoke` from inside it and wait. An exception thrown there is logged to logcat and cleared:
  it does not reach the Rust thread. Each Rust thread is attached to the VM on its first event
  and stays attached.
- No Rust panic crosses JNI: the glue runs under `catch_unwind` and reports a panic of its
  own as a `CoreException`. A command that panics is caught in the command layer, which logs
  it and ends the process (the crash report is already written): a lock it held would stay
  poisoned and every later command would fail.

## ProGuard / R8

R8 sees no Kotlin caller for what Rust reaches by name, and drops or renames it. The app keeps:

```proguard
# The core's door (crates/android): Rust calls Native.onEvent and throws CoreException(String)
# by name, and exports Native's native methods under their Java names.
-keep class dev.local.hifi.core.Native { *; }
-keep class dev.local.hifi.core.CoreException { <init>(java.lang.String); }
# Classes the core reaches over JNI (android_media.rs, crates/engine/src/android_out.rs):
#   PlaybackService.update/progress/clear (media notification), nativeCommand, nativeSetVolume;
#   MainActivity.pickFolder, nativeFolderPicked, nativeStorageGranted;
#   Updater.allowed/install (builds with the updater); HiddenSheets.granted/copy;
#   UsbAudio list/requestPermission/open/descriptors/streaming/hardwareVolume/close, nativeUsbChanged.
-keep class dev.local.hifi.PlaybackService { *; }
-keep class dev.local.hifi.PlaybackService$Companion { *; }
-keep class dev.local.hifi.Updater { *; }
-keep class dev.local.hifi.MainActivity { *; }
-keep class dev.local.hifi.MainActivity$Companion { *; }
-keep class dev.local.hifi.UsbAudio { *; }
-keep class dev.local.hifi.HiddenSheets { *; }
-keepclasseswithmembernames,includedescriptorclasses class * {
    native <methods>;
}
# Line numbers in error reports.
-keepattributes SourceFile,LineNumberTable
```

(The Tauri app's list is `apps/desktop/src-tauri/gen/android/app/proguard-rules.pro`; the web
view's `InsetsBridge` and `@JavascriptInterface` rules have no place in the native app.) The
classes Rust looks up are found by these exact names, `dev.local.hifi.*`, through the
Application's class loader, with the signatures in those two Rust files.

## Building

```sh
crates/android/build.sh <debug|release> <jniLibs dir> [--no-default-features] [--features <list>] [abi ...]
```

Writes `<jniLibs dir>/<abi>/libbitspring.so`, `arm64-v8a` when no ABI is named. The features
are `streaming` (Qobuz, TIDAL) and `updater` (the APK updater), both on by default. The app's
store flavors (`apps/android/README.md`) each pass theirs: the website one
`--no-default-features --features streaming,updater`, Google Play `--no-default-features`
(neither), 4PDA `--no-default-features --features streaming`. It uses
`cargo-ndk` (`cargo install cargo-ndk`), API level 28 (the app's minSdk), `ANDROID_HOME`
(default `~/Library/Android/sdk`) and `ANDROID_NDK_HOME` (default its `ndk/27.2.12479018`).
`build.rs` links with `-z max-page-size=16384`: Android 15+ devices with 16 KB pages load the
library, as Google Play requires. Check a build with the NDK's tools:

```sh
llvm-nm -D --defined-only libbitspring.so | grep Java_   # the 3 Native_* and the 5 older exports
llvm-readelf -l libbitspring.so | grep LOAD              # Align 0x4000
```

In the dev profile only the engine and the image decoders are optimised (root `Cargo.toml`), so
a debug build is quick to make and still plays in real time.
