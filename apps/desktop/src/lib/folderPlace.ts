// Folder paths in the user's words: on a phone "Internal storage / Music", not
// /storage/emulated/0/Music.
import { isAndroid } from "./api";
import { t } from "./i18n.svelte";

export { folderParts, folderName, parentOf, isInside } from "./paths";
import { folderParts } from "./paths";

/** Android: the storage a path is on (internal, or a card or USB drive by its id), and
 *  the folders below that storage's root. Null for any other path. */
export function volumeOf(path: string): { key: string; internal: boolean; inside: string[] } | null {
  const m = /^\/storage\/(emulated\/\d+|[^/]+)(\/.*)?$/.exec(path);
  if (!m) return null;
  return { key: m[1], internal: m[1].startsWith("emulated/"), inside: folderParts(m[2] ?? "") };
}

export const volumeLabel = (v: { internal: boolean }) => t(v.internal ? "lib.internalStorage" : "lib.removableStorage");

/** A whole path as one line. */
export function folderLabel(path: string): string {
  const v = isAndroid ? volumeOf(path) : null;
  return v ? [volumeLabel(v), ...v.inside].join(" / ") : path;
}
