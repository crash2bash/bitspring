// Store screenshots, taken from the desktop UI running on its mock backend: `npm run dev`, then
// `node scripts/store-screenshots.mjs iphone`. The Microsoft Store's come from the native Windows
// app since 0.28.0 (.github/workflows/store-screenshots.yml) and the Mac App Store's from the
// native Mac app since 0.28.1 (store/mac-capture.sh), so `windows` and `mac` write to
// store/screenshots/windows-web and mac-web, never over them.
// They look like the store builds: ?store drops the streaming tab and the updater, and the user
// agent picks the platform (Windows: no title-bar padding; Mac: room for the traffic lights).
// Both show glass, the default look (set explicitly, so a look picked in this browser profile
// doesn't leak in). Covers are the mock's own abstract art
// (src/lib/mockCovers.ts).
//   windows: 1440×810 at 2× = 2880×1620 (16:9) into store/screenshots/windows-web (the web UI's look)
//   mac:     1440×900 at 2× = 2880×1800 (16:10) into store/screenshots/mac-web (the web UI's look)
//   iphone:  440×956 at 3× = 1320×2868 (App Store 6.9") into store/screenshots/iphone-6.9, with
//            the status bar, Dynamic Island and home indicator drawn over the app. The iPhone is
//            sold as a player, not as bit-perfect (store/app-store.md), so its shots never show
//            the bit-perfect state: the equalizer stays on.
import { chromium } from "playwright-core";

const PLATFORMS = {
  windows: {
    look: "glass",
    size: { width: 1440, height: 810 },
    ua: "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/140.0.0.0 Safari/537.36 Edg/140.0.0.0",
  },
  mac: {
    look: "glass",
    size: { width: 1440, height: 900 },
    ua: "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15",
  },
  iphone: {
    look: "glass",
    size: { width: 440, height: 956 },
    scale: 3,
    phone: true,
    ua: "Mozilla/5.0 (iPhone; CPU iPhone OS 26_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Mobile/15E148 Safari/604.1",
  },
};
const os = process.argv[2];
const platform = PLATFORMS[os];
if (!platform) throw new Error(`usage: store-screenshots.mjs mac|iphone|windows [url] [out dir]`);
const url = process.argv[3] ?? "http://127.0.0.1:1420";
const out = process.argv[4] ?? new URL(`../store/screenshots/${{ iphone: "iphone-6.9", windows: "windows-web", mac: "mac-web" }[os] ?? os}`, import.meta.url).pathname;
const browser = await chromium.launch({ channel: "chrome" }); // the installed Google Chrome
const page = await browser.newPage({
  viewport: platform.size,
  deviceScaleFactor: platform.scale ?? 2,
  userAgent: platform.ua,
  locale: "en-US",
  hasTouch: !!platform.phone,
  isMobile: !!platform.phone,
});
await page.addInitScript((l) => localStorage.setItem("look", JSON.stringify(l)), platform.look);
const tab = (name) => page.getByRole("button", { name, exact: true }).first().click();
const shot = async (file, wait = 1500) => {
  if (!platform.phone) await page.mouse.move(1, platform.size.height - 5);
  await page.waitForTimeout(wait);
  await page.screenshot({ path: `${out}/${file}` });
  console.log(file);
};

// iOS draws these over every app (6.9" iPhone: 62 pt status area, 34 pt home indicator); the app
// keeps clear of them through --safe-top/--safe-bottom, as its iPhone build does from env().
const IOS_CHROME = `
  <div style="position:fixed;inset:0 0 auto 0;height:62px;z-index:2147483647;pointer-events:none;
    font:600 17px/1 -apple-system,'SF Pro Text',system-ui;color:#fff;letter-spacing:-0.2px">
    <span style="position:absolute;left:0;width:160px;top:23px;text-align:center">9:41</span>
    <span style="position:absolute;left:50%;top:11px;width:125px;height:37px;margin-left:-62.5px;border-radius:19px;background:#000"></span>
    <svg style="position:absolute;right:32px;top:23px" width="78" height="13" viewBox="0 0 78 13" fill="#fff">
      <rect x="0" y="8" width="3" height="4" rx="1"/><rect x="5" y="6" width="3" height="6" rx="1"/>
      <rect x="10" y="3.5" width="3" height="8.5" rx="1"/><rect x="15" y="1" width="3" height="11" rx="1"/>
      <path d="M31.5 3.2a9.6 9.6 0 0 1 13 0l-1.3 1.4a7.7 7.7 0 0 0-10.4 0zM34 5.9a6 6 0 0 1 8 0l-1.3 1.4a4.1 4.1 0 0 0-5.4 0zM36.6 8.6a2.2 2.2 0 0 1 2.8 0L38 10.2z"/>
      <rect x="51.5" y="0.5" width="22" height="12" rx="3.5" fill="none" stroke="#fff" stroke-opacity="0.4"/>
      <rect x="53.5" y="2.5" width="18" height="8" rx="2"/><path d="M75 4.5v4a2 2 0 0 0 0-4z" fill-opacity="0.4"/>
    </svg>
  </div>
  <div style="position:fixed;left:50%;bottom:8px;width:144px;height:5px;margin-left:-72px;border-radius:3px;
    background:rgba(255,255,255,0.8);z-index:2147483647;pointer-events:none"></div>`;

await page.goto(`${url}/?store`);
if (platform.phone) {
  await page.evaluate((html) => {
    document.documentElement.style.setProperty("--safe-top", "62px");
    document.documentElement.style.setProperty("--safe-bottom", "34px");
    document.body.insertAdjacentHTML("beforeend", html);
  }, IOS_CHROME);
}
await page.waitForTimeout(1500);

if (platform.phone) {
  // A phone's tab bar says "Player" for Now Playing. Equalizer on throughout (see above).
  await tab("Library");
  await page.getByRole("button").filter({ hasText: "Strings in Winter" }).first().click();
  await page.getByRole("button", { name: "Play", exact: true }).click();
  await page.waitForTimeout(500);
  await tab("Player");
  await shot("1-player.png", 3000);
  await tab("Equalizer");
  await shot("3-eq.png");
  await tab("Player");
  await page.getByRole("tab", { name: "Signal", exact: true }).click();
  await shot("4-signal.png", 4000);
  await tab("Library");
  await page.getByRole("button", { name: "Back" }).click().catch(() => {});
  await shot("2-library.png");
  await browser.close();
  process.exit(0);
}

await tab("Library");
await page.getByRole("button").filter({ hasText: "Strings in Winter" }).first().click();
await page.getByRole("button", { name: "Play", exact: true }).click();
await page.waitForTimeout(500);

// Equalizer on (the mock starts with it on): the EQ screen and the processing path.
await tab("Equalizer");
await shot("3-eq.png");
await tab("Now Playing");
await shot("4-processing.png", 4000);

// Equalizer off: bit-perfect.
await tab("Equalizer");
await page.getByRole("switch").first().evaluate((el) => el.click());
await tab("Now Playing");
await shot("1-bitperfect.png", 4000);

await tab("Library");
await page.getByRole("button", { name: "Back" }).click().catch(() => {});
await shot("2-library.png");

await browser.close();
