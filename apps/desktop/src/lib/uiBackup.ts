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
// it. A value of the wrong kind for a key the page knows (a list that is no list, say: a damaged
// file, or another app's idea of it) is left out, so the page starts with its default for it and
// not with a value it would fail on at every start, before its Settings could be reached; every
// other key goes in as it is. The queue is no setting and isn't here (it is in the web view's
// database, resumeStore.ts; a file of its own in the native apps). Nothing secret is kept there (passwords and sign-ins are in the system's keyring, through
// the core).
//
// Restoring goes through the next start, as the core's stores do: the core puts the backup's
// "ui-settings.json" aside for the page (settings_backup.rs), and the page's very first step
// (hooks.client.ts), before any of it reads localStorage, puts it in place, and only then tells
// the core it may let go of it.
//
// Kept free of the UI (no runes, no Tauri) so node can test it, and so that first step loads
// nothing that reads the settings before they are in place.

import { netPins } from "./netPins.ts";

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

type Kind = "bool" | "number" | "text" | "texts" | "textOrNone" | "object" | "numbers" | "dspByDevice" | "pins";

/** Every key the page reads (+page.svelte, Library, Streaming, Network, the *.svelte.ts
 *  modules), with the kind of value it reads there. The language is the page's own text. */
const KINDS: Record<string, Kind> = {
  device: "text",
  deviceByHand: "text",
  playOnPlug: "bool",
  exclusive: "bool",
  bitPerfectOutputs: "texts",
  dopDevices: "texts",
  fixedVolumeOutputs: "texts",
  shuffle: "bool",
  repeat: "text",
  folderPlayOn: "bool",
  folderPlayOnTail: "text",
  playedFrom: "text",
  dsp: "object",
  dspByDevice: "dspByDevice",
  eqHintDismissed: "texts",
  screen: "text",
  fades: "bool",
  crossfade: "number",
  lyrics: "bool",
  npFace: "text",
  look: "text",
  lyricsOnline: "bool",
  ratings: "bool",
  "lib.view": "text",
  "lib.tabs": "texts",
  "lib.albumSort": "text",
  "lib.trackSort": "text",
  "lib.trackAsc": "bool",
  "lib.folderSort": "text",
  "lib.hiResOnly": "bool",
  "lib.favOnly": "bool",
  "lib.folder": "textOrNone",
  "lib.folderScroll": "numbers",
  "stream.service": "text",
  "stream.tab": "text",
  "net.sort": "text",
  "net.pins": "pins",
};

function isObject(v: unknown): v is Record<string, unknown> {
  return typeof v === "object" && v !== null && !Array.isArray(v);
}

/** `value` as the page can read it under `key`, or undefined: left out. A list keeps only the
 *  entries of its kind, and the processing of each output only the outputs' that read, as the
 *  page's own loaders and the native apps' importers do. */
function checked(key: string, value: unknown): unknown {
  switch (KINDS[key]) {
    case undefined:
      return value;
    case "bool":
      return typeof value === "boolean" ? value : undefined;
    case "number":
      return typeof value === "number" && Number.isFinite(value) && value >= 0 ? value : undefined;
    case "text":
      return typeof value === "string" ? value : undefined;
    case "textOrNone":
      return typeof value === "string" || value === null ? value : undefined;
    case "texts":
      return Array.isArray(value) ? value.filter((v) => typeof v === "string") : undefined;
    case "object":
      return isObject(value) ? value : undefined;
    case "numbers":
      return isObject(value) ? Object.fromEntries(Object.entries(value).filter(([, n]) => typeof n === "number" && Number.isFinite(n))) : undefined;
    case "dspByDevice":
      // Each output's entry: its settings (an object), its name as last seen (a text).
      return isObject(value)
        ? Object.fromEntries(Object.entries(value).filter(([, e]) => isObject(e) && isObject(e.settings) && (e.name === undefined || typeof e.name === "string")))
        : undefined;
    case "pins":
      return Array.isArray(value) ? netPins(value) : undefined;
  }
}

/** A backup's settings as the page keeps them: texts by key. */
function texts(settings: Record<string, unknown>): Record<string, string> {
  const out: Record<string, string> = {};
  for (const [key, raw] of Object.entries(settings)) {
    if (key === LANGUAGE) {
      // (Anything but a code is none: the page follows the system then.)
      if (typeof raw === "string") out[key] = raw;
      continue;
    }
    const value = checked(key, raw);
    // (null too, where a key may be none: a key kept as "null" reads as JSON null again.)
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
