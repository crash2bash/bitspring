# BitSpring website

Landing page for the player: Vite + TypeScript, three.js for the sample field, GSAP ScrollTrigger
for scroll choreography, Lenis for smooth scrolling (including notched mouse wheels on Windows).

```bash
npm install
npm run dev      # http://127.0.0.1:5180 (and /download/, /de/, /ja/download/, …)
npm run build    # static site in dist/, deploy anywhere
```

## Languages

24 languages, each a pre-rendered static page: English at `/`, the rest at `/<code>/`
(`/de/`, `/pt-br/`, `/zh-hans/`, `/ar/`, …). The list lives in `src/i18n/locales.ts`, the
texts in `src/i18n/locales/<code>.json` (`en.json` is the source; missing keys fall back to it).

- `index.html` is a template: `{{key}}` is replaced with escaped text, `<!--@block-->` with
  generated markup (hreflang links, the language menu, runtime strings). See `src/i18n/render.ts`.
- The root page sends first-time visitors to their browser language; picking a language in the
  menu is remembered and stops that.
- Arabic is right-to-left: layout uses logical CSS properties and the 3D camera is mirrored.
- Barlow covers Latin only. Cyrillic and Greek use IBM Plex Sans, Arabic IBM Plex Sans Arabic,
  CJK Noto Sans SC/TC/JP/KR; each page loads only its own script's font.

## Downloads

`/download/` (and `/<code>/download/`) puts the build for the visitor's device first
(`src/platform.ts`):

- iPhone / iPad: straight to the App Store. The exception is the site's own "Other platforms"
  button, which links to `/download/#all` so iPhone visitors can look around.
- Mac: a choice between the Mac App Store and the .dmg file.
- Windows: Microsoft Store or the .exe installer; Android: Google Play or the .apk.
- `/download/#windows` etc. features that platform; `?platform=mac` overrides detection.

The home page's main button does the same in one step (iPhone → App Store, Windows →
Microsoft Store, Mac and Android → the choice on `/download/`). The Windows .exe, the build with streaming,
stays on `/download/`.

## Release notes

`/releases/` lists every app version, newest first, from `src/releases.json`: the "What's new"
part of each GitHub release (install notes and checksums stay on GitHub). The notes are in English
on every language's page; the dates and the page around them are translated.
After publishing a release, run `npm run releases` to rebuild the file from GitHub and merge the
change into main (main takes pull requests only, and GitHub Actions may not open them here).

## Hosting (Vercel)

`vercel.json` at the repository root builds this folder, so importing the repo into Vercel needs
no settings. Deploys are skipped when a commit doesn't touch `apps/website`.

## Before release

- Store and file links: `LINKS` in `src/config.ts` (until set, buttons read "Coming …").
- Site origin: `SITE_URL` in `src/config.ts`, for absolute hreflang/canonical/og URLs.

`public/screens/<screen>-<look>.webp` are screenshots (mock data, 1120×740 @2x) behind the home
page's tabs: `player` (bit-perfect), `processing` (the same with the equalizer on, shown by the
switch under Now Playing), `library` and `eq`, each in `glass` and `classic`.
The `glass` ones are the Mac app's window (Settings › Layout › Queue beside), a Debug build of
`BitSpring-macOS` started with `-windowSize 1120x740 -layout side -demo <scene> -tab <tab>`
(`bitperfect`/`player`, `processed`/`player`, `bitperfect`/`library` with `-libview albums`,
`eq`/`eq`), each captured with `screencapture -o -l <window id>`, laid on `#162036` (the window's
corners) and encoded as below; the meters run only while the window is on screen. The README's
`player`, `library` and `eq` shots are copies of them, and `.github/readme/src/render.sh` makes the
hero from them. The `classic` ones are the desktop UI's: `npm run dev` in `apps/desktop`,
`node scripts/site-screenshots.mjs <url> <dir>`. Either way, `cwebp -q 82 <name>.png -o
public/screens/<name>.webp`. The tab hotspots in `style.css` sit over each look's tabs.
Phones (≤700px wide) get the iPhone app's screens instead, `<screen>-<look>-phone.webp`
(393×852 @3x with the iOS status bar and home indicator drawn in): the same script with `--phone`.
Android phones get `<screen>-<look>-android.webp` (412×915 @2.625x, Android status bar and gesture
bar): `--android`.
