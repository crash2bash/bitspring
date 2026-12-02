//! Link libbitspring.so for 16 KB memory pages.
//!
//! Android 15 and later run on devices whose pages are 16 KB, and Google Play requires every
//! native library to load there. A library linked for 4 KB pages (NDK 27's default) refuses to
//! load on such a device, so its LOAD segments are aligned to 16 KB here.

fn main() {
    if std::env::var("CARGO_CFG_TARGET_OS").as_deref() == Ok("android") {
        println!("cargo:rustc-cdylib-link-arg=-Wl,-z,max-page-size=16384");
    }
}
