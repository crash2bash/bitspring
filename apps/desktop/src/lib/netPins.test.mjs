// Folders on the network pinned to the top of the Network tab (netPins.ts), as the Android app's
// NetPinsTest. Run: npm test
import assert from "node:assert/strict";
import test from "node:test";
import { netPins, pinFolder, pinTitle, withPin, withoutPin } from "./netPins.ts";

const hires = { server: "smb://nas.local", kind: "smb", serverName: "QNAP TS-220", path: [{ folder: "Music", title: "Music" }, { folder: "Music/hires", title: "hires" }] };
const jazz = { server: "dlna:uuid:4d696e69", kind: "dlna", serverName: "MiniDLNA", path: [{ folder: "1", title: "Music" }, { folder: "1$7", title: "Jazz" }] };

test("pins come back as stored", () => {
  assert.deepEqual(netPins(JSON.parse(JSON.stringify([hires, jazz]))), [hires, jazz]);
  assert.equal(pinFolder(hires), "Music/hires");
  assert.equal(pinTitle(hires), "hires");
});

test("a pin that can't be read is left out", () => {
  const bad = [{ ...hires, path: [] }, 42, null, { server: "x" }, { ...hires, path: [{ folder: "Music" }] }, { ...hires, path: [null] }];
  assert.deepEqual(netPins([...bad, jazz]), [jazz]);
  // The same folder twice: once, where it first was.
  assert.deepEqual(netPins([hires, jazz, { ...hires, serverName: "NAS" }]), [hires, jazz]);
  for (const none of [null, undefined, "hires", hires]) assert.deepEqual(netPins(none), []);
  // What another version added to a pin isn't kept: the Android app reads only what it knows.
  assert.deepEqual(netPins([{ ...jazz, art: "x" }]), [jazz]);
});

test("a folder is pinned once, and unpinned by its server and place", () => {
  let pins = withPin(withPin([], hires), jazz);
  // Pinned again (reached another way): it keeps its place.
  pins = withPin(pins, { ...hires, serverName: "NAS" });
  assert.deepEqual(pins, [hires, jazz]);
  // The same folder name on another server is another pin.
  assert.deepEqual(withoutPin(pins, "smb://other", "Music/hires"), [hires, jazz]);
  assert.deepEqual(withoutPin(pins, "smb://nas.local", "Music/hires"), [jazz]);
});
