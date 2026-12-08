#!/bin/bash
# The Mac App Store's screenshots and preview takes, from the native app's demo scenes.
#
#   store/mac-capture.sh shots <BitSpringN.app>   → store/screenshots/mac/*.png (2880×1800, no alpha)
#   store/mac-capture.sh takes <BitSpringN.app> <folder>   → <folder>/*.mov, for previews/mac/edit.sh
#
# <BitSpringN.app> is a Debug build of the BitSpring-macOS scheme (apps/apple/project.yml). Each
# scene starts the app anew with `-demo …`, `-demoStreaming NO` (as the App Store build: no
# Streaming tab) and `-windowsize`: 1440x900 for the shots (2880 × 1800 on a Retina display),
# 1600x900 for the takes (16:9, cut to 1920 × 1080). The window is captured by the window server,
# so the display must be awake and the terminal allowed to record the screen. A take records the
# window's area of the screen: nothing may cover the window meanwhile (the pointer is moved to the
# corner first). Never the iPhone's rule here: the Mac is sold as bit-perfect, so its state shows.
set -euo pipefail
mode=${1:?shots or takes}
APP=${2:?the Debug BitSpringN.app}
here=$(cd "$(dirname "$0")" && pwd)
APP=$(cd "$APP" && pwd)
exe="$APP/Contents/MacOS/BitSpringN"
[ -x "$exe" ] || { echo "no BitSpringN in $APP" >&2; exit 2; }
tools=$(mktemp -d)
# Only this build's instance is stopped (another worktree's BitSpring N may be running).
trap 'pkill -f "^$exe" || true; rm -r "$tools"' EXIT

cat >"$tools/winid.swift" <<'SWIFT'
import CoreGraphics
// "<id> <x> <y> <w> <h>" of the app's largest window on screen (its owner, the app's name).
let owner = CommandLine.arguments[1]
let all = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as! [[String: Any]]
let size = { (w: [String: Any]) -> Double in let r = w[kCGWindowBounds as String] as! [String: Double]; return r["Width"]! * r["Height"]! }
if let w = all.filter({ $0[kCGWindowOwnerName as String] as? String == owner && $0[kCGWindowLayer as String] as? Int == 0 }).max(by: { size($0) < size($1) }),
   let r = w[kCGWindowBounds as String] as? [String: Double] {
    print(w[kCGWindowNumber as String]!, Int(r["X"]!), Int(r["Y"]!), Int(r["Width"]!), Int(r["Height"]!))
}
SWIFT
cat >"$tools/park.swift" <<'SWIFT'
import CoreGraphics
let b = CGDisplayBounds(CGMainDisplayID())
CGWarpMouseCursorPosition(CGPoint(x: b.maxX - 2, y: b.maxY - 2))
SWIFT
swiftc -O "$tools/winid.swift" -o "$tools/winid"
swiftc -O "$tools/park.swift" -o "$tools/park"

# Starts a scene and leaves its window's "<id> <x> <y> <w> <h>" in $win.
start() {
  local size=$1; shift
  pkill -f "^$exe" || true
  sleep 1
  # English: the en-US page's pictures, whatever this Mac's language.
  open -n "$APP" --args -language en -demoStreaming NO -windowsize "$size" "$@"
  win=""
  for _ in $(seq 1 40); do win=$("$tools/winid" "BitSpring N"); [ -n "$win" ] && break; sleep 0.5; done
  [ -n "$win" ] || { echo "no window for $*" >&2; exit 1; }
  sleep 7 # the scene settles, the meters come up
  osascript -e 'tell application id "dev.local.hifi.native" to activate' >/dev/null 2>&1 || true
  sleep 1.5
  win=$("$tools/winid" "BitSpring N")
}

shot() {
  local name=$1; shift
  local out="$here/screenshots/mac"
  start 1440x900 "$@"
  set -- $win
  screencapture -o -x -l "$1" "$tools/$name.png"
  # The window's rounded corners are transparent: laid on the app's own background, no alpha.
  ffmpeg -loglevel error -y -f lavfi -i color=c=0x0d0f14:s=2880x1800 -i "$tools/$name.png" \
    -filter_complex "[0][1]overlay=format=auto" -frames:v 1 -pix_fmt rgb24 "$out/$name.png"
  echo "$name.png"
}

take() {
  local name=$1 secs=$2; shift 2
  start 1600x900 "$@"
  set -- $win
  "$tools/park"
  screencapture -x -v -V "$secs" -R "$2,$3,$4,$5" "$tools/$name.mov"
  mv -f "$tools/$name.mov" "$takes/$name.mov"
  echo "$name.mov"
}

case $mode in
  shots)
    shot 1-bitperfect -demo bitperfect -face signal
    shot 2-library -demo bitperfect -tab library
    shot 3-album -demo bitperfect -tab library -album "Strings in Winter"
    shot 4-eq -demo eqprofile -tab eq -demoHeadphone "Audeze LCD-2"
    shot 5-processing -demo upsampled -face signal
    # Held at 1:50: the lyrics' Arabic line (there to test right-to-left) out of sight.
    shot 6-lyrics -demo lyrics -face lyrics -demoAt 110 -demoFrozen YES
    ;;
  takes)
    takes=${3:?folder for the takes}
    mkdir -p "$takes"
    take 1-signal 6 -demo bitperfect -face signal
    take 2-library 5 -demo bitperfect -tab library
    take 3-album 5 -demo bitperfect -tab library -album "Strings in Winter"
    take 4-eq 6 -demo eqprofile -tab eq -demoHeadphone "Audeze LCD-2"
    take 5-processing 6 -demo upsampled -face signal
    take 6-lyrics 7 -demo lyrics -face lyrics -demoAt 95
    ;;
  *) echo "shots or takes" >&2; exit 2 ;;
esac
