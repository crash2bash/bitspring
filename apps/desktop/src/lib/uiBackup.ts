// The page's own settings in a settings backup (Settings → Backup), and back.
//
// A backup is one file for every BitSpring app (format "bitspring-settings"): the core's stores,
// the library's folders, and the app's own settings as its "ui-settings.json". The native apps
// (Android, Mac and iPhone, Windows) keep that file as it is: one flat object, a key for each
// setting, its value as JSON ("language": "ru", "fades": true, "dspByDevice": {…}). The page keeps
// the same settings under the same keys in the web view's localStorage, each as the text of its
// JSON (its `save`), but for "language", kept as it is ("ru", not "\"ru\""). The native apps took
// the page's localStorage over in just this way when they replaced it (WebSettingsImport.swift,
// WebSettingsImport.cs), so a backup made here restores there and one made there restores here.
//
// So: each key under its own name, its text read as JSON (a text that isn't JSON, as a string);
// the language as its code, and none when it follows the system ("auto": the native apps keep
// none then). Back, the language goes in as it is and everything else as its JSON. Keys only the
// page has (its look, its layout) go under their own names: an app that doesn't know a key keeps
// it. Nothing secret is kept there (passwords and sign-ins are in the system's keyring, through
// the core).
//
// Restoring goes through the next start, as the core's stores do: the core puts the backup's
// "ui-settings.json" aside for the page (settings_backup.rs), and the page's very first step
// (hooks.client.ts), before any of it reads localStorage, puts it in place, and only then tells
// the core it may let go of it.
//
// Kept free of the UI (no runes, no Tauri) so node can test it, and so that first step loads
// nothing that reads the settings before they are in place.

/** The part of the web view's `Storage` this reads and writes. */
export interface Store {
  readonly length: number;
  key(index: number): string | null;
  getItem(key: string): string | null;
  setItem(key: string, value: string): void;
  removeItem(key: string): void;
}

/** The one key the page keeps as plain text, not as JSON (i18n.svelte.ts). */
const LANGUAGE = "language";
/** The language that follows the system's: no language at all in the native apps. */
const SYSTEM = "auto";

/** The page's settings in `store`, as a backup's "ui-settings.json" holds them. */
export function packUi(store: Store): Record<string, unknown> {
  const out: Record<string, unknown> = {};
  for (const [key, text] of Object.entries(snapshot(store))) {
    if (key === LANGUAGE) {
      if (text !== SYSTEM) out[key] = text;
      continue;
    }
    try {
      out[key] = JSON.parse(text);
    } catch {
      out[key] = text;
    }
  }
  return out;
}

/**
 * The page's settings from a backup's "ui-settings.json" (`settings`, any app's) in place of
 * those in `store`. Null: the app that saved it had none, so none are kept now. Anything but an
 * object leaves `store` as it is (false). All or none: a write that fails (no room) puts back
 * what was there, and the error goes on to the caller.
 */
export function restoreUi(store: Store, settings: unknown): boolean {
  let next: Record<string, unknown>;
  if (settings === null) next = {};
  else if (typeof settings === "object" && !Array.isArray(settings)) next = settings as Record<string, unknown>;
  else return false;
  const before = snapshot(store);
  try {
    replace(store, texts(next));
  } catch (e) {
    try {
      replace(store, before);
    } catch {
      // (Room for less than was there before: as much of it as goes back.)
    }
    throw e;
  }
  return true;
}

/** A backup's settings as the page keeps them: texts by key. */
function texts(settings: Record<string, unknown>): Record<string, string> {
  const out: Record<string, string> = {};
  for (const [key, value] of Object.entries(settings)) {
    if (key === LANGUAGE) {
      // (Anything but a code is none: the page follows the system then.)
      if (typeof value === "string") out[key] = value;
      continue;
    }
    // (null too: a key kept as "null" reads as JSON null again.)
    if (value !== undefined) out[key] = JSON.stringify(value);
  }
  return out;
}

/** `store` holding just `items`. */
function replace(store: Store, items: Record<string, string>) {
  for (const key of Object.keys(snapshot(store))) store.removeItem(key);
  for (const [key, text] of Object.entries(items)) store.setItem(key, text);
}

/** Every key of `store` with its text, read before any is changed (removing one moves the
 *  others' places). */
function snapshot(store: Store): Record<string, string> {
  const out: Record<string, string> = {};
  const keys: string[] = [];
  for (let i = 0; i < store.length; i++) {
    const key = store.key(i);
    if (key !== null) keys.push(key);
  }
  for (const key of keys) {
    const text = store.getItem(key);
    if (text !== null) out[key] = text;
  }
  return out;
}
