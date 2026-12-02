#!/usr/bin/env bash
# Build libbitspring_apple.a for the Apple platforms and wrap it as BitSpringCore.xcframework,
# the binary target of the Swift package apps/apple/BitSpringKit.
#
#   crates/apple/build.sh [--debug] [--store] [--host-only]
#
#   --debug      the dev profile: much quicker to build (only the engine and the image decoders
#                are optimised, see the root Cargo.toml), still plays in real time.
#   --store      the App Store variant: --no-default-features (no Qobuz/TIDAL, no updater).
#   --host-only  only a macOS slice for this Mac's own architecture: for quick work on the Mac
#                (swift build / swift test); the package then can't build for iPhone.
#
# Without --host-only the framework has three slices: macOS (arm64 and x86_64 joined with lipo),
# iOS devices (arm64) and the iOS simulator (arm64 only: Apple silicon Macs). It is written to
# apps/apple/BitSpringKit/Frameworks/BitSpringCore.xcframework (git ignores it): SwiftPM wants a
# binary target inside its package. Works from any folder.
#
# Needs Xcode (xcodebuild, lipo) and the Rust targets aarch64-apple-darwin, x86_64-apple-darwin,
# aarch64-apple-ios and aarch64-apple-ios-sim (`rustup target add ...`).
set -euo pipefail

usage() {
  echo "usage: $0 [--debug] [--store] [--host-only]" >&2
  exit 2
}

profile=release
profile_args=(--release)
feature_args=()
host_only=0
for arg in "$@"; do
  case "$arg" in
    --debug) profile=debug profile_args=() ;;
    --store) feature_args=(--no-default-features) ;;
    --host-only) host_only=1 ;;
    *) usage ;;
  esac
done

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="$(cd "$here/../.." && pwd)"
target_dir="${CARGO_TARGET_DIR:-$root/target}"
out="$root/apps/apple/BitSpringKit/Frameworks/BitSpringCore.xcframework"
work="$target_dir/bitspring-apple"

build() {
  echo "== $1 ($profile${feature_args:+, ${feature_args[*]}})" >&2
  # The oldest systems the apps run on (as in the Swift package's platforms): rustc's objects
  # and the C parts of dependencies (cc) are built for these, so the linker doesn't warn about
  # objects newer than the app. Only the one for the target at hand: given both, clang (under
  # coreaudio-sys's bindgen, whose target says only "darwin") takes a Mac build for an iPhone
  # one, and the macOS SDK's headers fail.
  # (Arrays expanded this way so an empty one doesn't trip `set -u` in macOS's bash 3.2.)
  case "$1" in
    *-apple-darwin) os_env=(MACOSX_DEPLOYMENT_TARGET=14.0) ;;
    *-apple-ios*) os_env=(IPHONEOS_DEPLOYMENT_TARGET=17.0) ;;
  esac
  env -u MACOSX_DEPLOYMENT_TARGET -u IPHONEOS_DEPLOYMENT_TARGET "${os_env[@]}" \
    cargo build --manifest-path "$root/Cargo.toml" -p bitspring-apple --target "$1" ${profile_args[@]+"${profile_args[@]}"} ${feature_args[@]+"${feature_args[@]}"}
}

lib() {
  echo "$target_dir/$1/$profile/libbitspring_apple.a"
}

rm -rf "$work"
# The header and module map in a folder of their own (see module.modulemap).
headers="$work/Headers"
mkdir -p "$headers/BitSpringFFI"
cp "$here/include/bitspring.h" "$here/include/module.modulemap" "$headers/BitSpringFFI/"

slices=()
if [ "$host_only" = 1 ]; then
  case "$(uname -m)" in
    arm64) host=aarch64-apple-darwin ;;
    x86_64) host=x86_64-apple-darwin ;;
    *) echo "not a Mac: $(uname -m)" >&2; exit 1 ;;
  esac
  build "$host"
  slices+=(-library "$(lib "$host")" -headers "$headers")
else
  for target in aarch64-apple-darwin x86_64-apple-darwin aarch64-apple-ios aarch64-apple-ios-sim; do
    build "$target"
  done
  mkdir -p "$work/macos"
  lipo -create "$(lib aarch64-apple-darwin)" "$(lib x86_64-apple-darwin)" -output "$work/macos/libbitspring_apple.a"
  slices+=(-library "$work/macos/libbitspring_apple.a" -headers "$headers")
  slices+=(-library "$(lib aarch64-apple-ios)" -headers "$headers")
  slices+=(-library "$(lib aarch64-apple-ios-sim)" -headers "$headers")
fi

rm -rf "$out"
mkdir -p "$(dirname "$out")"
xcodebuild -create-xcframework "${slices[@]}" -output "$out" >&2
echo "$out"
