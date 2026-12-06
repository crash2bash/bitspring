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
    updater_key();
}

/// The Tauri updater's public key, from where the Tauri app keeps it (tauri.conf.json,
/// `plugins.updater.pubkey`), for the native Windows app's updater (update_on.rs): one key, one
/// place. The value is base64, so a plain look for the field does.
fn updater_key() {
    let conf = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("../../apps/desktop/src-tauri/tauri.conf.json");
    println!("cargo:rerun-if-changed={}", conf.display());
    let text = std::fs::read_to_string(&conf).unwrap_or_else(|e| panic!("{}: {e}", conf.display()));
    let key = text
        .split("\"pubkey\"")
        .nth(1)
        .and_then(|rest| rest.split('"').nth(1))
        .filter(|k| !k.is_empty() && k.bytes().all(|b| b.is_ascii_alphanumeric() || b"+/=".contains(&b)))
        .unwrap_or_else(|| panic!("{}: no updater pubkey", conf.display()));
    println!("cargo:rustc-env=BITSPRING_UPDATER_PUBKEY={key}");
}
