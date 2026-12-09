// `use:seen={run}`: `run` once, when the element first comes near the screen (in the box that
// scrolls it, or the window). For pictures fetched one at a time through a command (a network
// folder's covers): only the rows in sight ask for theirs.

/** How far outside the screen a row already counts as seen: it has its picture as it scrolls in. */
const AHEAD = "200px 0px";

const waiting = new WeakMap<Element, () => void>();
let observer: IntersectionObserver | null = null;

function watcher(): IntersectionObserver {
  observer ??= new IntersectionObserver(
    (entries) => {
      for (const e of entries) {
        if (!e.isIntersecting) continue;
        const run = waiting.get(e.target);
        waiting.delete(e.target);
        observer!.unobserve(e.target);
        run?.();
      }
    },
    { rootMargin: AHEAD },
  );
  return observer;
}

export function seen(node: Element, run: (() => void) | null | undefined) {
  if (typeof IntersectionObserver === "undefined") {
    run?.();
    return {};
  }
  if (run) {
    waiting.set(node, run);
    watcher().observe(node);
  }
  return {
    update(next: (() => void) | null | undefined) {
      if (!next) {
        if (waiting.delete(node)) observer?.unobserve(node);
      } else if (waiting.has(node)) {
        waiting.set(node, next);
      }
    },
    destroy() {
      if (waiting.delete(node)) observer?.unobserve(node);
    },
  };
}
