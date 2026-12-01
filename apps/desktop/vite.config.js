import { defineConfig } from "vite";
import { sveltekit } from "@sveltejs/kit/vite";
// @ts-expect-error type error without @types/node package
import process from "node:process";
const host = process.env.TAURI_DEV_HOST;

/** Touch screens keep :hover on whatever was tapped last (Android's WebView, iOS too), so a
 *  tapped button stays lit as if a pointer rested on it. Every :hover rule goes inside
 *  @media (hover: hover): unchanged with a mouse or trackpad, gone on a touch screen. */
const hoverOnlyWithPointer = {
  postcssPlugin: "hover-only-with-pointer",
  /** @param {import("postcss").Rule} rule @param {{ AtRule: typeof import("postcss").AtRule }} helpers */
  Rule(rule, { AtRule }) {
    if (!rule.selector.includes(":hover")) return;
    // already only for pointers, or a keyframe step
    for (let p = /** @type {any} */ (rule.parent); p; p = p.parent) {
      if (p.type === "atrule" && p.name === "media" && /hover:\s*hover/.test(p.params)) return;
      if (p.type === "atrule" && /keyframes$/.test(p.name)) return;
    }
    const hovering = rule.selectors.filter((s) => s.includes(":hover"));
    const rest = rule.selectors.filter((s) => !s.includes(":hover"));
    const media = new AtRule({ name: "media", params: "(hover: hover)" });
    media.append(rule.clone({ selectors: hovering }));
    rule.after(media);
    if (rest.length) rule.selectors = rest;
    else rule.remove();
  },
};

// https://vite.dev/config/
export default defineConfig(() => ({
  plugins: [sveltekit()],
  css: { postcss: { plugins: [hoverOnlyWithPointer] } },

  // Vite options tailored for Tauri development and only applied in `tauri dev` or `tauri build`
  //
  // 1. prevent Vite from obscuring rust errors
  clearScreen: false,
  // 2. tauri expects a fixed port, fail if that port is not available
  server: {
    port: 1420,
    strictPort: true,
    host: host || "127.0.0.1",
    hmr: host
      ? {
          protocol: "ws",
          host,
          port: 1421,
        }
      : undefined,
    watch: {
      // 3. tell Vite to ignore watching `src-tauri`
      ignored: ["**/src-tauri/**"],
    },
  },
}));
