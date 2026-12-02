// Swipe a track row sideways on a touch screen, the way iOS lists do: right for one action (the
// heart), left for the other (a playlist, or taking a track out).
//
// - A short swipe leaves the row open on a button for the action: tap it to act; a tap anywhere
//   else, a scroll, or opening another row closes it.
// - A long swipe (past half the row) acts on its own when let go: the button stretches over the
//   gap and the phone ticks once as it gets there.
// Vertical scrolling stays the browser's: the row says `touch-action: pan-y`, and a gesture that
// starts more up-and-down than sideways is left alone.
//
// The button is an element of its own laid over the gap the row's cells leave (swipe.css): drawn
// in the row itself, a table re-laid its columns out while a row was swiped. The cells move with
// `--swipe-dx`, so a table row and a list item swipe alike.

import type { Action } from "svelte/action";

export interface SwipeSide {
  /** What the button says, in the UI language ("Add to favourites"). */
  label: string;
  /** "on" porcelain (the heart), "plain" slate (a playlist), "danger" red (take out). */
  tone?: "on" | "plain" | "danger";
  icon: "heart" | "heart-off" | "playlist" | "remove";
  run: () => void;
}

export interface SwipeOptions {
  /** Swiped to the right (the button opens at the left edge). */
  right?: SwipeSide | null;
  /** Swiped to the left. */
  left?: SwipeSide | null;
}

/** How wide an open row's button is, in CSS pixels (swipe.css draws its content as wide). */
const OPEN = 92;
/** A move shorter than this decides nothing yet. */
const SLOP = 10;
/** The share of the row's width past which letting go acts at once. */
const FULL = 0.5;
const SETTLE_MS = 220;

const reduceMotion = () => typeof matchMedia !== "undefined" && matchMedia("(prefers-reduced-motion: reduce)").matches;

/** The row open on its button now, if any: only one at a time. */
let openRow: { close: () => void } | null = null;

export const swipe: Action<HTMLElement, SwipeOptions> = (node, initial) => {
  let opts = initial;
  let id: number | null = null;
  let x0 = 0;
  let y0 = 0;
  /** Where the row stood when the finger came down (0, or ±OPEN when it was open). */
  let base = 0;
  let dx = 0;
  /** null: not decided; true: a sideways swipe; false: a scroll (left to the browser). */
  let sideways: boolean | null = null;
  /** Past FULL: letting go acts. */
  let full = false;
  let strip: HTMLButtonElement | null = null;
  let label: HTMLElement | null = null;
  /** The side the gap is on (kept while the row settles back to 0, so it closes where it opened). */
  let at: 1 | -1 = 1;
  const me = { close: () => settle(0) };

  node.classList.add("swipe-row");

  const side = (d: number) => (d > 0 ? opts.right : d < 0 ? opts.left : null);

  function paint() {
    const s = side(dx);
    node.style.setProperty("--swipe-dx", `${dx}px`);
    if (!s && !strip) return;
    if (!strip) {
      strip = document.createElement("button");
      strip.className = "swipe-strip";
      strip.type = "button";
      const cap = document.createElement("span");
      cap.className = "cap";
      cap.append(document.createElement("i"), (label = document.createElement("span")));
      strip.append(cap);
      strip.addEventListener("click", (e) => {
        e.stopPropagation();
        const act = side(dx);
        settle(0);
        act?.run();
      });
      document.body.append(strip);
    }
    if (dx !== 0) at = dx > 0 ? 1 : -1;
    const r = node.getBoundingClientRect();
    const w = Math.abs(dx);
    strip.style.top = `${r.top}px`;
    strip.style.height = `${r.height}px`;
    strip.style.left = `${at > 0 ? r.left : r.right - w}px`;
    strip.style.width = `${w}px`;
    strip.style.setProperty("--swipe-show", `${Math.min(1, Math.max(0, (w - 24) / 40))}`);
    strip.classList.toggle("low", r.height < 50);
    if (s) {
      strip.dataset.side = dx > 0 ? "right" : "left";
      strip.dataset.icon = s.icon;
      strip.dataset.tone = s.tone ?? "plain";
      label!.textContent = s.label;
    }
    strip.classList.toggle("full", full);
  }

  function dropStrip() {
    strip?.remove();
    strip = label = null;
  }

  /** Moves the row to `to` (0 closed, ±OPEN open), animated unless motion is reduced. */
  function settle(to: number) {
    sideways = null;
    id = null;
    full = false;
    if (to !== 0) {
      if (openRow && openRow !== me) openRow.close();
      openRow = me;
      listenForOutside(true);
    } else {
      if (openRow === me) openRow = null;
      listenForOutside(false);
    }
    const done = () => {
      node.classList.remove("swipe-settling");
      strip?.classList.remove("settling");
      if (to === 0) {
        node.classList.remove("swipe-active");
        node.style.removeProperty("--swipe-dx");
        dropStrip();
      }
    };
    dx = to;
    if (reduceMotion()) {
      paint();
      return done();
    }
    node.classList.add("swipe-settling");
    strip?.classList.add("settling");
    paint();
    setTimeout(done, SETTLE_MS);
  }

  // An open row closes at the next touch outside its button, or when the list scrolls.
  function outside(e: Event) {
    if (strip && e.target instanceof Node && strip.contains(e.target)) return;
    if (e.type === "pointerdown" && e.target instanceof Node && node.contains(e.target)) return; // this row: down() decides
    settle(0);
  }
  function listenForOutside(on: boolean) {
    if (on) {
      addEventListener("pointerdown", outside, { capture: true });
      addEventListener("scroll", outside, { capture: true });
    } else {
      removeEventListener("pointerdown", outside, { capture: true });
      removeEventListener("scroll", outside, { capture: true });
    }
  }

  function swallowNextClick() {
    node.addEventListener("click", swallow, { capture: true, once: true });
    setTimeout(() => node.removeEventListener("click", swallow, { capture: true }), 400);
  }

  function down(e: PointerEvent) {
    if (e.pointerType !== "touch" || id !== null || (!opts.left && !opts.right)) return;
    id = e.pointerId;
    x0 = e.clientX;
    y0 = e.clientY;
    base = dx;
    sideways = null;
  }

  function move(e: PointerEvent) {
    if (e.pointerId !== id) return;
    const mx = e.clientX - x0;
    const my = e.clientY - y0;
    if (sideways === null) {
      if (Math.abs(mx) < SLOP && Math.abs(my) < SLOP) return;
      sideways = Math.abs(mx) > Math.abs(my) * 1.4 && !!side(base + mx);
      if (!sideways) return;
      // (Keeps the moves coming if the finger slides off the row; a pointer the browser has
      // already let go of can't be captured, and the swipe works without.)
      try {
        node.setPointerCapture(e.pointerId);
      } catch {}
      node.classList.add("swipe-active");
    }
    if (!sideways) return;
    const width = node.getBoundingClientRect().width;
    const raw = side(base + mx) ? base + mx : 0;
    dx = Math.sign(raw) * Math.min(Math.abs(raw), width * 0.85);
    const nowFull = Math.abs(dx) >= width * FULL;
    if (nowFull && !full && "vibrate" in navigator) navigator.vibrate?.(8);
    full = nowFull;
    paint();
  }

  function up(e: PointerEvent) {
    if (e.pointerId !== id) return;
    if (!sideways) {
      id = null;
      sideways = null;
      // A plain tap on an open row closes it instead of playing the track.
      if (base !== 0) {
        swallowNextClick();
        settle(0);
      }
      return;
    }
    // The tap that ends a swipe is not a tap on the row (it would play the track).
    swallowNextClick();
    const s = side(dx);
    if (full && s) {
      settle(0);
      s.run();
    } else settle(Math.abs(dx) > OPEN * 0.6 ? Math.sign(dx) * OPEN : 0);
  }

  function cancel(e: PointerEvent) {
    if (e.pointerId === id) settle(base);
  }

  function swallow(e: Event) {
    e.stopPropagation();
    e.preventDefault();
  }

  node.addEventListener("pointerdown", down);
  node.addEventListener("pointermove", move);
  node.addEventListener("pointerup", up);
  node.addEventListener("pointercancel", cancel);

  return {
    update(next) {
      opts = next;
    },
    destroy() {
      node.removeEventListener("pointerdown", down);
      node.removeEventListener("pointermove", move);
      node.removeEventListener("pointerup", up);
      node.removeEventListener("pointercancel", cancel);
      listenForOutside(false);
      if (openRow === me) openRow = null;
      node.classList.remove("swipe-row", "swipe-active", "swipe-settling");
      dropStrip();
    },
  };
};
