// The page's own settings in a settings backup, and back (uiBackup.ts): the one flat
// ui-settings.json every BitSpring app reads, as the Android app's SettingsBackupTest has it.
// Run: npm test
import assert from "node:assert/strict";
import test from "node:test";
import { packUi, restoreUi } from "./uiBackup.ts";

/** localStorage as the web view has it: texts by key, in no order to count on. `full` makes the
 *  write of that key fail, as a full store does. */
function store(items = {}, full = null) {
  const m = new Map(Object.entries(items));
  return {
    get length() {
      return m.size;
    },
    key: (i) => [...m.keys()][i] ?? null,
    getItem: (k) => (m.has(k) ? m.get(k) : null),
    setItem: (k, v) => {
      if (k === full) throw new Error("QuotaExceededError");
      m.set(k, String(v));
    },
    removeItem: (k) => void m.delete(k),
    items: () => Object.fromEntries(m),
  };
}

// As the page keeps them: JSON by its own `save`, the language as plain text.
const page = {
  look: '"glass"',
  language: "ru",
  fades: "true",
  crossfade: "6",
  screen: '"library"',
  bitPerfectOutputs: '["alsa:Q7:0"]',
  dspByDevice: '{"alsa:Q7:0":{"name":"FiiO Q7","settings":{"headroom":true}}}',
  "lib.folderSort": '"added"',
  folder: "null",
};

test("a backup holds every setting flat, as the native apps keep them", () => {
  const ui = packUi(store(page));
  assert.deepEqual(Object.keys(ui).sort(), Object.keys(page).sort());
  assert.equal(ui.fades, true);
  assert.equal(ui.crossfade, 6);
  // A string is the string, not the text of its JSON; the language is its code.
  assert.equal(ui.screen, "library");
  assert.equal(ui["lib.folderSort"], "added");
  assert.equal(ui.language, "ru");
  // (Keys only the page has go under their own names.)
  assert.equal(ui.look, "glass");
  assert.deepEqual(ui.bitPerfectOutputs, ["alsa:Q7:0"]);
  assert.equal(ui.dspByDevice["alsa:Q7:0"].name, "FiiO Q7");
  assert.equal(ui.folder, null);
  // (And the whole survives the file.)
  assert.deepEqual(JSON.parse(JSON.stringify(ui)), ui);
});

test("the language that follows the system is none, as in the native apps", () => {
  assert.ok(!("language" in packUi(store({ language: "auto", fades: "false" }))));
  // (A text that isn't JSON stays a text.)
  assert.equal(packUi(store({ odd: "not json" })).odd, "not json");
});

test("restored, every key reads as it did", () => {
  const ui = JSON.parse(JSON.stringify(packUi(store(page))));
  // Another computer: settings of its own, some the backup doesn't have.
  const there = store({ look: '"classic"', npFace: '"signal"', exclusive: "false" });
  assert.ok(restoreUi(there, ui));
  assert.deepEqual(there.items(), page);
  assert.equal(JSON.parse(there.getItem("crossfade")), 6);
});

test("a Mac's or an Android phone's settings restore here", () => {
  // Their ui-settings.json as they write it: flat, the language a code, keys the page lacks.
  const mac = { language: "de", fades: false, repeat: "all", "lib.view": "folders", dopDevices: ["AppleUSBAudioEngine:Q7"], ratings: true };
  const android = { look: "material", language: "auto", volumeSkip: true, bitPerfectOutputs: ["usb:20b1:3008"] };
  const there = store(page);
  assert.ok(restoreUi(there, mac));
  assert.deepEqual(there.items(), {
    language: "de",
    fades: "false",
    repeat: '"all"',
    "lib.view": '"folders"',
    dopDevices: '["AppleUSBAudioEngine:Q7"]',
    ratings: "true",
  });
  assert.ok(restoreUi(there, android));
  // ("auto" as the page keeps it: the system's language.)
  assert.equal(there.getItem("language"), "auto");
  assert.equal(JSON.parse(there.getItem("look")), "material");
  assert.equal(JSON.parse(there.getItem("volumeSkip")), true);
  // And back the other way it reads as they wrote it, but the language that follows the system.
  const { language, ...rest } = android;
  assert.equal(language, "auto");
  assert.deepEqual(packUi(there), rest);
});

test("none in the backup: none kept", () => {
  const there = store({ look: '"classic"' });
  assert.ok(restoreUi(there, null));
  assert.equal(there.length, 0);
});

test("what isn't settings leaves the page's as they are", () => {
  const there = store(page);
  assert.ok(!restoreUi(there, ["look"]));
  assert.ok(!restoreUi(there, "look"));
  assert.ok(!restoreUi(there, undefined));
  assert.deepEqual(there.items(), page);
});

test("a write that fails half way puts the settings back as they were", () => {
  const there = store(page, "ratings");
  assert.throws(() => restoreUi(there, { language: "de", fades: false, ratings: true }), /Quota/);
  assert.deepEqual(there.items(), page);
});

test("a value of the wrong kind for a key the page reads is left out, so it starts", () => {
  const there = store(page);
  const damaged = {
    // Read at start as a list (`.includes`), a switch, a number, a text, each output's processing.
    dopDevices: "alsa:Q7:0",
    bitPerfectOutputs: ["alsa:Q7:0", 7, null],
    exclusive: "yes",
    crossfade: -3,
    screen: 42,
    "lib.folderScroll": { "/music": 120, "/bad": "far" },
    "lib.folder": null,
    dspByDevice: { good: { name: "Q7", settings: { headroom: false } }, bad: "none", worse: { settings: "flat" } },
    // Keys the page doesn't read go as they are, whatever they hold.
    volumeSkip: "on",
    fades: true,
  };
  assert.ok(restoreUi(there, damaged));
  assert.deepEqual(there.items(), {
    bitPerfectOutputs: '["alsa:Q7:0"]',
    "lib.folderScroll": '{"/music":120}',
    "lib.folder": "null",
    dspByDevice: '{"good":{"name":"Q7","settings":{"headroom":false}}}',
    volumeSkip: '"on"',
    fades: "true",
  });
  // Processing that isn't an object at all is none.
  assert.ok(restoreUi(there, { dspByDevice: ["x"], dsp: "flat" }));
  assert.equal(there.length, 0);
});

test("library tabs, pinned folders and folders played through go between the apps", () => {
  // As the Android app writes them.
  const pin = { server: "smb://nas.local", kind: "smb", serverName: "NAS", path: [{ folder: "Music", title: "Music" }] };
  const android = { "lib.tabs": ["folders", "-artists"], "net.pins": [pin], folderPlayOn: false, folderPlayOnTail: "/music/a.zip/01.flac" };
  const there = store();
  assert.ok(restoreUi(there, android));
  assert.deepEqual(packUi(there), android);
  // Damaged, what can be read of them stays.
  assert.ok(restoreUi(there, { "lib.tabs": ["folders", 3], "net.pins": [pin, { server: "x" }, 7], folderPlayOn: "no", folderPlayOnTail: null }));
  assert.deepEqual(packUi(there), { "lib.tabs": ["folders"], "net.pins": [pin] });
  assert.ok(restoreUi(there, { "lib.tabs": "folders", "net.pins": { pin } }));
  assert.equal(there.length, 0);
});

test("play on a plug goes between the apps, and only as a switch", () => {
  const there = store();
  assert.ok(restoreUi(there, { playOnPlug: true, deviceByHand: "alsa:Q7:0" }));
  assert.deepEqual(packUi(there), { playOnPlug: true, deviceByHand: "alsa:Q7:0" });
  assert.ok(restoreUi(there, { playOnPlug: "yes", deviceByHand: ["alsa:Q7:0"] }));
  assert.equal(there.length, 0);
});

test("where the queue was started goes between the apps, as a text", () => {
  const there = store();
  assert.ok(restoreUi(there, { playedFrom: "folder\t/Music/Halvorsen Quartet" }));
  assert.deepEqual(packUi(there), { playedFrom: "folder\t/Music/Halvorsen Quartet" });
  assert.ok(restoreUi(there, { playedFrom: { kind: "folder" } }));
  assert.equal(there.length, 0);
});
