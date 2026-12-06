// `use:hold={(x, y) => …}`: what a right-click does with a mouse (or the keyboard's menu key), a
// long press does on a touch screen (the playing cover's menu, a folder's actions). The click
// that ends a long press is swallowed: the finger held for the menu, not for what a tap does.

/** How long a finger rests before it counts as a long press, and how far it may wander. */
const HOLD_MS = 500;
const SLOP = 10;
/** How soon after the finger lifts the click it makes comes. */
const CLICK_AFTER_MS = 600;

export function hold(node: HTMLElement, onhold: (x: number, y: number) => void) {
  let run = onhold;
  let timer: ReturnType<typeof setTimeout> | undefined;
  let start = { x: 0, y: 0 };
  /** A finger (or pen) is down on it now. */
  let pressing = false;
  /** That press has opened the menu already (the timer and the browser's own long-press
   *  contextmenu can both come): the rest of it is ignored, and its click swallowed. */
  let held = false;
  /** Until when a click is the one the long press ends with. */
  let swallowUntil = 0;

  const cancel = () => clearTimeout(timer);
  const longPress = (x: number, y: number) => {
    if (held) return;
    held = true;
    cancel();
    run(x, y);
  };

  function down(e: PointerEvent) {
    held = false;
    swallowUntil = 0;
    if (e.pointerType === "mouse") return;
    pressing = true;
    start = { x: e.clientX, y: e.clientY };
    cancel();
    timer = setTimeout(() => longPress(start.x, start.y), HOLD_MS);
  }
  function move(e: PointerEvent) {
    if (pressing && Math.hypot(e.clientX - start.x, e.clientY - start.y) > SLOP) cancel();
  }
  function up() {
    cancel();
    if (pressing && held) swallowUntil = performance.now() + CLICK_AFTER_MS;
    pressing = false;
  }
  function menu(e: MouseEvent) {
    e.preventDefault();
    // A finger held down: the long press (once).
    if (pressing) return longPress(start.x, start.y);
    // A mouse's right button, or the keyboard's menu key (no pointer: under the element itself).
    if (e.clientX === 0 && e.clientY === 0) {
      const r = node.getBoundingClientRect();
      run(r.left, r.bottom);
    } else run(e.clientX, e.clientY);
  }
  function click(e: MouseEvent) {
    // (Only a pointer's click: Enter or Space on a focused button is always theirs.)
    if (e.detail === 0 || performance.now() > swallowUntil) return;
    e.preventDefault();
    e.stopImmediatePropagation();
    swallowUntil = 0;
  }

  node.addEventListener("pointerdown", down);
  node.addEventListener("pointermove", move);
  node.addEventListener("pointerup", up);
  node.addEventListener("pointercancel", up);
  node.addEventListener("pointerleave", up);
  node.addEventListener("contextmenu", menu);
  node.addEventListener("click", click, true);
  return {
    update(next: (x: number, y: number) => void) {
      run = next;
    },
    destroy() {
      cancel();
      node.removeEventListener("pointerdown", down);
      node.removeEventListener("pointermove", move);
      node.removeEventListener("pointerup", up);
      node.removeEventListener("pointercancel", up);
      node.removeEventListener("pointerleave", up);
      node.removeEventListener("contextmenu", menu);
      node.removeEventListener("click", click, true);
    },
  };
}
