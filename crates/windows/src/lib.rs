//! bitspring_windows.dll, the library the WinUI 3 app (C#) loads: the C door between C#
//! (`[LibraryImport]` over include/bitspring_windows.h beside this crate) and the command layer's
//! door (`native.rs` in apps/desktop/src-tauri/src). README.md has the contract, the threading
//! rules and the folders to pass.
//!
//! On any target but Windows the library is empty: it only exists so that a workspace build on a
//! Mac or Linux goes through.

#[cfg(windows)]
mod door;

// Exported from the DLL by their names (`#[unsafe(no_mangle)]`); public here too, so that
// tests/door.rs can call them through the rlib.
#[cfg(windows)]
pub use door::{EventFn, bitspring_free, bitspring_invoke, bitspring_shutdown, bitspring_start};
