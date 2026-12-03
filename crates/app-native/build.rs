//! The cfgs the command layer's sources expect, for a build without Tauri: what tauri-build
//! sets for the Tauri app (`mobile` / `desktop`), what apps/desktop/src-tauri/build.rs sets
//! (`system_media`, the MediaPlayer framework), and `native_shell`, this build's own mark.

fn main() {
    let os = std::env::var("CARGO_CFG_TARGET_OS").unwrap_or_default();
    println!("cargo::rustc-check-cfg=cfg(native_shell)");
    println!("cargo::rustc-check-cfg=cfg(mobile)");
    println!("cargo::rustc-check-cfg=cfg(desktop)");
    println!("cargo::rustc-check-cfg=cfg(system_media)");
    // Compiled without Tauri: the sources leave out what needs the real thing (windows, web
    // views, plugins, the macOS menu) and add the native shell's door (native.rs).
    println!("cargo:rustc-cfg=native_shell");
    // As tauri-build decides it.
    if os == "ios" || os == "android" {
        println!("cargo:rustc-cfg=mobile");
    } else {
        println!("cargo:rustc-cfg=desktop");
    }
    // From here on as in apps/desktop/src-tauri/build.rs.
    if os == "ios" || os == "macos" {
        println!("cargo:rustc-link-lib=framework=MediaPlayer");
    }
    if matches!(os.as_str(), "ios" | "android" | "macos" | "windows" | "linux") {
        println!("cargo:rustc-cfg=system_media");
    }
}
