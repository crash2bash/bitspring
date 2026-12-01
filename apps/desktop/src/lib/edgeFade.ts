// `use:edgeFade` on a row that scrolls sideways (the library's sections on a phone, in languages
// whose names don't fit): the side with more to see fades out, so the row reads as scrollable
// instead of cut off. Sets data-more="start" / "end" / "both"; the component's CSS draws the fade.

export function edgeFade(node: HTMLElement) {
  const update = () => {
    const max = node.scrollWidth - node.clientWidth;
    // right-to-left rows count scrollLeft from 0 down to −max
    const at = Math.abs(node.scrollLeft);
    const start = max > 1 && at > 1;
    const end = max > 1 && at < max - 1;
    const more = start && end ? "both" : start ? "start" : end ? "end" : "";
    if (more) node.dataset.more = more;
    else delete node.dataset.more;
  };
  const size = new ResizeObserver(update);
  size.observe(node);
  node.addEventListener("scroll", update, { passive: true });
  update();
  return {
    destroy() {
      size.disconnect();
      node.removeEventListener("scroll", update);
    },
  };
}
