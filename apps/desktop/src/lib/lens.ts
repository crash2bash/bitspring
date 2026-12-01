// The phone tab bar's selection: one lens under the chosen tab's icon and name, in the manner of
// iOS's Liquid Glass tab bar. It flows to a new tab on a spring (the edge in front moves first,
// the one behind follows, so it stretches like a drop on the way); held under the finger it
// swells about its own centre, and springs back when let go.
//
// Only transforms move, all as Web Animations, which the compositor plays by itself: a new
// screen being built at the same moment can't make it stutter, and nothing is laid out or
// repainted (the bar's blur underneath included).
//
// A scaled rounded box turns its round ends into ellipses as it stretches, so the lens is three
// opaque pieces: two round ends that only slide, and a middle that slides and stretches, a pixel
// into each end. The whole lens is made see-through at once (opacity on the group), so where
// the pieces overlap nothing doubles up, and no seam shows mid-move. The ends stay
// true circles at every frame. The radius comes from CSS (--lens-r; a capsule in the glass look,
// a rounded box in the classic one), and so does room above and below (--lens-inset).
//
//   <nav use:lens={screen}> … <button class:sel={…}> … </nav>

import { FRAME, LEAD, MAX_MS, TRAIL, reducedMotion, spring } from "./liquid";

type Span = { l: number; r: number };

/** How much the lens swells under a finger. */
const PRESS = 1.08;

export function lens(node: HTMLElement, _key: unknown) {
  const box = document.createElement("span");
  box.className = "lens";
  box.setAttribute("aria-hidden", "true");
  const [left, mid, right] = ["lens-l", "lens-m", "lens-r"].map((c) => {
    const i = document.createElement("i");
    i.className = c;
    box.appendChild(i);
    return i;
  });
  node.classList.add("has-lens");
  node.prepend(box);

  let at: Span | null = null;
  let radius = 0;
  let frames: Span[] = [];
  let anims: Animation[] = [];

  function selected() {
    return node.querySelector<HTMLElement>(".sel, [aria-current='page']");
  }

  /** The chosen tab's box in the bar's own pixels; also sizes the lens to its height. */
  function measure(): Span | null {
    const sel = selected();
    if (!sel || sel.offsetParent === null || node.offsetWidth === 0) return null;
    const css = getComputedStyle(box);
    // (--lens-inset: room above and below inside the tab, for a bar that is flat to its edges)
    const inset = parseFloat(css.getPropertyValue("--lens-inset")) || 0;
    const h = sel.offsetHeight - inset * 2;
    box.style.top = `${sel.offsetTop + inset}px`;
    box.style.height = `${h}px`;
    const wanted = parseFloat(css.getPropertyValue("--lens-r")) || 0;
    radius = Math.min(wanted, h / 2, sel.offsetWidth / 2);
    for (const end of [left, right]) end.style.width = `${radius}px`;
    return { l: sel.offsetLeft, r: sel.offsetLeft + sel.offsetWidth };
  }

  /** The three pieces' transforms for a lens spanning `s`. */
  function pose(s: Span) {
    const w = Math.max(s.r - s.l, radius * 2);
    return {
      left: `translateX(${s.l}px)`,
      // a pixel into each end: the pieces are opaque and the lens is see-through as a whole
      // (CSS: opacity on .lens), so the overlap doesn't show, and no seam opens between them
      mid: `translateX(${s.l + radius - 1}px) scaleX(${Math.max(w - radius * 2 + 2, 0.001)})`,
      right: `translateX(${s.l + w - radius}px)`,
    };
  }

  function rest(s: Span) {
    const p = pose(s);
    left.style.transform = p.left;
    mid.style.transform = p.mid;
    right.style.transform = p.right;
    at = s;
  }

  /** Where the lens shows right now: part way through a move, or at rest. */
  function shown(): Span | null {
    const a = anims[0];
    if (a && a.playState === "running" && frames.length) {
      const i = Math.min(frames.length - 1, Math.max(0, Math.round(Number(a.currentTime ?? 0) / FRAME)));
      return frames[i];
    }
    return at;
  }

  function stop() {
    for (const a of anims) a.cancel();
    anims = [];
  }

  function place(animate: boolean) {
    const from = shown();
    const to = measure();
    if (!to) {
      box.style.visibility = "hidden";
      stop();
      at = null;
      return;
    }
    box.style.visibility = "";
    if (at && Math.abs(at.l - to.l) < 0.5 && Math.abs(at.r - to.r) < 0.5) return;
    stop();
    rest(to);
    if (!animate || !from || reducedMotion()) return;

    // Each edge on its own spring: the one in front leads, the one behind trails.
    const rightward = to.l > from.l;
    frames = [];
    for (let t = 0; t <= MAX_MS; t += FRAME) {
      const l = spring(from.l, to.l, t, rightward ? TRAIL : LEAD);
      const r = spring(from.r, to.r, t, rightward ? LEAD : TRAIL);
      frames.push({ l, r: Math.max(r, l + radius * 2) });
      if (t > TRAIL.delay + 120 && Math.abs(l - to.l) < 0.3 && Math.abs(r - to.r) < 0.3) break;
    }
    frames.push(to);
    const duration = (frames.length - 1) * FRAME;
    const poses = frames.map(pose);
    const timing = { duration, easing: "linear" };
    anims = [
      left.animate(poses.map((p) => ({ transform: p.left })), timing),
      mid.animate(poses.map((p) => ({ transform: p.mid })), timing),
      right.animate(poses.map((p) => ({ transform: p.right })), timing),
    ];
    anims[0].onfinish = () => (anims = []);
  }

  // Swell under a finger on the chosen tab; spring back when it lifts (CSS does the springs:
  // see .lens in the page's styles).
  function centre() {
    if (at) box.style.transformOrigin = `${(at.l + at.r) / 2}px 50%`;
  }
  const down = (e: PointerEvent) => {
    const sel = selected();
    if (!sel || !(e.target instanceof Node) || !sel.contains(e.target) || reducedMotion()) return;
    centre();
    box.classList.add("pressed");
    box.style.transform = `scale(${PRESS})`;
  };
  const up = () => {
    if (!box.classList.contains("pressed")) return;
    box.classList.remove("pressed");
    box.style.transform = "";
  };
  node.addEventListener("pointerdown", down);
  addEventListener("pointerup", up);
  addEventListener("pointercancel", up);

  let queued = 0;
  const later = (animate: boolean) => {
    cancelAnimationFrame(queued);
    queued = requestAnimationFrame(() => {
      place(animate);
      centre();
    });
  };
  later(false);
  // the chosen tab's own animation (the page's CSS) plays on a choice, not on the first screen
  const live = setTimeout(() => node.classList.add("live"), 400);
  const ro = new ResizeObserver(() => place(at !== null));
  ro.observe(node);
  const mo = new MutationObserver((records) => {
    if (records.some((r) => !box.contains(r.target) && r.target !== node)) later(true);
  });
  mo.observe(node, { subtree: true, attributes: true, attributeFilter: ["class", "aria-current"] });
  document.fonts?.ready.then(() => place(false));

  return {
    update() {
      later(true);
    },
    destroy() {
      clearTimeout(live);
      node.classList.remove("live");
      cancelAnimationFrame(queued);
      mo.disconnect();
      ro.disconnect();
      stop();
      node.removeEventListener("pointerdown", down);
      removeEventListener("pointerup", up);
      removeEventListener("pointercancel", up);
      box.remove();
      node.classList.remove("has-lens");
    },
  };
}
