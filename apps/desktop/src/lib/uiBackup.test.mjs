// The page's own settings in a settings backup, and back (uiBackup.ts), as the Android app's
// SettingsBackupTest has its ui-settings.json. Run: npm test
import assert from "node:assert/strict";
import test from "node:test";
import { packUi, restoreUi } from "./uiBackup.ts";

/** localStorage as the web view has it: texts by key, in no order to count on. */
function store(items = {}) {
  const m = new Map(Object.entries(items));
  return {
    get length() {
      return m.size;
    },
    key: (i) => [...m.keys()][i] ?? null,
    getItem: (k) => (m.has(k) ? m.get(k) : null),
    setItem: (k, v) => void m.set(k, String(v)),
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
  bitPerfectOutputs: '["alsa:Q7:0"]',
  dspByDevice: '{"alsa:Q7:0":{"name":"FiiO Q7","settings":{"headroom":true}}}',
  "lib.folderSort": '"added"',
  folder: "null",
};

test("a backup holds every setting the page keeps, readable as JSON", () => {
  const ui = packUi(store(page));
  assert.deepEqual(Object.keys(ui.localStorage).sort(), Object.keys(page).sort());
  assert.equal(ui.localStorage.fades, true);
  assert.deepEqual(ui.localStorage.bitPerfectOutputs, ["alsa:Q7:0"]);
  assert.equal(ui.localStorage.dspByDevice["alsa:Q7:0"].name, "FiiO Q7");
  assert.equal(ui.localStorage.folder, null);
  // A string goes as the text kept: JSON or not, it comes back the same.
  assert.equal(ui.localStorage.look, '"glass"');
  assert.equal(ui.localStorage.language, "ru");
  // (And the whole survives the file.)
  assert.deepEqual(JSON.parse(JSON.stringify(ui)), ui);
});

test("restored, every key reads as it did", () => {
  const ui = JSON.parse(JSON.stringify(packUi(store(page))));
  // Another computer: settings of its own, some the backup doesn't have.
  const there = store({ look: '"classic"', screen: '"library"', exclusive: "false" });
  assert.ok(restoreUi(there, ui));
  assert.deepEqual(there.items(), page);
  assert.equal(JSON.parse(there.getItem("crossfade")), 6);
});

test("none in the backup: none kept", () => {
  const there = store({ look: '"classic"' });
  assert.ok(restoreUi(there, null));
  assert.equal(there.length, 0);
});

test("another app's settings leave the page's as they are", () => {
  // The Android app's own ui-settings.json: no "localStorage" in it.
  const there = store(page);
  assert.ok(!restoreUi(there, { look: "glass", language: "ru", dspByDevice: {} }));
  assert.ok(!restoreUi(there, { localStorage: ["look"] }));
  assert.ok(!restoreUi(there, "look"));
  assert.ok(!restoreUi(there, undefined));
  assert.deepEqual(there.items(), page);
});
