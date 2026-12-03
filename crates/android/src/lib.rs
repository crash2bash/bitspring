//! libbitspring.so, the library the Android app loads: the JNI glue between the Kotlin object
//! `dev.local.hifi.core.Native` (kotlin/dev/local/hifi/core/Native.kt, beside this crate) and
//! the command layer's door (`native.rs` in apps/desktop/src-tauri/src). README.md has the
//! contract and the threading rules.
//!
//! On any target but Android the library is empty: it only exists so that a workspace build on
//! a computer goes through.

#[cfg(target_os = "android")]
mod glue;
