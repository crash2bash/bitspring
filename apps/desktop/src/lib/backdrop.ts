// The glass look's backdrop: the playing album's cover, blurred down to its colours.
//
// Each cover becomes one small finished picture: blurred, muted, darkened and already laid over
// the backdrop's own colour, so it has no see-through pixel left. The page only scales it up (a
// blurred picture has no detail for the extra pixels to show) and never filters anything live.
// It is made here, pixel by pixel, because not every webview can blur a canvas (WebKit on the
// Mac and the iPhone can't): one way for all of them, and the same picture everywhere.
//
// A change of album is then two finished pictures and one opacity: the new one comes in over
// the old one, which is taken away once it is covered. Nothing else moves, nothing is repainted
// per frame, and outside a change nothing runs at all.

import type { Action } from "svelte/action";

/** `.ambient img` (glass.css) overhangs the window by this share of it on every side. */
const OVERSCAN = 0.12;
/** The blur, in CSS px of the cover as drawn. */
const BLUR = 64;
/** The small picture's longer side. */
const SIZE = 160;
/** How the cover is muted: the look's `saturate(0.6) brightness(0.72)` at 85 % over the backdrop. */
const SATURATE = 0.6;
const BRIGHTNESS = 0.72;
const OPACITY = 0.85;
/** `.ambient`'s own colour and the two cool lights of `.ambient::before` (glass.css): what shows
 *  through the cover's 15 %. Listed bottom first. Keep in step with the CSS. */
const BASE = [9, 16, 21];
const LIGHTS = [
  { x: 0.85, y: 0.9, rx: 0.55, ry: 0.5, rgb: [48, 70, 120], alpha: 0.32 },
  { x: 0.2, y: 0.12, rx: 0.5, ry: 0.45, rgb: [52, 110, 124], alpha: 0.38 },
];
/** Where each light has faded to nothing, as a share of its radius. */
const LIGHT_END = 0.72;
/** The veil over the cover: darker over a bright one, so text keeps its contrast. */
const VEIL = [6, 10, 14];
const veilFor = (luminance: number) => Math.min(0.62, 0.22 + luminance * 0.6);

/** The change of album: the new picture comes in over the old one in this many ms… */
export const FADE_MS = 640;
/** …on a sine in and out: no visible start and no visible stop. */
export const FADE_EASE = "cubic-bezier(0.37, 0, 0.63, 1)";

/** Where a pixel of the small picture lies in the window: `u = x * ax + bx` (0–1 across it). */
export interface Place {
  ax: number;
  bx: number;
  ay: number;
  by: number;
}

/** Widths of three box blurs that together make a Gaussian of `sigma`. */
function boxes(sigma: number): number[] {
  const ideal = Math.sqrt(4 * sigma * sigma + 1);
  let lower = Math.floor(ideal);
  if (lower % 2 === 0) lower--;
  lower = Math.max(1, lower);
  const m = Math.round((12 * sigma * sigma - 3 * lower * lower - 12 * lower - 9) / (-4 * lower - 4));
  return [0, 1, 2].map((i) => (i < m ? lower : lower + 2));
}

/** One box blur along rows (`step` 1) or columns (`step` w); beyond the edge there is nothing. */
function box(src: Float32Array, dst: Float32Array, w: number, h: number, width: number, rows: boolean) {
  const r = (width - 1) >> 1;
  const n = rows ? w : h;
  const lines = rows ? h : w;
  const step = rows ? 1 : w;
  const lineStep = rows ? w : 1;
  for (let l = 0; l < lines; l++) {
    const at = l * lineStep;
    let sum = 0;
    for (let i = 0; i <= r && i < n; i++) sum += src[at + i * step];
    for (let i = 0; i < n; i++) {
      dst[at + i * step] = sum / width;
      const add = i + r + 1;
      const drop = i - r;
      if (add < n) sum += src[at + add * step];
      if (drop >= 0) sum -= src[at + drop * step];
    }
  }
}

/** A Gaussian blur of one channel, in place. */
function blur(ch: Float32Array, tmp: Float32Array, w: number, h: number, sigma: number) {
  for (const width of boxes(sigma)) {
    box(ch, tmp, w, h, width, true);
    box(tmp, ch, w, h, width, false);
  }
}

const LINEAR = (() => {
  const t = new Float32Array(256);
  for (let i = 0; i < 256; i++) {
    const v = i / 255;
    t[i] = v <= 0.04045 ? v / 12.92 : ((v + 0.055) / 1.055) ** 2.4;
  }
  return t;
})();

/**
 * Turn the cover's pixels (`px`, RGBA, `w` × `h`, opaque) into the backdrop's, in place: blurred
 * by `sigma` px, muted, laid over the backdrop's colour and lights, then veiled. What comes out
 * is opaque. The blur treats the outside as empty, as a CSS filter does: the edges thin out, and
 * the backdrop shows there.
 */
export function compose(px: Uint8ClampedArray, w: number, h: number, sigma: number, place: Place): void {
  const n = w * h;
  const r = new Float32Array(n);
  const g = new Float32Array(n);
  const b = new Float32Array(n);
  const a = new Float32Array(n).fill(1);
  let luminance = 0;
  for (let i = 0, p = 0; i < n; i++, p += 4) {
    r[i] = px[p];
    g[i] = px[p + 1];
    b[i] = px[p + 2];
    luminance += 0.2126 * LINEAR[px[p]] + 0.7152 * LINEAR[px[p + 1]] + 0.0722 * LINEAR[px[p + 2]];
  }
  const veil = veilFor(luminance / n);
  const tmp = new Float32Array(n);
  for (const ch of [r, g, b, a]) blur(ch, tmp, w, h, sigma);

  const s = SATURATE;
  for (let y = 0, i = 0, p = 0; y < h; y++) {
    const v = (y + 0.5) * place.ay + place.by;
    for (let x = 0; x < w; x++, i++, p += 4) {
      const u = (x + 0.5) * place.ax + place.bx;
      // what lies under the cover here
      let ur = BASE[0];
      let ug = BASE[1];
      let ub = BASE[2];
      for (const l of LIGHTS) {
        const d = Math.hypot((u - l.x) / l.rx, (v - l.y) / l.ry) / LIGHT_END;
        if (d >= 1) continue;
        const la = l.alpha * (1 - d);
        ur += (l.rgb[0] - ur) * la;
        ug += (l.rgb[1] - ug) * la;
        ub += (l.rgb[2] - ub) * la;
      }
      // the cover: its colour where the blur left some of it, less saturated, darker
      const cover = a[i];
      const cr = r[i] / cover;
      const cg = g[i] / cover;
      const cb = b[i] / cover;
      const grey = 0.213 * cr + 0.715 * cg + 0.072 * cb;
      const mr = Math.min(255, (grey + (cr - grey) * s) * BRIGHTNESS);
      const mg = Math.min(255, (grey + (cg - grey) * s) * BRIGHTNESS);
      const mb = Math.min(255, (grey + (cb - grey) * s) * BRIGHTNESS);
      const alpha = cover * OPACITY;
      ur += (mr - ur) * alpha;
      ug += (mg - ug) * alpha;
      ub += (mb - ub) * alpha;
      // the veil over both
      px[p] = ur + (VEIL[0] - ur) * veil;
      px[p + 1] = ug + (VEIL[1] - ug) * veil;
      px[p + 2] = ub + (VEIL[2] - ub) * veil;
      px[p + 3] = 255;
    }
  }
}

/**
 * The backdrop picture for the cover `src`, in a window of `winW` × `winH` CSS px, as an image
 * that is decoded and ready to draw. Null when the cover can't be read.
 */
export async function backdropPicture(src: string, winW: number, winH: number): Promise<HTMLImageElement | null> {
  try {
    const cover = new Image();
    cover.src = src;
    await cover.decode();
    const { naturalWidth: w, naturalHeight: h } = cover;
    if (!w || !h) return null;
    const scale = SIZE / Math.max(w, h);
    const canvas = document.createElement("canvas");
    canvas.width = Math.max(1, Math.round(w * scale));
    canvas.height = Math.max(1, Math.round(h * scale));
    const ctx = canvas.getContext("2d", { willReadFrequently: true });
    if (!ctx) return null;
    ctx.imageSmoothingQuality = "high";
    ctx.drawImage(cover, 0, 0, canvas.width, canvas.height);
    const data = ctx.getImageData(0, 0, canvas.width, canvas.height);

    // `object-fit: cover` in a box that overhangs the window: the cover is drawn at `drawn` CSS
    // px per image px, centred. The blur keeps the same share of the picture at the canvas's
    // scale, and each canvas pixel knows where in the window it lands (for the lights).
    const boxW = winW * (1 + 2 * OVERSCAN);
    const boxH = winH * (1 + 2 * OVERSCAN);
    const drawn = Math.max(boxW / w, boxH / h);
    const perX = (w / canvas.width) * drawn;
    const perY = (h / canvas.height) * drawn;
    const place: Place = {
      ax: perX / winW,
      bx: ((boxW - w * drawn) / 2 - winW * OVERSCAN) / winW,
      ay: perY / winH,
      by: ((boxH - h * drawn) / 2 - winH * OVERSCAN) / winH,
    };
    compose(data.data, canvas.width, canvas.height, (BLUR / drawn) * scale, place);
    ctx.putImageData(data, 0, 0);

    const picture = new Image();
    picture.alt = "";
    picture.decoding = "sync";
    picture.src = canvas.toDataURL("image/png");
    await picture.decode();
    return picture;
  } catch {
    return null;
  }
}

const reducedMotion = () => matchMedia("(prefers-reduced-motion: reduce)").matches;

/**
 * Keeps the backdrop's picture in step with the playing cover (null: none). Use on `.ambient`.
 *
 * A new cover is made ready first, then comes in over the old picture; the old one goes when it
 * is covered, so two pictures exist only for the length of the fade. Covers that arrive while
 * one is being made or faded wait, and only the last of them is shown: skipping through albums
 * never stacks pictures. With reduced motion, or while the window can't be seen, the picture
 * changes at once.
 */
export const backdrop: Action<HTMLElement, string | null> = (node, cover) => {
  /** The cover that should show, the one that does, and its picture. */
  let wanted = cover;
  let shown: string | null = null;
  let picture: HTMLImageElement | null = null;
  let busy = false;
  let gone = false;
  /** The fade under way, and the wait for the frame before it. */
  let fading: Animation | null = null;
  let painted: (() => void) | null = null;

  const still = () => document.hidden || reducedMotion();

  /** Resolves once the page has drawn a frame with what is in it now. */
  function frame(): Promise<void> {
    return new Promise((resolve) => {
      painted = () => {
        painted = null;
        resolve();
      };
      requestAnimationFrame(() => requestAnimationFrame(() => painted?.()));
    });
  }

  async function fade(el: HTMLElement, from: number, to: number) {
    fading = el.animate([{ opacity: from }, { opacity: to }], { duration: FADE_MS, easing: FADE_EASE, fill: "both" });
    try {
      await fading.finished;
    } catch {
      // cancelled: the node is going away
    }
    el.style.opacity = String(to);
    fading?.cancel();
    fading = null;
  }

  /**
   * Put `next` (null: nothing) in place of the picture on show. False when `stale()` came true
   * before `next` was first drawn: it was never seen and is dropped.
   */
  async function change(next: HTMLImageElement | null, stale: () => boolean): Promise<boolean> {
    const old = picture;
    if (next) {
      const animate = !still();
      if (animate) {
        next.style.opacity = "0";
        next.style.willChange = "transform, opacity";
      }
      node.append(next);
      if (animate) {
        // Drawn once, unseen, before it starts to show. A window that is covered draws no
        // frames, so this can take as long as it stays covered: by then the album may be
        // another one, and that one is the one to fade to.
        await frame();
        if (stale() || gone) {
          next.remove();
          return false;
        }
        if (!still()) await fade(next, 0, 1);
        next.style.opacity = "";
        next.style.willChange = "";
      }
    } else if (old && !still()) {
      old.style.willChange = "transform, opacity";
      await fade(old, 1, 0);
    }
    picture = next;
    old?.remove();
    return true;
  }

  async function follow() {
    if (busy) return;
    busy = true;
    try {
      while (!gone && wanted !== shown) {
        const target = wanted;
        const superseded = () => wanted !== target;
        const next = target ? await backdropPicture(target, innerWidth, innerHeight) : null;
        if (gone) return;
        // another album since: this picture was never shown, go straight to the latest
        if (superseded()) continue;
        if (await change(next, superseded)) shown = target;
      }
    } finally {
      busy = false;
    }
  }

  /** The window is no longer seen: nothing to animate for, so be done at once. */
  function onVisibility() {
    if (!document.hidden) return;
    painted?.();
    fading?.finish();
  }
  document.addEventListener("visibilitychange", onVisibility);

  void follow();
  return {
    update(next) {
      wanted = next;
      void follow();
    },
    destroy() {
      gone = true;
      document.removeEventListener("visibilitychange", onVisibility);
      painted?.();
      fading?.cancel();
    },
  };
};
