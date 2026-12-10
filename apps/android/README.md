# BitSpring for Android

The native Android app (Jetpack Compose) over the Rust core, which `crates/android/build.sh`
builds as `libbitspring.so` (see `crates/android/README.md`). The version is this app's own,
in `version.properties` here: an Android release changes that one file (nothing under
`apps/desktop`, whose version belongs to the Tauri builds). The version code is
`major * 1000000 + minor * 1000 + patch`. Only `arm64-v8a` is built. Publish an APK under the
GitHub tag `android-v<version>` of that file (`v<version>` up to 0.28.1; see the root
`RELEASING.md` for the numbering): the site's update feed (`/updates/android.json`) takes the
version from the release tag, and a copy whose own version differs would be offered it forever.

## The three variants

One flavor dimension, `store`. The same code in all three; what differs is the package, the
Rust features (`bitspring-android`'s `streaming` and `updater`) and the manifest:

| Flavor | Published as | Package | Rust features | Manifest |
|---|---|---|---|---|
| `site` | APK on GitHub Releases and the website | `dev.local.hifi` | `streaming`, `updater` | + `REQUEST_INSTALL_PACKAGES` (`src/site`) |
| `play` | AAB on Google Play | `app.bitspring.player` | none | − `READ_MEDIA_IMAGES` (`src/play`) |
| `forum` | APK on 4PDA | `app.bitspring.player` | `streaming` | as `main` |

- `site` keeps the Tauri app's package, so it updates the copies installed from the website.
- `play` has no Qobuz/TIDAL and no self-update (Play forbids an app updating itself), and no
  photo permission (Play allows it to gallery-like apps only): `folder.jpg` covers in the
  shared Music folder go unread there; embedded art and the app's own folder still work.
- `forum` is one app with `play` (same package, same key), with streaming and covers as on the
  website, without the updater: 4PDA posts each version itself.

The screens never ask which flavor they are in: they show the Streaming tab when the core's
`streaming_status` says `available`, and the update row and notice when `update_check` says
`enabled`, as the web UI did. One exception: updates are asked for and installed only in the
`site` flavor's `release` build (`BuildConfig.UPDATES`). The core is built in the release profile
for every build type, so it says `enabled` in the website's debug and benchmark builds too, and
those must never fetch or install the published APK. The Kotlin namespace is `dev.local.hifi` in every flavor (the JNI
names Rust exports depend on it).

The Network tab (media servers and shared folders, `docs/network-sources.md`) is in all three.
Its words are this app's own for now, in `app/src/main/assets/locales-android/<code>.json`,
read over the shared `apps/desktop/src/lib/locales` (a key there of the same name gives way).

Build types, for every flavor:

- `debug`: `<package>.native`, named "BitSpring N", so it installs beside a published copy
  (`play` and `forum` share `app.bitspring.player.native` and replace each other). Debug key.
- `benchmark`: the release code (minified, not debuggable) under the debug build's package and
  key, for frame timings.
- `release`: minified with `app/proguard-rules.pro`, unsigned.

The command-line hooks for putting the app in a given state (`MainActivity.applyDebugExtras`)
exist in `debug` and `benchmark` only.

## Building

From `apps/android`, with `JAVA_HOME` on JDK 21 (or 17+), `ANDROID_HOME` set, and `cargo-ndk`
plus the `aarch64-linux-android` Rust target installed. Each variant runs Cargo with its own
features into its own jniLibs folder (`app/build/generated/jniLibs/buildRust<Variant>/`); the first
release build of the core takes a few minutes, and each switch to another flavor relinks it
(about a minute).

| What | Command | Output (under `app/build/outputs/`) |
|---|---|---|
| Website APK | `./gradlew :app:assembleSiteRelease` | `apk/site/release/app-site-release-unsigned.apk` |
| Google Play bundle | `./gradlew :app:bundlePlayRelease` | `bundle/playRelease/app-play-release.aab` |
| F-Droid candidate APK | `./gradlew :app:assemblePlayRelease` | `apk/play/release/app-play-release-unsigned.apk` |
| 4PDA APK | `./gradlew :app:assembleForumRelease` | `apk/forum/release/app-forum-release-unsigned.apk` |
| All three releases | `./gradlew :app:assembleSiteRelease :app:assembleForumRelease :app:bundlePlayRelease` | as above |
| Debug build | `./gradlew :app:assembleDebug` (= `assembleSiteDebug`) | `apk/site/debug/app-site-debug.apk` |
| Benchmark build | `./gradlew :app:assembleBenchmark` (= `assembleSiteBenchmark`) | `apk/site/benchmark/app-site-benchmark.apk` |
| Another flavor's debug build | `./gradlew :app:assemblePlayDebug` / `assembleForumDebug` | `apk/<flavor>/debug/app-<flavor>-debug.apk` |
| Unit tests | `./gradlew :app:testDebugUnitTest` (= `testSiteDebugUnitTest`) | `app/build/reports/tests/` |

`assembleDebug`, `assembleBenchmark` and `testDebugUnitTest` use the `site` flavor.
`assembleRelease` builds APKs for all three flavors. Use the AAB for Google Play and the
`play` APK for F-Droid. The Android build needs no Node.js or npm setup.
The Rust compiler is the one `crates/android/rust-toolchain.toml` names (rustup installs it on
the first build); see [F-Droid](#f-droid-reproducible-builds) before changing it.
`-Prust.profile=debug` builds a quick, unoptimised core.

R8's mapping for each release is `app/build/outputs/mapping/<variant>Release/mapping.txt`
(Play Console takes it for readable crash reports).

## Signing (by hand, after the build)

Gradle signs nothing for release. The keys are not in this repository: the `site` APK is signed
with the key the website APK has always had (or Android refuses it as an update), the `play`
bundle and the `forum` APK with the one key of the `app.bitspring.player` package.

An APK: align it for 16 KB pages, then sign it (apksigner after zipalign, never the other way
round):

```sh
BT=$ANDROID_HOME/build-tools/36.0.0
$BT/zipalign -f -P 16 4 app-site-release-unsigned.apk aligned.apk
$BT/apksigner sign --ks <keystore> --ks-key-alias <alias> --out BitSpring-<version>-android.apk aligned.apk
$BT/apksigner verify --print-certs BitSpring-<version>-android.apk
```

The bundle: sign it with jarsigner (Play re-signs what it delivers):

```sh
jarsigner -sigalg SHA256withRSA -digestalg SHA-256 -keystore <keystore> app-play-release.aab <alias>
jarsigner -verify app-play-release.aab
```

## F-Droid (reproducible builds)

F-Droid builds the `play` flavor from source with the recipe in `fdroid/app.bitspring.player.yml`
(the copy we submit to [fdroiddata](https://gitlab.com/fdroid/fdroiddata); its one build entry is
a template, `commit: COMMIT`, which the workflow below fills in, and which the submission fills
with the first release signed this way: releases tagged before this setup don't reproduce), then downloads our
signed APK of the same version (`Binaries:`), copies our signature onto its own build and
publishes ours only if that signature holds: the two APKs must be the same byte for byte. So F-Droid
users get the app under our `app.bitspring.player` key, and can update it from 4PDA's and back.

**The APK we sign for F-Droid is built on GitHub, not on the Mac.** Two builds on one machine
come out identical, from any folder, but the Mac's Rust compiler (aarch64-apple-darwin) lays the
core's code out a little differently from F-Droid's (x86_64 Linux), for the same Android target
and the same sources. So the `F-Droid build` workflow (`.github/workflows/fdroid.yml`) builds it
the way F-Droid's server does, in F-Droid's buildserver image with `fdroid build` and this recipe,
and we sign that file. The key never leaves the Mac.

What keeps the build reproducible, and must stay so:

- **The Rust compiler** is pinned in `crates/android/rust-toolchain.toml`; the recipe installs
  whatever that file names. Raise it between releases, on purpose.
- **cargo-ndk 4.1.2** and **NDK 27.2.12479018** (`ndkVersion` in `app/build.gradle.kts`,
  `build.sh`'s default, the recipe's `ndk:`) change together, recipe included.
- **No machine in the library:** `build.sh` remaps Cargo's home to `/cargo`; the workspace's crates
  are named by relative paths. **No git in the APK:** `vcsInfo` is off for release.
- **Sign without touching the APK's layout:** `apksigner sign --alignment-preserved
  --v1-signing-enabled false`, on the APK as it was built (already aligned for 16 KB pages: no
  zipalign). apksigner's own re-alignment, or a v1 (JAR) signature, makes a file F-Droid's copy
  of the signature can't reproduce.

The F-Droid APK of a release: push the tag `android-v<version>` (`RELEASING.md`); the workflow
runs on it (about 15 minutes) and leaves the unsigned APK as the run's `fdroid-build` artifact.
Then, on the Mac:

```sh
gh run list --workflow fdroid.yml --branch android-v<version> --limit 1   # the run's id
gh run download <run id> -n fdroid-build -D fdroid-build
BT=$ANDROID_HOME/build-tools/36.0.0
$BT/apksigner sign --alignment-preserved --v1-signing-enabled false \
  --ks <keystore> --ks-key-alias <alias> \
  --out BitSpring-<version>-fdroid.apk fdroid-build/app.bitspring.player_<versionCode>.apk
$BT/apksigner verify --print-certs BitSpring-<version>-fdroid.apk
```

It goes into the release as `BitSpring-<version>-fdroid.apk`. Its key is the
`app.bitspring.player` one (certificate SHA-256 `119729ab…3e36`, the recipe's
`AllowedAPKSigningKeys`). Publishing the release runs the workflow once more: it builds again and
runs F-Droid's own check against that file, signer included, so a mismatch shows up on GitHub
before it does on F-Droid. The workflow also builds on pull requests that touch the Android
build, and by hand (Actions → F-Droid build: a commit, and a reference APK's URL to check).

F-Droid's bot finds a new version by the tag `android-v<version>` and reads its code from
`version.properties` (`versionCode=`, which the build checks against `version=`), so both lines
change together.
