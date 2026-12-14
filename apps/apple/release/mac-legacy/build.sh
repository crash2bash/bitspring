#!/bin/zsh
# BitSpring for macOS 12 and 13: the Tauri app, built from this checkout, signed with Developer ID
# through Xcode's cloud signing, notarised, and packed for the Mac release and darwin.json.
#
#   apps/apple/release/mac-legacy/build.sh <release folder> [<BitSpring-mac-swift.app.tar.gz>]
#
# The version is the Mac's (apps/apple/project-website.yml), not the Tauri app's tauri.conf.json,
# which counts Linux's releases (RELEASING.md): the build is given the Mac's number, and the Swift
# archive must carry it too. With the Swift archive of that release, also signs it for the
# Tauri updater and writes darwin-swift.json, so Tauri copies on macOS 14+ go to the current
# Swift app instead of staying on this build. Everything lands in <release folder>/legacy/final:
# the DMG, the updater archive, darwin-legacy.json (and darwin-swift.json) for /updates/.
# README.md beside this script says why each step is there.
set -euo pipefail

repo=$(cd "$(dirname "$0")/../../../.." && pwd)
R=$(cd "$1" && pwd)/legacy
swift_archive=${2:-}
mkdir -p $R
desktop=$repo/apps/desktop
version=$(sed -n 's/^ *MARKETING_VERSION: *"\(.*\)"/\1/p' $repo/apps/apple/project-website.yml)
[[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "no Mac version in project-website.yml"; exit 1; }
if [ -n "$swift_archive" ]; then
  swift_version=$(/usr/bin/tar -xOzf $swift_archive BitSpring.app/Contents/Info.plist | plutil -extract CFBundleShortVersionString raw -)
  [ "$swift_version" = "$version" ] || { echo "the Swift archive is $swift_version, the Mac release $version"; exit 1; }
fi
team=ZYVJ4SQ3GZ
echo "BitSpring legacy $version from $(git -C $repo rev-parse --short=8 HEAD) into $R"

# 1. The universal app, for macOS 12 and later (Rust, the C dependencies and Info.plist alike).
[ -d $desktop/node_modules ] || (cd $desktop && npm ci > $R/npm.log 2>&1)
# Absolute: the build runs in apps/desktop, the bundle is looked for from here.
target=${CARGO_TARGET_DIR:-$R/target}
mkdir -p $target && target=$(cd $target && pwd)
(cd $desktop && MACOSX_DEPLOYMENT_TARGET=12.0 CARGO_TARGET_DIR=$target \
  npx tauri build --target universal-apple-darwin --bundles app \
    --config src-tauri/tauri.legacy-mac.conf.json \
    --config "{\"version\":\"$version\",\"bundle\":{\"createUpdaterArtifacts\":false}}" \
  > $R/build.log 2>&1)
built=$target/universal-apple-darwin/release/bundle/macos/BitSpring.app
binary=$built/Contents/MacOS/hifi-desktop
[ "$(plutil -extract CFBundleShortVersionString raw $built/Contents/Info.plist)" = "$version" ] || { echo "built with another version"; exit 1; }
for arch in x86_64 arm64; do
  minos=$(vtool -arch $arch -show-build $binary | awk '/minos/ {print $2}')
  [ "$minos" = 12.0 ] || { echo "$arch built for macOS $minos, not 12.0"; exit 1; }
done
# ld says "object file (...) was built for newer 'macOS' version (14.0) than being linked (12.0)":
# minos above is the executable's alone, this is about what went into it.
! grep -Eqi "built for newer '?macOS'? version" $R/build.log || { echo "a dependency needs a newer macOS: see build.log"; exit 1; }

# 2. An Xcode archive around it, so `xcodebuild -exportArchive` can sign it with the team's
# cloud-managed Developer ID (no such certificate is on this Mac) and send it to notarisation,
# as the Swift app's release does. Hardened runtime, no entitlements: as the Swift app.
archive=$R/BitSpringLegacy-$version.xcarchive
rm -rf $archive $R/notary-upload $R/notarized
mkdir -p $archive/Products/Applications $archive/dSYMs
ditto $built $archive/Products/Applications/BitSpring.app
identity=$(security find-identity -v -p codesigning | sed -n 's/.*"\(Apple Development: .*\)"/\1/p' | head -1)
[ -n "$identity" ] || { echo "no Apple Development identity in the keychain"; exit 1; }
codesign --force --options runtime --timestamp=none --sign "$identity" $archive/Products/Applications/BitSpring.app
cat > $archive/Info.plist <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>ApplicationProperties</key><dict>
 <key>ApplicationPath</key><string>Applications/BitSpring.app</string>
 <key>Architectures</key><array><string>x86_64</string><string>arm64</string></array>
 <key>CFBundleIdentifier</key><string>dev.local.hifi</string>
 <key>CFBundleShortVersionString</key><string>$version</string>
 <key>CFBundleVersion</key><string>$version</string>
 <key>SigningIdentity</key><string>$identity</string>
 <key>Team</key><string>$team</string>
</dict>
<key>ArchiveVersion</key><integer>2</integer>
<key>CreationDate</key><date>$(date -u +%Y-%m-%dT%H:%M:%SZ)</date>
<key>Name</key><string>BitSpring-legacy</string>
<key>SchemeName</key><string>BitSpring-legacy</string>
</dict></plist>
EOF
cat > $R/notary-export.plist <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>method</key><string>developer-id</string>
  <key>destination</key><string>upload</string>
  <key>signingStyle</key><string>automatic</string>
  <key>teamID</key><string>$team</string>
  <key>manageAppVersionAndBuildNumber</key><false/>
</dict></plist>
EOF
xcodebuild -exportArchive -archivePath $archive -exportOptionsPlist $R/notary-export.plist \
  -exportPath $R/notary-upload -allowProvisioningUpdates > $R/notary-upload.log 2>&1

# 3. The notarised app back, once Apple is done (usually a minute or two; up to 30 here).
for try in {1..60}; do
  xcodebuild -exportNotarizedApp -archivePath $archive -exportPath $R/notarized > $R/export-notarized.log 2>&1 && break
  [ $try = 60 ] && { echo "not notarised after 30 minutes: see export-notarized.log"; exit 1; }
  sleep 30
done
app=$R/notarized/BitSpring.app
xcrun stapler validate $app
codesign --verify --strict --deep --all-architectures $app
/usr/sbin/spctl --assess --type execute --verbose=2 $app 2>&1 | grep -q "Notarized Developer ID"

# 4. The release files: the DMG to download, the archive the Tauri updater installs.
final=$R/final
rm -rf $final $R/dmg-src && mkdir -p $final $R/dmg-src
ditto $app $R/dmg-src/BitSpring.app
ln -s /Applications $R/dmg-src/Applications
hdiutil create -volname BitSpring -srcfolder $R/dmg-src -format UDZO -ov $final/BitSpring-mac-legacy.dmg > $R/dmg.log 2>&1
COPYFILE_DISABLE=1 /usr/bin/tar -czf $final/BitSpring-mac-legacy.app.tar.gz -C $R/notarized BitSpring.app

# 5. Updater signatures (the key installed Tauri copies check) and the website's feeds. Not
# darwin.json: Tauri copies on macOS 10.13 to 11 read it, and this build needs macOS 12.
password=$(security find-generic-password -s hifi-updater-key -w)
tauri_sign() {
  TAURI_SIGNING_PRIVATE_KEY_PASSWORD=$password node $desktop/node_modules/@tauri-apps/cli/tauri.js signer sign \
    --private-key-path $HOME/.tauri/hifi-updater.key --app-version $version "$1" > /dev/null
}
tauri_sign $final/BitSpring-mac-legacy.app.tar.gz
notes=()
[ -f $1/notes-mac.md ] && notes=(--notes $1/notes-mac.md)
node $desktop/scripts/updater-manifest.mjs --platform mac-legacy --version $version $notes \
  --mac-legacy-sig $final/BitSpring-mac-legacy.app.tar.gz.sig > $final/darwin-legacy.json
if [ -n "$swift_archive" ]; then
  # Signed in place of a copy: the release's file name is what the signature names.
  cp $swift_archive $final/BitSpring-mac-swift.app.tar.gz
  tauri_sign $final/BitSpring-mac-swift.app.tar.gz
  node $desktop/scripts/updater-manifest.mjs --version $version --tag mac-v$version $notes \
    --mac-swift-sig $final/BitSpring-mac-swift.app.tar.gz.sig > $final/darwin-swift.json
fi
(cd $final && shasum -a 256 BitSpring-mac-legacy.dmg BitSpring-mac-legacy.app.tar.gz)
echo "done: $final"
