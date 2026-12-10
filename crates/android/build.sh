#!/usr/bin/env bash
# Build libbitspring.so into an Android jniLibs folder: <out-dir>/<abi>/libbitspring.so.
#
#   crates/android/build.sh <debug|release> <out-dir> [--no-default-features] [--features <list>] [abi ...]
#
# ABIs are Android's names (arm64-v8a, armeabi-v7a, x86_64, x86); arm64-v8a when none is
# given. The features are bitspring-android's, `streaming` (Qobuz, TIDAL) and `updater` (the
# APK updater), both on by default: --no-default-features alone builds the Google Play variant
# (neither), `--no-default-features --features streaming` the 4PDA one (no updater). The app's
# Gradle build calls this, once per store flavor; it works from any folder.
#
# Needs cargo-ndk (`cargo install cargo-ndk`) and the Rust targets of the ABIs
# (`rustup target add aarch64-linux-android ...`). ANDROID_HOME and ANDROID_NDK_HOME are taken
# from the environment when set, else the SDK in ~/Library/Android/sdk and its NDK 27.2.12479018.
set -euo pipefail

usage() {
  echo "usage: $0 <debug|release> <out-dir> [--no-default-features] [--features <list>] [abi ...]" >&2
  exit 2
}

[ $# -ge 2 ] || usage
profile=$1
out=$2
shift 2

case "$profile" in
  debug) profile_args=() ;;
  release) profile_args=(--release) ;;
  *) usage ;;
esac

feature_args=()
abis=()
while [ $# -gt 0 ]; do
  case "$1" in
    --no-default-features) feature_args+=(--no-default-features) ;;
    --features)
      [ $# -ge 2 ] || usage
      feature_args+=(--features "$2")
      shift
      ;;
    --features=*) feature_args+=(--features "${1#--features=}") ;;
    -*) usage ;;
    *) abis+=("$1") ;;
  esac
  shift
done
[ ${#abis[@]} -gt 0 ] || abis=(arm64-v8a)

export ANDROID_HOME="${ANDROID_HOME:-$HOME/Library/Android/sdk}"
export ANDROID_NDK_HOME="${ANDROID_NDK_HOME:-$ANDROID_HOME/ndk/27.2.12479018}"

if ! command -v cargo-ndk >/dev/null 2>&1; then
  echo "cargo-ndk is missing: cargo install cargo-ndk" >&2
  exit 1
fi

target_args=()
for abi in "${abis[@]}"; do
  target_args+=(-t "$abi")
done

mkdir -p "$out"
out="$(cd "$out" && pwd)"
# From this crate's folder: cargo-ndk finds the workspace and its target folder from there.
cd "$(dirname "${BASH_SOURCE[0]}")"

# Reproducible: the library must come out the same on any machine, since F-Droid checks its own
# build of the play flavor against ours, byte for byte. Panic messages carry the source paths of
# the crates from crates.io, which sit under Cargo's home (/Users/<name>/.cargo here,
# /home/vagrant/.cargo on F-Droid's build server): they read /cargo/... instead. The workspace's
# own crates are named by relative paths already. The compiler is the one rust-toolchain.toml in
# this folder names.
cargo_home="${CARGO_HOME:-$HOME/.cargo}"
export RUSTFLAGS="${RUSTFLAGS:+$RUSTFLAGS }--remap-path-prefix=$cargo_home=/cargo"

# API level 28: the app's minSdk. The 16 KB page alignment comes from build.rs.
cargo ndk "${target_args[@]}" -P 28 -o "$out" \
  build -p bitspring-android \
  ${profile_args[@]+"${profile_args[@]}"} ${feature_args[@]+"${feature_args[@]}"}
