import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import test from "node:test";

const generator = fileURLToPath(new URL("./updater-manifest.mjs", import.meta.url));

test("the legacy manifest rejects a version different from the signed version", (t) => {
  const dir = mkdtempSync(join(tmpdir(), "bitspring-manifest-"));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const sig = join(dir, "update.sig");
  writeFileSync(sig, Buffer.from(
    "untrusted comment: test fixture\nsignature\n" +
    "trusted comment: timestamp:1\tfile:BitSpring.app.tar.gz\tversion:0.27.1\nglobal signature\n",
  ).toString("base64"));
  const previous = join(dir, "previous.json");
  writeFileSync(previous, JSON.stringify({ version: "0.27.0", platforms: {} }));
  const generate = (version) => spawnSync(process.execPath, [
    generator, "--version", version, "--mac-sig", sig, "--win-sig", sig, "--previous", previous,
  ], { encoding: "utf8" });

  const mismatched = generate("0.27.0");
  assert.notEqual(mismatched.status, 0);
  assert.match(mismatched.stderr, /macOS: package was signed for 0\.27\.1; release is 0\.27\.0/);
  assert.equal(mismatched.stdout, "");

  const matching = generate("0.27.1");
  assert.equal(matching.status, 0, matching.stderr);
  const manifest = JSON.parse(matching.stdout);
  assert.equal(manifest.version, "0.27.1");
  assert.equal(manifest.platforms["darwin-aarch64"].changed_in, manifest.version);
});

test("the Swift archive is reserved for the macOS migration target", (t) => {
  const dir = mkdtempSync(join(tmpdir(), "bitspring-manifest-"));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const sig = join(dir, "swift.sig");
  const signature = Buffer.from(
    "untrusted comment: test fixture\nsignature\n" +
    "trusted comment: timestamp:1\tfile:BitSpring-mac-swift.app.tar.gz\tversion:0.27.3\nglobal signature\n",
  ).toString("base64");
  writeFileSync(sig, signature);

  const generate = (...flags) => spawnSync(process.execPath, [
    generator, "--version", "0.27.3", ...flags,
  ], { encoding: "utf8" });
  const swift = generate("--mac-swift-sig", sig);
  assert.equal(swift.status, 0, swift.stderr);
  assert.deepEqual(JSON.parse(swift.stdout).platforms, {
    "darwin-swift": {
      signature,
      url: "https://github.com/crash2bash/bitspring/releases/download/v0.27.3/BitSpring-mac-swift.app.tar.gz",
      changed_in: "0.27.3",
    },
  });

  const previous = join(dir, "previous.json");
  writeFileSync(previous, JSON.stringify({ version: "0.27.2", platforms: {} }));
  const shared = generate("--mac-sig", sig, "--win-sig", sig, "--previous", previous);
  assert.notEqual(shared.status, 0);
  assert.match(shared.stderr, /Swift archive can only be used with --mac-swift-sig/);
  assert.equal(shared.stdout, "");
});

test("a release that leaves Android alone points old Android copies at the APK they last got", (t) => {
  const dir = mkdtempSync(join(tmpdir(), "bitspring-manifest-"));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const sig = join(dir, "update.sig");
  writeFileSync(sig, Buffer.from(
    "untrusted comment: test fixture\nsignature\n" +
    "trusted comment: timestamp:1\tfile:BitSpring.app.tar.gz\tversion:0.28.0\nglobal signature\n",
  ).toString("base64"));
  const previous = join(dir, "previous.json");
  writeFileSync(previous, JSON.stringify({
    version: "0.27.1",
    platforms: { "android-aarch64": { signature: "", url: "x", changed_in: "0.27.1" } },
  }));
  const run = (changed) => spawnSync(process.execPath, [
    generator, "--version", "0.28.0", "--mac-sig", sig, "--win-sig", sig, "--changed", changed, "--previous", previous,
  ], { encoding: "utf8" });

  const desktopOnly = run("mac,windows");
  assert.equal(desktopOnly.status, 0, desktopOnly.stderr);
  const android = JSON.parse(desktopOnly.stdout).platforms["android-aarch64"];
  assert.equal(android.changed_in, "0.27.1");
  assert.equal(android.url, "https://github.com/crash2bash/hi-fi/releases/download/v0.27.1/BitSpring-android.apk");

  const withAndroid = run("mac,windows,android");
  assert.equal(withAndroid.status, 0, withAndroid.stderr);
  assert.equal(JSON.parse(withAndroid.stdout).platforms["android-aarch64"].url,
    "https://github.com/crash2bash/hi-fi/releases/download/v0.28.0/BitSpring-android.apk");
});

test("the native Windows installer serves both Windows keys", (t) => {
  const dir = mkdtempSync(join(tmpdir(), "bitspring-manifest-"));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const sig = join(dir, "update.sig");
  const signature = Buffer.from(
    "untrusted comment: test fixture\nsignature\n" +
    "trusted comment: timestamp:1\tfile:BitSpring-windows-setup.exe\tversion:0.28.0\nglobal signature\n",
  ).toString("base64");
  writeFileSync(sig, signature);
  const previous = join(dir, "previous.json");
  writeFileSync(previous, JSON.stringify({
    version: "0.27.6",
    platforms: { "windows-x86_64": { signature: "", url: "x", changed_in: "0.27.5" } },
  }));
  const run = (...flags) => spawnSync(process.execPath, [
    generator, "--version", "0.28.0", "--mac-sig", sig, ...flags,
  ], { encoding: "utf8" });

  const switched = run("--win-native-sig", sig);
  assert.equal(switched.status, 0, switched.stderr);
  const platforms = JSON.parse(switched.stdout).platforms;
  const url = "https://github.com/crash2bash/bitspring/releases/download/v0.28.0/BitSpring-windows-setup.exe";
  assert.deepEqual(platforms["windows-native-x86_64"], { signature, url, changed_in: "0.28.0" });
  assert.deepEqual(platforms["windows-x86_64"], { signature, url, changed_in: "0.28.0" });
  assert.deepEqual(platforms.windows, platforms["windows-x86_64"]);

  // A release that leaves Windows alone keeps both keys' changed_in where they were.
  const macOnly = run("--win-native-sig", sig, "--changed", "mac", "--previous", previous);
  assert.equal(macOnly.status, 0, macOnly.stderr);
  const kept = JSON.parse(macOnly.stdout).platforms;
  assert.equal(kept["windows-x86_64"].changed_in, "0.27.5");
  assert.equal(kept["windows-native-x86_64"].changed_in, "0.28.0", "no earlier native entry: this release");

  const both = run("--win-native-sig", sig, "--win-sig", sig);
  assert.notEqual(both.status, 0);
  assert.match(both.stderr, /leave --win-sig out/);

  const tauriOnly = run("--win-sig", sig, "--previous", previous);
  assert.equal(tauriOnly.status, 0, tauriOnly.stderr);
  assert.equal(JSON.parse(tauriOnly.stdout).platforms["windows-native-x86_64"], undefined);
});

test("the native Windows installer's signature must name the version", (t) => {
  const dir = mkdtempSync(join(tmpdir(), "bitspring-manifest-"));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const mac = join(dir, "mac.sig");
  writeFileSync(mac, Buffer.from(
    "untrusted comment: test fixture\nsignature\n" +
    "trusted comment: timestamp:1\tfile:BitSpring.app.tar.gz\tversion:0.28.0\nglobal signature\n",
  ).toString("base64"));
  // As `tauri signer sign` writes it without --app-version.
  const unversioned = join(dir, "win.sig");
  writeFileSync(unversioned, Buffer.from(
    "untrusted comment: test fixture\nsignature\n" +
    "trusted comment: timestamp:1\tfile:BitSpring-windows-setup.exe\nglobal signature\n",
  ).toString("base64"));
  const result = spawnSync(process.execPath, [
    generator, "--version", "0.28.0", "--mac-sig", mac, "--win-native-sig", unversioned,
  ], { encoding: "utf8" });
  assert.notEqual(result.status, 0);
  assert.match(result.stderr, /sign the installer with --app-version 0\.28\.0/);
  assert.equal(result.stdout, "");
});

test("once a release served the native Windows app, a later one can't drop it", (t) => {
  const dir = mkdtempSync(join(tmpdir(), "bitspring-manifest-"));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const sig = join(dir, "update.sig");
  writeFileSync(sig, Buffer.from(
    "untrusted comment: test fixture\nsignature\n" +
    "trusted comment: timestamp:1\tfile:BitSpring-windows-setup.exe\tversion:0.28.1\nglobal signature\n",
  ).toString("base64"));
  const previous = join(dir, "previous.json");
  writeFileSync(previous, JSON.stringify({
    version: "0.28.0",
    platforms: {
      "windows-x86_64": { signature: "n", url: "x", changed_in: "0.28.0" },
      "windows-native-x86_64": { signature: "n", url: "x", changed_in: "0.28.0" },
    },
  }));
  const run = (...flags) => spawnSync(process.execPath, [
    generator, "--version", "0.28.1", "--mac-sig", sig, "--previous", previous, ...flags,
  ], { encoding: "utf8" });

  // Every platform changed, or Windows left alone: --win-sig is refused either way.
  for (const flags of [["--win-sig", sig], ["--win-sig", sig, "--changed", "mac"]]) {
    const dropped = run(...flags);
    assert.notEqual(dropped.status, 0);
    assert.match(dropped.stderr, /0\.28\.0 already served the native Windows app \(windows-native-x86_64\); give --win-native-sig/);
    assert.equal(dropped.stdout, "");
  }

  const kept = run("--win-native-sig", sig);
  assert.equal(kept.status, 0, kept.stderr);
  assert.equal(JSON.parse(kept.stdout).platforms["windows-native-x86_64"].changed_in, "0.28.1");
  const macOnly = run("--win-native-sig", sig, "--changed", "mac");
  assert.equal(macOnly.status, 0, macOnly.stderr);
  assert.equal(JSON.parse(macOnly.stdout).platforms["windows-native-x86_64"].changed_in, "0.28.0");
});