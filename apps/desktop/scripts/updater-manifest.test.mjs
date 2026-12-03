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
