// The library's tabs as the listener sets them (libTabs.ts), as the Android app's LibTabsTest. Run: npm test
import assert from "node:assert/strict";
import test from "node:test";
import { LIB_VIEWS, libTabs, libViewOf, moved, openView, rowTabs, storedTabs, withShown } from "./libTabs.ts";

const views = (tabs) => tabs.map((t) => t.view);
const shown = (tabs) => views(tabs.filter((t) => t.shown));

test("nothing set is every tab in the app's order", () => {
  for (const none of [[], null, undefined, "albums", { albums: true }]) {
    const tabs = libTabs(none);
    assert.deepEqual(shown(tabs), [...LIB_VIEWS]);
    assert.deepEqual(storedTabs(tabs), [...LIB_VIEWS]);
  }
});

test("the stored order and hidden tabs come back", () => {
  const stored = ["folders", "albums", "-artists", "tracks", "-genres", "playlists"];
  const tabs = libTabs(stored);
  assert.deepEqual(views(tabs), ["folders", "albums", "artists", "tracks", "genres", "playlists"]);
  assert.deepEqual(shown(tabs), ["folders", "albums", "tracks", "playlists"]);
  assert.deepEqual(storedTabs(tabs), stored);
});

test("a list from another version still gives every tab once", () => {
  // An id no longer known goes, a repeat counts where it is first, a section not named joins at the end.
  const tabs = libTabs(["folders", "radio", 7, null, "-folders", "albums"]);
  assert.deepEqual(views(tabs), ["folders", "albums", "artists", "tracks", "genres", "playlists"]);
  assert.deepEqual(shown(tabs), views(tabs));
  // All hidden: the first shows.
  assert.deepEqual(shown(libTabs(["-genres", ...LIB_VIEWS.map((v) => `-${v}`)])), ["genres"]);
  assert.equal(libViewOf("radio"), null);
  assert.equal(libViewOf("folders"), "folders");
});

test("the last tab shown stays", () => {
  let tabs = libTabs(LIB_VIEWS.filter((v) => v !== "albums").map((v) => `-${v}`));
  assert.deepEqual(shown(tabs), ["albums"]);
  tabs = withShown(tabs, "albums", false);
  assert.deepEqual(shown(tabs), ["albums"]);
  tabs = withShown(tabs, "folders", true);
  tabs = withShown(tabs, "albums", false);
  assert.deepEqual(shown(tabs), ["folders"]);
});

test("a tab moves within the list", () => {
  const tabs = libTabs([]);
  assert.deepEqual(views(moved(tabs, "tracks", -1)), ["albums", "tracks", "artists", "genres", "folders", "playlists"]);
  assert.deepEqual(views(moved(tabs, "albums", 1)), ["artists", "albums", "tracks", "genres", "folders", "playlists"]);
  // At either end it stays.
  assert.deepEqual(moved(tabs, "albums", -1), tabs);
  assert.deepEqual(moved(tabs, "playlists", 1), tabs);
});

test("a hidden section open shows its tab where it stands", () => {
  const tabs = libTabs(["albums", "-artists", "folders", "-tracks", "genres", "playlists"]);
  assert.deepEqual(rowTabs(tabs, "folders"), ["albums", "folders", "genres", "playlists"]);
  // An album's artist opened from the Albums tab: Artists is there, in its place, while it is open.
  assert.deepEqual(rowTabs(tabs, "artists"), ["albums", "artists", "folders", "genres", "playlists"]);
});

test("the library opens on a tab of the row", () => {
  const tabs = libTabs(["folders", "-albums"]);
  // Nothing picked yet: the first tab shown.
  assert.equal(openView(tabs, null, null), "folders");
  assert.equal(openView(tabs, "genres", null), "genres");
  // The tab picked last, hidden since: the first shown again; picked again once it shows.
  assert.equal(openView(tabs, "albums", null), "folders");
  assert.equal(openView(withShown(tabs, "albums", true), "albums", null), "albums");
  // A hidden section reached this run stays open whatever is changed meanwhile.
  assert.equal(openView(moved(tabs, "genres", -1), "genres", "albums"), "albums");
});
