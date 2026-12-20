// The library's tabs as set, for the library and its settings (the rules: libTabs.ts). Kept per
// machine, like the language.
import { libTabs, storedTabs, type LibTab } from "./libTabs";

const KEY = "lib.tabs";

function load(): LibTab[] {
  try {
    return libTabs(JSON.parse(localStorage.getItem(KEY) ?? "null"));
  } catch {
    return libTabs(null);
  }
}

const state = $state({ tabs: typeof localStorage !== "undefined" ? load() : libTabs(null) });

export const libraryTabs = {
  get value(): LibTab[] {
    return state.tabs;
  },
  set value(v: LibTab[]) {
    state.tabs = v;
    try {
      localStorage.setItem(KEY, JSON.stringify(storedTabs(v)));
    } catch {}
  },
};
