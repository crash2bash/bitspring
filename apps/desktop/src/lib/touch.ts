// What a touch screen needs on top of the pointer UI, found by hand on an Android phone:
//
// - A slider or the EQ curve near a side of the screen: a drag that starts there was taken for
//   Android's Back gesture (the seek bar's knob at 0:00 sits inside that strip) and the app went
//   to the background. MainActivity excludes the places this reports from the gesture.
// - The keyboard's Search key ran the search but left the keyboard over the results.
// - A tapped button kept the focus, so a headset or Back key (the WebView then thinks a keyboard
//   is in use) drew the keyboard focus ring around it.

import { inTauri, isAndroid } from "./api";

/** What the Android app's MainActivity offers the page (also read by safeArea.ts). */
interface AndroidBridge {
  excludeGestures?(json: string): void;
}

/** How far in from each side Android's Back gesture reaches (it is 20–40 dp by its setting). */
const EDGE = 48;
/** What a drag may start on: sliders and the EQ curve. */
const DRAGGABLE = 'input[type="range"], .curve';

function guardEdges(bridge: AndroidBridge): () => void {
  let sent = "";
  let queued = false;
  const send = () => {
    queued = false;
    const rects: number[][] = [];
    for (const el of document.querySelectorAll<HTMLElement>(DRAGGABLE)) {
      const r = el.getBoundingClientRect();
      if (r.width === 0 || r.bottom <= 0 || r.top >= innerHeight) continue;
      if (r.left > EDGE && r.right < innerWidth - EDGE) continue;
      rects.push([r.left, Math.max(0, r.top), r.right, Math.min(innerHeight, r.bottom)].map(Math.round));
    }
    const json = JSON.stringify(rects);
    if (json === sent) return;
    sent = json;
    bridge.excludeGestures?.(json);
  };
  const later = () => {
    if (queued) return;
    queued = true;
    requestAnimationFrame(send);
  };
  // the page changes screens, opens sheets and scrolls lists: look again after each of those
  const watch = new MutationObserver(later);
  watch.observe(document.body, { childList: true, subtree: true });
  addEventListener("resize", later);
  addEventListener("scroll", later, true);
  addEventListener("bitspring-insets", later);
  later();
  return () => {
    watch.disconnect();
    removeEventListener("resize", later);
    removeEventListener("scroll", later, true);
    removeEventListener("bitspring-insets", later);
  };
}

/** The Search (Enter) key ran the search: put the keyboard away so the results show. */
function onKey(e: KeyboardEvent) {
  const el = e.target;
  if (e.key !== "Enter" || !(el instanceof HTMLInputElement) || el.type !== "search") return;
  // after the form, if any, has taken the Enter
  setTimeout(() => el.blur());
}

/** A finger's tap leaves no focus on a button (fields keep theirs: they need the keyboard). On
 *  click, not pointerup: Android's WebView focuses the button only after the touch has ended. */
function onClick(e: MouseEvent) {
  if ((e as PointerEvent).pointerType !== "touch") return;
  const tapped = (e.target as Element | null)?.closest?.("button, [role='tab'], [role='switch'], a");
  if (!tapped) return;
  setTimeout(() => {
    if (document.activeElement === tapped) (tapped as HTMLElement).blur();
  });
}

/** Start the touch helpers; returns a function that stops them. */
export function trackTouch(): () => void {
  addEventListener("keydown", onKey, true);
  addEventListener("click", onClick, true);
  const bridge = (window as unknown as { BitSpringInsets?: AndroidBridge }).BitSpringInsets;
  const stopEdges = isAndroid && inTauri && bridge?.excludeGestures ? guardEdges(bridge) : () => {};
  return () => {
    removeEventListener("keydown", onKey, true);
    removeEventListener("click", onClick, true);
    stopEdges();
  };
}
