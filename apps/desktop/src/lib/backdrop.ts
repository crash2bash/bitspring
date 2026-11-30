// The glass look's backdrop, blurred once.
//
// It used to be the cover itself under `filter: blur(64px)`: the page then ran that blur over the
// whole screen on every repaint behind it (the level meters repaint 25 times a second), and on a
// new track two such layers cross-faded for 900 ms. A phone's GPU shows that as stutter. Here the
// cover is blurred once into a small image, which the page only scales up: a blurred picture has
// no detail left for the extra pixels to show.

/** The blur the CSS used, in CSS px of the cover as drawn. */
const BLUR = 64;
/** The small image's longer side. */
const SIZE = 160;

/** Can this browser blur a canvas? (Safari before 18 can't: it keeps the CSS filter.) */
const canBlur = (() => {
  if (typeof document === "undefined") return false;
  const ctx = document.createElement("canvas").getContext("2d");
  return !!ctx && "filter" in ctx;
})();

/**
 * A data URL of `src` blurred, desaturated and darkened as `.ambient img` used to be, for a box
 * of `boxW` × `boxH` CSS px that it covers (object-fit: cover). Null when the browser can't
 * blur a canvas or the image doesn't load: the caller then shows `src` with the CSS filter.
 */
export async function blurredCover(src: string, boxW: number, boxH: number): Promise<string | null> {
  if (!canBlur) return null;
  try {
    const img = new Image();
    img.src = src;
    await img.decode();
    const { naturalWidth: w, naturalHeight: h } = img;
    if (!w || !h) return null;
    const scale = SIZE / Math.max(w, h);
    const canvas = document.createElement("canvas");
    canvas.width = Math.max(1, Math.round(w * scale));
    canvas.height = Math.max(1, Math.round(h * scale));
    const ctx = canvas.getContext("2d");
    if (!ctx) return null;
    // object-fit: cover draws the image at this many CSS px per image px; the blur keeps the
    // same share of the picture at the canvas's scale.
    const drawn = Math.max(boxW / w, boxH / h);
    const radius = (BLUR / drawn) * scale;
    ctx.imageSmoothingQuality = "high";
    ctx.filter = `blur(${radius.toFixed(2)}px) saturate(0.6) brightness(0.72)`;
    ctx.drawImage(img, 0, 0, canvas.width, canvas.height);
    return canvas.toDataURL("image/png");
  } catch {
    return null;
  }
}
