// Writes latest.json for a release: the file every installed website build (Mac DMG, Windows,
// Android APK, Linux AppImage) can read to learn about a new version. Upload it to the
// release next to the installers. The GitHub Latest URL is still used by older clients:
// keep it on a release whose packages all match the announced version.
//
//   node scripts/updater-manifest.mjs --version 0.3.0 --notes notes.md \
//     --mac-sig <BitSpring.app.tar.gz.sig> --win-sig <BitSpring-windows-setup.exe.sig> \
//     [--linux-sig <BitSpring-linux.AppImage.sig>] [--changed android,mac] > latest.json
//
// From the release that switches Windows to the native app (apps/windows/release/README.md):
//
//   node scripts/updater-manifest.mjs --version 0.28.0 --notes notes.md \
//     --mac-sig <BitSpring.app.tar.gz.sig> --win-native-sig <BitSpring-windows-setup.exe.sig> > latest.json
//
// --win-native-sig is the signature of the native app's NSIS installer (apps/windows/release),
// published as BitSpring-windows-setup.exe, and must name this release's version
// (`tauri signer sign --app-version <version>`): the native app's updater refuses a signature
// without one, so that a manifest can't pair a new version number with an older installer.
// It goes under `windows-native-x86_64`, the key the native app's updater reads
// (crates/updater), and under `windows-x86_64` too (the two share the
// one asset, so --win-sig goes): installed Tauri copies then download the native installer,
// which takes the Tauri updater's arguments and installs over them in place. Both keys count
// as `windows` for --changed. No bridge release is needed on Windows: the Tauri updater runs any
// NSIS installer the key signed, with /P /UPDATE /R /ARGS, and the native one takes them.
// Once a release has served `windows-native-x86_64`, a later one must too: a run with --win-sig
// whose previous release (fetched, or --previous) has that key stops with an error, rather than
// leave the native app without updates and send Tauri copies back to the Tauri installer.
//
// --changed names the platforms this release changes anything for (mac, windows, linux,
// android; default: all of them). Every platform's entry carries `changed_in`, the last
// version that changed it: this one for a platform named, else what the previous release's
// latest.json said (fetched from the latest release, or --previous <file>). An installed copy
// already at its `changed_in` isn't offered the update (see src-tauri/src/update_on.rs), so a
// release that only fixes Android doesn't ask every Mac and PC to update to the same app.
// Changes in crates/ or the app's own code touch every platform; Kotlin under gen/android, the
// Android USB driver and the like only Android.
//
// Expects these release assets (names are what the URLs below point at):
//   BitSpring-mac.app.tar.gz   the updater archive of the universal Mac app (bundle/macos/BitSpring.app.tar.gz)
//   BitSpring-windows-setup.exe  the NSIS installer (the Tauri app's, or from the switch on the native app's)
//   BitSpring-android.apk      the release-signed APK (Android checks the signing key itself)
//   BitSpring-linux.AppImage   the AppImage (it replaces itself on update; .deb installs don't update)
// --base overrides the download address (for testing against a local server).
//
// From 0.29.0 each platform releases on its own, under a tag of its own (RELEASING.md at the
// repository's root): a release of one platform carries that platform's files only. Its feed
// on the website names that platform alone, from the release's tag:
//
//   node scripts/updater-manifest.mjs --platform windows --version 0.29.0 --notes notes.md \
//     --win-native-sig <BitSpring-windows-setup.exe.sig> > windows.json
//   node scripts/updater-manifest.mjs --platform linux --version 0.29.0 --notes notes.md \
//     --linux-sig <BitSpring-linux.AppImage.sig> > linux.json
//
// The URLs point at <platform>-v<version> (--tag overrides it); changed_in is this version.
//
// The Mac's Tauri build for macOS 12 and 13 (apps/apple/release/mac-legacy) rides along with a
// Mac release, under its tag, in a feed of its own, /updates/darwin-legacy.json:
//
//   node scripts/updater-manifest.mjs --platform mac-legacy --version 0.30.1 --notes notes.md \
//     --mac-legacy-sig <BitSpring-mac-legacy.app.tar.gz.sig> > darwin-legacy.json
//
// Only copies that checked they run on macOS 12 or 13 ask for `darwin-legacy` (update_on.rs):
// darwin.json is read by Tauri copies on macOS 10.13 to 11 too, which this build can't run on,
// so it stays on 0.27.2. Sign the archive with --app-version. Tauri copies on macOS 14 or later
// read /updates/darwin-swift.json instead: keep that one on the newest Swift release.
//
// Keep the Tauri migration build on the website's /updates/darwin.json. Pin the first
// macOS 14+ Swift release separately, under /updates/darwin-swift.json, with:
//   node scripts/updater-manifest.mjs --version VERSION --mac-swift-sig BitSpring-mac-swift.app.tar.gz.sig
// The Swift archive has a distinct name and target so neither darwin.json nor GitHub Latest
// needs to advertise it to clients that predate the macOS version check.
import { readFileSync } from "node:fs";

const args = Object.fromEntries(
  process.argv.slice(2).reduce((acc, a, i, all) => (a.startsWith("--") ? [...acc, [a.slice(2), all[i + 1]]] : acc), []),
);
const swift = Object.hasOwn(args, "mac-swift-sig");
const native = Object.hasOwn(args, "win-native-sig");
// One platform's own release (see the header): which signature it needs.
const SINGLE = { windows: "win-native-sig", linux: "linux-sig", "mac-legacy": "mac-legacy-sig" };
const single = args.platform;
if (single !== undefined && !SINGLE[single]) {
  throw new Error(`--platform: ${single} has no feed made here (${Object.keys(SINGLE).join(", ")})`);
}
if (single && Object.keys(args).some((key) => !["platform", "version", "notes", "tag", "base", SINGLE[single]].includes(key))) {
  throw new Error(`--platform ${single} takes --version, --notes, --tag, --base and --${SINGLE[single]} only`);
}
const required = single
  ? ["version", SINGLE[single]]
  : swift ? ["version", "mac-swift-sig"] : ["version", "mac-sig", native ? "win-native-sig" : "win-sig"];
for (const k of required) if (!args[k]) throw new Error(`--${k} is required`);
if (native && Object.hasOwn(args, "win-sig")) {
  throw new Error("--win-native-sig signs the one Windows installer: leave --win-sig out");
}
if (swift && ["mac-sig", "win-sig", "win-native-sig", "linux-sig", "changed", "previous"].some((key) => Object.hasOwn(args, key))) {
  throw new Error("--mac-swift-sig generates a separate macOS migration manifest");
}

// The legacy Mac build is published with the Mac release, under its tag.
const tag = args.tag ?? (single ? `${single === "mac-legacy" ? "mac" : single}-v${args.version}` : `v${args.version}`);
const base = args.base ?? `https://github.com/crash2bash/bitspring/releases/download/${tag}`;
const swiftArchive = "BitSpring-mac-swift.app.tar.gz";
const legacyArchive = "BitSpring-mac-legacy.app.tar.gz";
// The repository was called hi-fi until 0.4.1, and those Android builds only download from an
// address under that name. GitHub redirects it to bitspring, so their APK link keeps the old one.
// It points at the release that last changed Android (see changedIn below): a release that
// leaves Android alone carries no APK, and old copies would otherwise be sent to a 404.
const androidBase = (v) => args.base ?? `https://github.com/crash2bash/hi-fi/releases/download/v${v}`;
function sig(path, platform, swiftOnly = false, versionRequired = false, legacyOnly = false) {
  const encoded = readFileSync(path, "utf8").trim();
  const comment = Buffer.from(encoded, "base64").toString("utf8")
    .split(/\r?\n/).find((line) => line.startsWith("trusted comment: "));
  if (!comment) throw new Error(`${platform}: updater signature has no trusted comment`);
  // Tauri checks this authenticated field when installing. changed_in only determines
  // when an update is offered; it cannot make an old archive match a newer version.
  const fields = comment.split("\t");
  const signedVersion = fields.find((field) => field.startsWith("version:"))?.slice(8);
  const signedFile = fields.find((field) => field.startsWith("file:"))?.slice(5);
  if (signedVersion !== undefined && signedVersion !== args.version) {
    throw new Error(`${platform}: package was signed for ${signedVersion}; release is ${args.version}`);
  }
  if (swiftOnly && (signedFile !== swiftArchive || signedVersion === undefined)) {
    throw new Error(`Sign ${swiftArchive} with --app-version ${args.version}`);
  }
  // The native Windows app's updater (crates/updater) installs nothing whose signature doesn't
  // name the version: a manifest it can't use is caught here, not on users' machines.
  if (versionRequired && signedVersion === undefined) {
    throw new Error(`${platform}: sign the installer with --app-version ${args.version}`);
  }
  if (!swiftOnly && signedFile === swiftArchive) {
    throw new Error("The Swift archive can only be used with --mac-swift-sig");
  }
  // The macOS 12-13 build under darwin or darwin-<arch> would reach Macs older than macOS 12.
  if (!legacyOnly && signedFile === legacyArchive) {
    throw new Error("The legacy Mac archive can only be used with --platform mac-legacy");
  }
  if (legacyOnly && signedFile !== legacyArchive) {
    throw new Error(`Sign ${legacyArchive}, not ${signedFile}`);
  }
  return encoded;
}
// Only the "What's new" part of the release notes: the rest is install instructions.
let notes = args.notes ? readFileSync(args.notes, "utf8") : "";
const m = notes.match(/\*\*What's new\*\*\s*\n([\s\S]*?)(\n\s*\n|$)/);
if (m) notes = m[1].trim();

const pubDate = new Date().toISOString().replace(/\.\d+Z$/, "Z");
const version = args.version;

if (single) {
  const entries = single === "windows"
    ? (() => {
        // Both Windows keys, as in a shared manifest: the native app reads windows-native-x86_64,
        // installed Tauri copies windows-x86_64 (and 0.26.1 the bare OS name).
        const entry = { signature: sig(args["win-native-sig"], "Windows (native)", false, true), url: `${base}/BitSpring-windows-setup.exe`, changed_in: version };
        return { "windows-x86_64": entry, "windows-native-x86_64": entry, windows: entry };
      })()
    : single === "mac-legacy"
    ? (() => {
        // Tauri names the signed file in the comment: the archive the URL points at, not another.
        const signature = sig(args["mac-legacy-sig"], "macOS legacy", false, true, true);
        // No darwin or darwin-<arch> key: those reach Macs older than macOS 12.
        return { "darwin-legacy": { signature, url: `${base}/${legacyArchive}`, changed_in: version } };
      })()
    : (() => {
        const entry = { signature: sig(args["linux-sig"], "Linux"), url: `${base}/BitSpring-linux.AppImage`, changed_in: version };
        return { "linux-x86_64": entry, linux: entry };
      })();
  process.stdout.write(JSON.stringify({ version, notes, pub_date: pubDate, platforms: entries }, null, 2) + "\n");
} else if (swift) {
  const signature = sig(args["mac-swift-sig"], "macOS Swift", true);
  const manifest = {
    version,
    notes,
    pub_date: pubDate,
    platforms: {
      "darwin-swift": { signature, url: `${base}/${swiftArchive}`, changed_in: version },
    },
  };
  process.stdout.write(JSON.stringify(manifest, null, 2) + "\n");
} else {
  process.stdout.write(JSON.stringify(await sharedManifest(), null, 2) + "\n");
}

async function sharedManifest() {
  // Which platform keys each --changed name stands for.
  const NAMES = {
    mac: ["darwin-aarch64", "darwin-x86_64"],
    windows: ["windows-x86_64", "windows-native-x86_64"],
    linux: ["linux-x86_64"],
    android: ["android-aarch64"],
  };
  const changed = (args.changed ?? Object.keys(NAMES).join(",")).split(",").map((n) => n.trim()).filter(Boolean);
  for (const n of changed) if (!NAMES[n]) throw new Error(`--changed: unknown platform ${n} (${Object.keys(NAMES).join(", ")})`);
  const changedKeys = new Set(changed.flatMap((n) => NAMES[n]));
  const someUnchanged = changedKeys.size < Object.values(NAMES).flat().length;
  let previous = null;
  // Read for the platforms this release leaves alone, and for a run with --win-sig: it must not
  // drop the native Windows app's entry once a release has had one.
  if (someUnchanged || !native) {
    previous = args.previous
      ? JSON.parse(readFileSync(args.previous, "utf8"))
      : await fetch("https://github.com/crash2bash/bitspring/releases/latest/download/latest.json").then((r) => {
          if (!r.ok) throw new Error(`previous latest.json: HTTP ${r.status}`);
          return r.json();
        });
    if (someUnchanged && previous.version === args.version) throw new Error("--previous is this very release: give the one before it");
  }
  if (!native && previous?.platforms?.["windows-native-x86_64"]) {
    throw new Error(
      `--win-sig: ${previous.version} already served the native Windows app (windows-native-x86_64); ` +
        "give --win-native-sig with the native installer's signature, or that app gets no update and Tauri copies get the Tauri installer again",
    );
  }
  /** The last version that changed `key`: this one, or the previous release's word for it. */
  const changedIn = (key) =>
    changedKeys.has(key) || !previous?.platforms?.[key] ? args.version : (previous.platforms[key].changed_in ?? previous.version);

  const mac = { signature: sig(args["mac-sig"], "macOS"), url: `${base}/BitSpring-mac.app.tar.gz` };
  const manifest = {
    version,
    notes,
    pub_date: pubDate,
    platforms: {
      // One universal app serves both Mac architectures.
      "darwin-aarch64": mac,
      "darwin-x86_64": mac,
      "windows-x86_64": { signature: sig(native ? args["win-native-sig"] : args["win-sig"], "Windows", false, native), url: `${base}/BitSpring-windows-setup.exe` },
      // Read by our own Android updater (Tauri's has no Android); no signature field: Android
      // only installs an update signed with the same key as the installed app.
      "android-aarch64": { signature: "", url: `${androidBase(changedIn("android-aarch64"))}/BitSpring-android.apk` },
    },
  };
  // The native Windows app (WinUI 3) from its first release on: its own key, the same installer.
  if (native) {
    manifest.platforms["windows-native-x86_64"] = { signature: sig(args["win-native-sig"], "Windows (native)", false, true), url: `${base}/BitSpring-windows-setup.exe` };
  }
  // Linux from 0.18.4 on: the AppImage, signed like the others.
  if (args["linux-sig"]) {
    manifest.platforms["linux-x86_64"] = { signature: sig(args["linux-sig"], "Linux"), url: `${base}/BitSpring-linux.AppImage` };
  }
  for (const [key, entry] of Object.entries(manifest.platforms)) {
    manifest.platforms[key] = { ...entry, changed_in: changedIn(key) };
  }
  // BitSpring 0.26.1 reads Update.target (OS only) for changed_in, while Tauri
  // selects the signed installer by OS and architecture. Supply both keys.
  for (const [os, key] of [["darwin", "darwin-aarch64"], ["windows", "windows-x86_64"], ["linux", "linux-x86_64"]]) {
    if (manifest.platforms[key]) manifest.platforms[os] = manifest.platforms[key];
  }
  return manifest;
}
