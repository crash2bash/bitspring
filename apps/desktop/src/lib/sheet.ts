// Dialogs as phone sheets (sheet.css draws them): which are open, and Android's Back closing the
// top one instead of the app.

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

interface Open {
  close: () => void;
  /** The history entry it added for Back to go back over, or null. */
  index: number | null;
}

const open: Open[] = [];

if (typeof window !== "undefined") {
  // Back (or our own history.back() below): every sheet whose entry is now behind us closes. By
  // position, not by counting events: a Back pressed at any moment can't put them out of step.
  addEventListener("popstate", () => {
    const now = historyIndex();
    for (let i = open.length - 1; i >= 0; i--) {
      const entry = open[i];
      if (entry.index !== null && entry.index > now) {
        open.splice(i, 1);
        entry.close();
      }
    }
  });
}

/** A dialog covers the whole screen now (a phone, with a sheet open). */
export function sheetCovers(): boolean {
  return open.length > 0 && !!phoneLayout?.matches;
}

/**
 * `use:sheet={close}` on a dialog that has class "sheet". On Android with the phone layout, Back
 * calls `close` (the WebView goes back through history before it leaves the app, so the sheet
 * puts an entry there for it to go back over).
 */
export function sheet(node: HTMLElement, close: () => void) {
  let onClose = close;
  const entry: Open = { close: () => onClose(), index: null };
  if (isAndroid && navigation && phoneLayout?.matches) {
    pushState("", {});
    entry.index = historyIndex();
  }
  open.push(entry);
  return {
    update(next: () => void) {
      onClose = next;
    },
    destroy() {
      const i = open.indexOf(entry);
      if (i < 0) return; // Back closed it: its entry is behind us already
      open.splice(i, 1);
      // closed from the page: take its entry away, so Back doesn't land on it later
      if (entry.index !== null && historyIndex() >= entry.index) history.back();
    },
  };
}
