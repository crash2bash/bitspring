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
  const generate = (version) => spawnSync(process.execPath, [
    generator, "--version", version, "--mac-sig", sig, "--win-sig", sig,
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

  const shared = generate("--mac-sig", sig, "--win-sig", sig);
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
