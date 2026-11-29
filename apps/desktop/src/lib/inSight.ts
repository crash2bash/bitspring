// Long lists are drawn through a window: of the thousands of rows of a large library only
// those on screen, and a few more on either side, are in the page. Each row drawn costs the
// webview memory whether it is in sight or not (measured: some 200 KB a track row, so 30,000
// tracks took 5.9 GB; some 50 KB an album tile), and it stayed taken while the player sat
// idle. What the track list, the album grid and the play queue share of this is here.

/** The rows to draw, from `from` up to (not including) `to`, of a list whose first row
 *  starts `top` pixels below the top of the window and whose rows are `pitch` pixels apart:
 *  the rows on screen and `margin` more on either side, in whole `step`s (so the window moves
 *  now and then, not with every pixel scrolled). The window's whole height stands in for the
 *  box that scrolls: it is never smaller. */
export function rowsInSight(top: number, pitch: number, margin: number, step: number): { from: number; to: number } {
  const first = Math.floor(-top / pitch);
  const last = Math.ceil((window.innerHeight - top) / pitch);
  const from = Math.max(0, Math.floor((first - margin) / step) * step);
  return { from, to: Math.max(from + step, Math.ceil((last + margin) / step) * step) };
}

/** How far apart the `rows` drawn are, one after another down the page: their height as
 *  drawn (it differs between a desktop and a phone, and with the font). 0 when there are
 *  none, or they are hidden. */
export function pitchOf(rows: ArrayLike<Element>): number {
  if (!rows.length) return 0;
  return (rows[rows.length - 1].getBoundingClientRect().bottom - rows[0].getBoundingClientRect().top) / rows.length;
}

/** `run`, but once a frame at most however often it is asked for. */
export function framed(run: () => void): { (): void; cancel(): void } {
  let frame = 0;
  const soon = () => {
    frame ||= requestAnimationFrame(() => {
      frame = 0;
      run();
    });
  };
  soon.cancel = () => {
    cancelAnimationFrame(frame);
    frame = 0;
  };
  return soon;
}

/** Call `run` whenever anything on the page scrolls or the window changes size. Returns what
 *  stops it. */
export function onScrollOrResize(run: () => void): () => void {
  // Scrolling doesn't bubble: caught on its way down, whichever box it is that scrolls.
  window.addEventListener("scroll", run, { capture: true, passive: true });
  window.addEventListener("resize", run);
  return () => {
    window.removeEventListener("scroll", run, { capture: true });
    window.removeEventListener("resize", run);
  };
}
