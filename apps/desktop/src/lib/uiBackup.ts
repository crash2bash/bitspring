// The page's own settings in a settings backup (Settings → Backup), and back.
//
// A backup is the Android app's file (format "bitspring-settings"): the core's stores, the
// library's folders, and the app's own settings as its "ui-settings.json". The Android app keeps
// those in that file; the page keeps them in the web view's localStorage, each under a key of its
// own ("look", "language", "dspByDevice", "lib.view"…). So the page's "ui-settings.json" is one
// object, `{ "localStorage": { key: value } }`: every key the page has, its value as JSON where
// it was kept as JSON (a switch, a list, the processing of each output), else the text as it was
// kept (the language: "ru"). Back, a text goes in as it is and anything else as its JSON, so each
// key reads as before. Nothing secret is kept there (passwords and sign-ins are in the system's
// keyring, through the core).
//
// Restoring goes through the next start, as the core's stores do: the core puts the backup's
// "ui-settings.json" aside for the page (settings_backup.rs), and the page's very first step
// (hooks.client.ts), before any of it reads localStorage, takes it and puts it in place.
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

/** What the page's "ui-settings.json" holds. */
export interface UiSettings {
  localStorage: Record<string, unknown>;
}

/** The page's settings in `store`, as a backup holds them. */
export function packUi(store: Store): UiSettings {
  const out: Record<string, unknown> = {};
  for (const key of keys(store)) {
    const text = store.getItem(key);
    if (text === null) continue;
    out[key] = asValue(text);
  }
  return { localStorage: out };
}

/** A kept text as the backup holds it: its JSON, unless that is a plain string (then the text
 *  itself, which goes back the same way whether it was JSON or not). */
function asValue(text: string): unknown {
  try {
    const v: unknown = JSON.parse(text);
    return typeof v === "string" ? text : v;
  } catch {
    return text;
  }
}

/**
 * The page's settings from a backup's "ui-settings.json" (`settings`) in place of those in
 * `store`. Null: the app that saved it had none, so none are kept now. One that isn't the page's
 * (another app's: the Android app's own file has no "localStorage") leaves `store` as it is.
 * Whether `store` was changed.
 */
export function restoreUi(store: Store, settings: unknown): boolean {
  let next: Record<string, unknown>;
  if (settings === null) next = {};
  else if (isObject(settings) && isObject(settings.localStorage)) next = settings.localStorage;
  else return false;
  for (const key of keys(store)) store.removeItem(key);
  for (const [key, value] of Object.entries(next)) {
    // (null: a key kept as "null" reads as JSON null again.)
    store.setItem(key, typeof value === "string" ? value : JSON.stringify(value));
  }
  return true;
}

function isObject(v: unknown): v is Record<string, unknown> {
  return typeof v === "object" && v !== null && !Array.isArray(v);
}

/** Every key of `store`, read before any is changed (removing one moves the others' places). */
function keys(store: Store): string[] {
  const out: string[] = [];
  for (let i = 0; i < store.length; i++) {
    const key = store.key(i);
    if (key !== null) out.push(key);
  }
  return out;
}
