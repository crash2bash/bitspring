// Dialogs as phone sheets (sheet.css draws them), and Android's Back: it closes the top sheet or
// leaves the page the app went into (an album, settings) instead of leaving the app.

import { pushState } from "$app/navigation";
import { isAndroid } from "./api";

/** The media query of every phone rule in the app. */
export const phoneLayout = typeof matchMedia === "undefined" ? null : matchMedia("(max-width: 700px), (max-height: 500px)");

/** The Navigation API (Chromium, so every Android WebView this runs in): which history entry is current. */
interface NavigationLike {
  currentEntry: { index: number } | null;
}
const navigation = typeof window === "undefined" ? undefined : (window as unknown as { navigation?: NavigationLike }).navigation;
const historyIndex = () => navigation?.currentEntry?.index ?? -1;

/** Back works this way here: the Android app (MainActivity hands Back to the WebView). */
const backHandled = isAndroid && !!navigation;

interface Entry {
  close: () => void;
  /** The history entry it added for Back to go back over; null until it is added. */
  index: number | null;
}

const entries: Entry[] = [];
/** A history.back() of ours that hasn't landed yet: a new entry waits for it, or that back
 *  would take the new entry away instead of the old one. */
let settled: Promise<void> = Promise.resolve();

if (typeof window !== "undefined") {
  // Back (or our own history.back() below): every entry now ahead of us closes. By position, not
  // by counting events: a Back pressed at any moment can't put them out of step.
  addEventListener("popstate", () => {
    const now = historyIndex();
    for (let i = entries.length - 1; i >= 0; i--) {
      const entry = entries[i];
      if (entry.index !== null && entry.index > now) {
        entries.splice(i, 1);
        entry.close();
      }
    }
  });
}

function goBackOne() {
  settled = settled.then(
    () =>
      new Promise<void>((resolve) => {
        const done = () => {
          removeEventListener("popstate", done);
          resolve();
        };
        addEventListener("popstate", done);
        // a back that has nothing to go back to never fires popstate
        setTimeout(done, 400);
        history.back();
      }),
  );
}

/**
 * While something is open (a sheet, an album page), Back on Android calls `close`. Returns the
 * function to call when it closes some other way. Does nothing elsewhere.
 */
export function backCloses(close: () => void): () => void {
  if (!backHandled) return () => {};
  const entry: Entry = { close, index: null };
  entries.push(entry);
  settled.then(() => {
    if (!entries.includes(entry)) return; // closed again before its turn
    pushState("", {});
    entry.index = historyIndex();
  });
  return () => {
    const i = entries.indexOf(entry);
    if (i < 0) return; // Back closed it: its entry is behind us already
    entries.splice(i, 1);
    // closed from the page: take its entry away, so Back doesn't land on it later
    if (entry.index !== null && historyIndex() >= entry.index) goBackOne();
  };
}

const openSheets = new Set<object>();

/** A dialog covers the whole screen now (a phone, with a sheet open). */
export function sheetCovers(): boolean {
  return openSheets.size > 0 && !!phoneLayout?.matches;
}

/** `use:sheet={close}` on a dialog that has class "sheet": it covers the screen on a phone, and
 *  Back closes it there. */
export function sheet(node: HTMLElement, close: () => void) {
  let onClose = close;
  const token = {};
  openSheets.add(token);
  const release = phoneLayout?.matches ? backCloses(() => onClose()) : () => {};
  return {
    update(next: () => void) {
      onClose = next;
    },
    destroy() {
      openSheets.delete(token);
      release();
    },
  };
}
