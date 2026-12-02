//! libbitspring_apple.a, the library the Swift apps link: the C door between Swift (the
//! `BitSpringFFI` module, include/bitspring.h beside this crate) and the command layer's door
//! (`native.rs` in apps/desktop/src-tauri/src). README.md has the contract and the threading
//! rules.
//!
//! On any target but macOS and iOS the library is empty: it only exists so that a workspace
//! build on Windows or Linux goes through.

#[cfg(any(target_os = "macos", target_os = "ios"))]
mod door;
