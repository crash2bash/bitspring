<script lang="ts">
  // A small menu where it was asked for: a right-click (a long press on a touch screen) on the
  // playing cover or a folder, or a folder's "…" button. It hangs at that point, kept inside the
  // window, and goes on a click elsewhere, Escape, scrolling, or Back on Android. The look is the
  // other menus' (Export, the EQ's): the glass look frosts any [role=menu].
  import { onMount, tick, type Snippet } from "svelte";
  import { backCloses, phoneLayout } from "./sheet";

  let {
    at,
    above = false,
    label,
    onclose,
    children,
  }: {
    /** Where it was asked for (window coordinates): its top corner goes there. */
    at: { x: number; y: number };
    /** It stands on that point instead, where it fits: over the key that opened it. */
    above?: boolean;
    /** What the menu is, for a screen reader. */
    label: string;
    onclose: () => void;
    /** The items: buttons with role="menuitem" (and anything said above them). */
    children: Snippet;
  } = $props();

  let el = $state<HTMLElement>();
  let pos = $state({ left: 0, top: 0, shown: false });

  /** Out of the page's own boxes, onto the body: a frosted bar (the glass look's mini player)
   *  would otherwise become what "fixed" is measured from. */
  function portal(node: HTMLElement) {
    document.body.appendChild(node);
    return { destroy: () => node.remove() };
  }

  /** Where it fits: below the point, above it where the window ends first, else as low as it
   *  goes; inside the window from side to side. Asked again whenever its size changes ("Don't
   *  show this folder" swaps a taller question in). */
  function place() {
    if (!el) return;
    // (Its own size, not the drawn one: the glass look grows it in from smaller.)
    const [w, h] = [el.offsetWidth, el.offsetHeight];
    const m = 8;
    const left = Math.max(m, Math.min(at.x, innerWidth - w - m));
    const fitsAbove = at.y - h >= m;
    const top = above && fitsAbove ? at.y - h : at.y + h + m <= innerHeight ? at.y : fitsAbove ? at.y - h : Math.max(m, innerHeight - h - m);
    if (left !== pos.left || top !== pos.top || !pos.shown) pos = { left, top, shown: true };
  }

  onMount(() => {
    if (!el) return;
    place();
    const sized = new ResizeObserver(place);
    sized.observe(el);
    // (Once it is drawn where it goes: a hidden element takes no focus.) The keys then move in it.
    tick().then(() => (el?.querySelector<HTMLElement>('[role="menuitem"]:not(:disabled)') ?? el)?.focus({ preventScroll: true }));
    // (Anything scrolled under it would leave it hanging over something else.)
    const scrolled = (e: Event) => {
      if (!(e.target instanceof Node) || !el?.contains(e.target)) onclose();
    };
    addEventListener("scroll", scrolled, true);
    const release = phoneLayout?.matches ? backCloses(() => onclose()) : () => {};
    return () => {
      sized.disconnect();
      removeEventListener("scroll", scrolled, true);
      release();
    };
  });

  function outside(e: PointerEvent) {
    if (el && !e.composedPath().includes(el)) onclose();
  }

  function onKey(e: KeyboardEvent) {
    // The keys are the menu's while it has the focus: Space and Enter press the item (the
    // button's own way), and none of them reaches the page's shortcuts (Space pausing, the
    // arrows seeking).
    e.stopPropagation();
    if (e.key === "Escape") {
      e.preventDefault();
      onclose();
      return;
    }
    if (e.key !== "ArrowDown" && e.key !== "ArrowUp") return;
    e.preventDefault();
    const items = [...(el?.querySelectorAll<HTMLElement>('[role="menuitem"]:not(:disabled)') ?? [])];
    if (!items.length) return;
    const i = items.indexOf(document.activeElement as HTMLElement);
    const next = e.key === "ArrowDown" ? (i + 1) % items.length : (i <= 0 ? items.length : i) - 1;
    items[next].focus();
  }
</script>

<svelte:window onpointerdowncapture={outside} onresize={onclose} onblur={onclose} />

<!-- svelte-ignore a11y_no_noninteractive_tabindex -->
<div
  class="pop"
  role="menu"
  aria-label={label}
  tabindex="-1"
  bind:this={el}
  use:portal
  style:left="{pos.left}px"
  style:top="{pos.top}px"
  style:visibility={pos.shown ? "visible" : "hidden"}
  onkeydown={onKey}
  oncontextmenu={(e) => e.preventDefault()}
>
  {@render children()}
</div>

<style>
  .pop {
    position: fixed;
    z-index: 150;
    min-width: 220px;
    max-width: min(340px, calc(100vw - 16px));
    max-height: calc(100vh - 16px);
    overflow-y: auto;
    background: var(--slate-700);
    border: 1px solid var(--slate-500);
    border-radius: var(--r-lg);
    padding: 6px;
    box-shadow: 0 18px 40px rgba(5, 12, 15, 0.55);
    font-size: var(--t-sm);
    text-align: start;
    outline: none;
    -webkit-touch-callout: none;
  }
  .pop :global([role="menuitem"]) {
    display: flex;
    align-items: center;
    gap: 10px;
    width: 100%;
    text-align: start;
    padding: 8px 10px;
    border-radius: var(--r-md);
    font-size: var(--t-sm);
    color: var(--porcelain);
  }
  .pop :global([role="menuitem"]:hover),
  .pop :global([role="menuitem"]:focus-visible) {
    background: var(--slate-600);
    outline: none;
  }
  .pop :global([role="menuitem"]:disabled) {
    color: var(--mist-dim);
    background: none;
  }
  .pop :global([role="menuitem"].warn) {
    color: var(--alarm);
  }
  /* a finger's size on a phone */
  @media (max-width: 700px), (max-height: 500px) {
    .pop :global([role="menuitem"]) {
      min-height: 44px;
      font-size: var(--t-md);
    }
  }
</style>
