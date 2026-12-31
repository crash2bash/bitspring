// Where the queue was started and where the cover leads (playedFrom.ts), as the Android app's
// PlayedFromTest. Run: npm test
import assert from "node:assert/strict";
import test from "node:test";
import { coverPlace, decodePlayedFrom, encodePlayedFrom } from "./playedFrom.ts";

const music = "/Users/me/Music";

test("kept and read back", () => {
  const f = { kind: "folder", value: `${music}/БИ-2` };
  assert.deepEqual(decodePlayedFrom(encodePlayedFrom(f)), f);
  assert.deepEqual(decodePlayedFrom(encodePlayedFrom({ kind: "tracks", value: "" })), { kind: "tracks", value: "" });
  // (A folder name may hold a tab of its own: only the first one parts kind and value.)
  assert.deepEqual(decodePlayedFrom("folder\t/a\tb"), { kind: "folder", value: "/a\tb" });
  assert.equal(decodePlayedFrom(""), null);
  assert.equal(decodePlayedFrom(null), null);
  assert.equal(decodePlayedFrom("radio\tx"), null);
  assert.equal(encodePlayedFrom(null), "");
});

test("the cover leads back to where the queue was started", () => {
  const folder = { kind: "folder", value: `${music}/БИ-2` };
  assert.deepEqual(coverPlace(folder, `${music}/БИ-2/Аллилуйя/01.flac`), { kind: "folder" });
  // A CUE track: its image's folder.
  assert.deepEqual(coverPlace(folder, `${music}/БИ-2/2000/Image_CD.flac#cue:0-17266`), { kind: "folder" });
  // A track added to the queue from elsewhere: its album.
  assert.deepEqual(coverPlace(folder, `${music}/Kaleo/01.flac`), { kind: "album" });
  assert.deepEqual(coverPlace({ kind: "folder", value: `${music}/БИ` }, `${music}/БИ-2/01.flac`), { kind: "album" });
  assert.deepEqual(coverPlace({ kind: "tracks", value: "" }, `${music}/x.flac`), { kind: "tracks" });
  assert.deepEqual(coverPlace({ kind: "playlist", value: "p1" }, `${music}/x.flac`), { kind: "playlist", id: "p1" });
  assert.deepEqual(coverPlace({ kind: "album", value: "a1" }, `${music}/x.flac`), { kind: "album" });
  // Started elsewhere (streaming, files added): the album.
  assert.deepEqual(coverPlace(null, `${music}/x.flac`), { kind: "album" });
});

test("the cover of a track on the network leads to the Network tab", () => {
  assert.deepEqual(coverPlace(null, "http://192.168.1.10:9790/music/01.flac"), { kind: "network" });
  assert.deepEqual(coverPlace(null, "smb://nas.local/Music/Kaleo/01.flac"), { kind: "network" });
  // Whatever the queue was started from: it is in no album or folder of the library.
  assert.deepEqual(coverPlace({ kind: "folder", value: music }, "smb://nas.local/Music/01.flac"), { kind: "network" });
  // (A streaming track is not: its album is all the library can be asked for.)
  assert.deepEqual(coverPlace(null, "qobuz:track:1"), { kind: "album" });
});
