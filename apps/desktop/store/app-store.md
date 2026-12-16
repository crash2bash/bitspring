# BitSpring in the App Store

What goes into App Store Connect for the iPhone app and the Mac App Store app (one record,
two platforms). English is the primary language; the Russian listing follows.

Both App Store builds leave out streaming (Qobuz, TIDAL) and self-updating: they play the
user's own files only. Don't mention streaming anywhere in the listing.

The Mac App Store build also goes without network players (UPnP/DLNA, Chromecast) and the
phone remote: both take connections from the local network, and App Review refused
`com.apple.security.network.server` for 0.28.1 (2.4.5, an automated check that found no use
for it; our reply went unanswered for a week). The entitlement is gone (AppStore.entitlements)
and the Swift app hides both when its signature lacks it (owner's decision, 2026-12-16).
Without it the sandbox lets the core bind no UDP socket either, so media servers (DLNA, found
by SSDP) are gone too (owner's decision, same day); shared folders (SMB) stay, found through
Bonjour (ShareFinder) as on the iPhone, or added by address. Don't mention network players,
the remote or media servers in the Mac listing.

Bit-perfect is promised on the Mac only. On iPhone the listing calls BitSpring a music
player and says plainly that it isn't bit-perfect there (owner's decision, 2026-12-02). Name
and subtitle are shared by both platforms, so they don't say "bit-perfect" at all; the Mac
description, keywords and promotional text do.

## App information

| Field | Value |
|---|---|
| Name | BitSpring: Hi-Res Music Player |
| Subtitle | FLAC, DSD & EQ for headphones |
| Bundle ID | app.bitspring.player (iPhone and Mac) |
| SKU | bitspring |
| Primary category | Music |
| Secondary category | Utilities |
| Price | Free, no in-app purchases |
| Age rating | 4+ (answer "None" to every question) |
| Privacy policy URL | https://bitspring.app/privacy/ |
| Support URL | https://github.com/crash2bash/bitspring/issues |
| Marketing URL | https://bitspring.app/ |
| Copyright | 2026 Oleksandr Hurov |
| Content rights | Contains no third-party content |
| Export compliance | Uses only exempt encryption (ITSAppUsesNonExemptEncryption = NO in the builds) |

App Privacy: **Data Not Collected**.

Keywords are set per platform (100 characters max; words already in the name and subtitle
are indexed anyway).

Mac (91):

```
bitperfect,hifi,audiophile,dac,lossless,alac,usb,exclusive,crossfeed,upsampling,cue,wav,dop
```

iPhone (86):

```
hifi,audiophile,lossless,alac,wav,aiff,crossfeed,autoeq,cue,offline,playlist,equalizer
```

## Promotional text (170 max, per platform, can change without review)

Mac:

```
Bit-perfect playback up to 768 kHz, native DSD and exclusive mode: your DAC gets every bit. One-click EQ for thousands of headphones. Free, no ads, no subscriptions.
```

iPhone:

```
Your FLAC, ALAC and DSD library in your pocket, gapless, with one-click EQ for thousands of headphones. Free and open source: no ads, no subscriptions, no tracking.
```

## Description (iPhone)

```
BitSpring is a music player for your own hi-res files: FLAC, ALAC, DSD and more, with a parametric EQ tuned for your headphones.

It's free and open source. No account, no subscription, no ads, no in-app purchases, and nothing about you is collected.

On iPhone, BitSpring is a music player, not a bit-perfect one: iOS takes the final say over the audio path, so playback isn't guaranteed bit for bit. For bit-perfect playback, use BitSpring on a Mac.

PLAYBACK
• On a USB DAC each track plays at its own sample rate, as far as the DAC and iOS allow.
• Gapless playback for live albums, operas and DJ mixes.

EVERY FORMAT YOU OWN
• FLAC, ALAC, WAV, AIFF, CAF, MKA, APE, WavPack, TTA, MP3, AAC, Ogg Vorbis and Opus.
• DSD (DSF, DFF and SACD disc images): native over DoP on DACs that support it, or converted to 176.4 kHz PCM.
• Album art, tags and a library that finds new files by itself.
• Albums ripped to one file with a CUE sheet play track by track.
• Multichannel files (5.1, 7.1) play channel for channel on multichannel DACs and receivers, or are mixed down to stereo without clipping.
• Quality check: finds "hi-res" files that are upsampled CDs or were made from MP3, right on your device.

ENHANCERS, ONLY WHEN YOU WANT THEM
• Parametric EQ with ready-made corrections for thousands of headphones (AutoEQ); imports Equalizer APO and EasyEffects presets.
• Crossfeed for a more natural stereo image on headphones.
• High-quality upsampling.
• For lossy files: automatic headroom against clipping.

YOUR LIBRARY
• Copy albums into Files → On My iPhone → BitSpring, or from a Mac with Finder.
• Playlists: import M3U, PLS, XSPF and WPL, export M3U, PLS, XSPF and CSV.
• Keeps playing with the screen locked, with lock-screen controls.

In 24 languages.
```

## Description (Mac)

```
BitSpring plays your music exactly as it was recorded. Every bit of the file reaches your DAC unchanged: no resampling, no system mixer, no surprises.

It's free and open source. No account, no subscription, no ads, no in-app purchases, and nothing about you is collected.

BIT-PERFECT
• Switches your DAC to each track's sample rate, up to 768 kHz.
• Exclusive (hog) mode: no other app or system sound gets mixed in.
• A clear indicator shows whether the signal is bit-perfect or being processed, and why.
• Gapless playback for live albums, operas and DJ mixes.

EVERY FORMAT YOU OWN
• FLAC, ALAC, WAV, AIFF, CAF, MKA, APE, WavPack, TTA, MP3, AAC, Ogg Vorbis and Opus.
• DSD (DSF, DFF and SACD disc images) up to DSD1024: native over DoP on DACs that support it, or converted to 176.4 kHz PCM.
• Album art, tags, and a library that watches your music folders.
• Albums ripped to one file with a CUE sheet play track by track.
• Quality check: finds "hi-res" files that are upsampled CDs or were made from MP3, right on your device.

ENHANCERS, ONLY WHEN YOU WANT THEM
• Parametric EQ in linear or minimum phase, with ready-made corrections for thousands of headphones and IEMs from AutoEQ: pick your model by name. It also imports Equalizer APO, EasyEffects and AutoEQ files.
• Crossfeed for a more natural stereo image on headphones.
• High-quality upsampling.
• For lossy files: automatic headroom against clipping.
Turn them all off and the signal is bit-perfect again.

YOUR LIBRARY
• Add any music folders, on internal or external drives. BitSpring remembers them.
• Playlists: import M3U, PLS, XSPF and WPL, export M3U, PLS, XSPF and CSV.

In 24 languages.
```

## What's New (first release)

```
First release in the App Store.
```

## Notes for App Review

```
BitSpring is a music player for the user's own audio files. It has no account and no in-app purchases. It uses the internet for two things only: the equalizer's headphone profiles (when the user opens them, it downloads a catalog of AutoEQ headphone corrections, a public JSON file, from the BitSpring website, at most once a month; nothing is sent besides the request itself), and lyrics a track doesn't carry, asked of LRCLIB by the track's artist, title, album and length only when the user turns on online lyrics in Settings (off by default). Everything else is on the local network: it plays music from shared folders (SMB) on computers on the user's network, which is why it asks for local network access; it only connects out. The Mac app takes no incoming connections: it has no com.apple.security.network.server entitlement.

To try it: on iPhone, add audio files with the "Add files" button in the library (any FLAC, WAV, MP3 or AAC file works) or copy them into Files → On My iPhone → BitSpring. On Mac, press "Choose folder" in the Library and pick any folder with music, or "Add files" on the player. The Mac app reads only the folders and files the user picks in the Open panel or drops on its window, and saves EQ presets and playlists only through the Save panel; it uses no other file access entitlements.

A USB DAC is not required: the app plays through the built-in speaker or headphones too, and the indicator then shows the path the signal takes. Bit-perfect playback is offered on the Mac only; the iPhone listing says so.
```

## Screenshots

- iPhone: 6.9" display (1320 × 2868), 3 to 10 screenshots: `screenshots/iphone-6.9`, taken with
  `node scripts/store-screenshots.mjs iphone`. The equalizer stays on in every shot, so none shows
  the bit-perfect state (the iPhone isn't sold as bit-perfect).
- Mac: 2880 × 1800 (16:10), 1 to 10 screenshots: `screenshots/mac`, six demo scenes of the
  native Swift app (bit-perfect, Library, an album, the Equalizer with the Audeze LCD-2 profile,
  upsampling, lyrics), taken with `store/mac-capture.sh shots <Debug BitSpringN.app>` (window
  1440 × 900 pt on a Retina display, no Streaming tab: `-demoStreaming NO`). They go through the
  asset library: `node scripts/appstore-assets.mjs mac --mac`.
- Mac app preview: `previews/mac.mp4`, 1920 × 1080, 30 fps, 29 s, the same six scenes live,
  recorded with `store/mac-capture.sh takes <app> <folder>` and cut by `previews/mac/edit.sh
  <folder>` (cross-dissolves, the iPhone preview's synthesized pad). Poster frame 2 s in.
  `node scripts/appstore-assets.mjs preview --mac`; the header and search pictures go on the Mac
  page the same way (`header --mac`, `search --mac`).
- iPhone Duo: `screenshots/iphone-duo`, the folded Duo's outer screen (1398 × 2034; the open
  screen is 2007 × 2853 or 2853 × 2007), SwiftUI demo scenes on the Duo simulator
  (`-demo upsampled`, `-demo eqprofile -tab eq`), taken with `xcrun simctl io <udid> screenshot
  --display=1`, then flattened (`ffmpeg -i in.png -pix_fmt rgb24 out.png`: simctl saves RGBA,
  and App Store specs allow no alpha). They go through the asset library, not `appScreenshotSets`:
  `node scripts/appstore-assets.mjs duo`.
- Product page header (21:9, 3840 × 1646) and search results picture (3:2, 1920 × 1280 to
  3840 × 2560), `creative/header.png` and `creative/search.png`: gold spiral of the icon on
  dark navy, no text; the header keeps its top and lower left quiet for the icon, name and Get
  button drawn over it. `node scripts/appstore-assets.mjs header|search`.
- App preview (iPhone 6.9"): `previews/iphone-6.9.mp4`, 886 × 1920, 30 fps, 15–30 s, a sound
  track required (Apple's spec). One take of a scripted tour of the demo app (`previews/tour`:
  an XCUITest that taps through `-demo eqprofile` and picks Audeze LCD-2 from the headphone
  catalogue, recorded with `simctl io recordVideo`), cut
  where the screen is still and laid over our own synthesized pad (`tour/edit.sh`, no
  third-party music). Never the bit-perfect state (the Lyrics demo plays bit-perfect: left
  out). `node scripts/appstore-assets.mjs preview`; the poster frame is 5 s in, the Signal face.
- Asset-library placements can't be added while the version waits for or is in review (409
  `STATE_ERROR.INVALID_STATE`): add them while the version is being prepared.
- Both with `npm run dev` running. Like the App Store builds they have no Streaming tab; covers
  are our own abstract art (src/lib/mockCovers.ts). English only: the App Store shows the
  English screenshots for every language.

## Pushing it to App Store Connect

Texts for every language live in `app-store-locales/<locale>.json` (made from this page; en-US is
the source). `node scripts/appstore-listing.mjs --version X [--shots] [--whats-new]` uploads them,
the screenshots, categories and copyright for the iPhone and the Mac version through the App
Store Connect API (key in `~/.appstore/`, outside the repo; app id 6841891518). Price (free),
availability (everywhere but mainland China, which needs an ICP filing) and the age rating
(4+) were set through the API on 2026-12-02. App Privacy ("Data Not Collected") and the EU
trader status can only be answered on the website.

---

## Русская версия страницы

| Поле | Значение |
|---|---|
| Название | BitSpring: Hi-Res плеер |
| Подзаголовок | FLAC, DSD и эквалайзер |

Ключевые слова:

```
hifi,аудиофил,flac,цап,lossless,alac,usb,эквалайзер,кроссфид,апсемплинг,wav,dsd,dop,офлайн,плеер
```

Описание и рекламный текст переводятся с английских, когда английская версия утверждена.

## Building and uploading

Signing material lives outside the repo: the Apple Distribution and Mac Installer Distribution
certificates are in `~/Library/Keychains/bitspring-signing.keychain-db` (its password is in the
login keychain, service `bitspring-signing-keychain`), the Mac App Store profile is
`~/.appstore/bitspring_mas.provisionprofile`, the API key is in `~/.appstore/`.

iPhone (from apps/desktop; Xcode signs in the cloud with the team's distribution certificate):

```
APPLE_DEVELOPMENT_TEAM=ZYVJ4SQ3GZ npx tauri ios build --ci --export-method app-store-connect
git checkout -- src-tauri/gen/apple/hifi-desktop.xcodeproj   # the build writes the team into it
```

Mac (from apps/desktop). The signing keychain is NOT in the keychain search list: put it there
only for this build and take it out afterwards. Left in the list while locked, every other
`codesign` on the Mac (ordinary website builds included) pops up "codesign wants to use the
bitspring-signing keychain".

```
KC=~/Library/Keychains/bitspring-signing.keychain-db
security unlock-keychain -p "$(security find-generic-password -s bitspring-signing-keychain -a bitspring -w)" $KC
security list-keychains -d user -s ~/Library/Keychains/login.keychain-db $KC
npx tauri build --ci --target universal-apple-darwin --bundles app --config src-tauri/tauri.appstore.conf.json \
  --config '{"bundle":{"macOS":{"signingIdentity":"Apple Distribution: Oleksandr Hurov (ZYVJ4SQ3GZ)","files":{"embedded.provisionprofile":"'$HOME'/.appstore/bitspring_mas.provisionprofile"}}}}' \
  -- --no-default-features
productbuild --component ../../target/universal-apple-darwin/release/bundle/macos/BitSpring.app /Applications \
  --sign "3rd Party Mac Developer Installer: Oleksandr Hurov (ZYVJ4SQ3GZ)" ../../target/BitSpring-mas.pkg
security list-keychains -d user -s ~/Library/Keychains/login.keychain-db   # take it out again
```

Mac, the native Swift app (0.28.1 on): the core with `crates/apple/build.sh --store`, then
`xcodegen generate --spec apps/apple/project.yml` and a Release build of `BitSpring-macOS` with
`CODE_SIGNING_ALLOWED=NO` (Xcode's manual signing on the command line also tries to give the
Swift package's resource bundles the profile, and fails). Then, by hand: copy
`~/.appstore/bitspring_mas.provisionprofile` to `BitSpring.app/Contents/embedded.provisionprofile`,
`codesign -f -s "Apple Distribution: Oleksandr Hurov (ZYVJ4SQ3GZ)" -o runtime --entitlements
src-tauri/AppStore.entitlements BitSpring.app`, and `productbuild --component <that BitSpring.app>
/Applications --sign "3rd Party Mac Developer Installer: Oleksandr Hurov (ZYVJ4SQ3GZ)"
BitSpring-mas.pkg` (the Xcode build's app, not the Tauri bundle above). On 2026-12-08 the
password stored for `bitspring-signing.keychain-db` didn't open it: the build signed from a
throwaway keychain instead (`security create-keychain` in a temporary folder, `security import`
of `~/.appstore/{dist,installer}.{key,cer}`, `security set-key-partition-list`, deleted after).
Before uploading, check the sandbox with an ad-hoc signed copy under another bundle id (the
App Store signature doesn't run locally): it should start, list the outputs and play a file
opened from Finder, with no `deny` from the sandbox in `log show`.

Upload either one (`-t ios` with the .ipa from src-tauri/gen/apple/build/arm64, `-t macos` with the .pkg):

```
source ~/.appstore/bitspring.env
API_PRIVATE_KEYS_DIR=~/.appstore/private_keys xcrun altool --upload-app -f <file> -t macos --apiKey $ASC_KEY_ID --apiIssuer $ASC_ISSUER_ID
```

Each upload needs a new build number (CFBundleVersion) per platform: a new app version, or
`--build-number` on the iPhone build. After processing (status VALID), attach the build to the
version: `node scripts/asc.mjs PATCH /v1/appStoreVersions/<version id>/relationships/build '{"data":{"type":"builds","id":"<build id>"}}'`.

After a rejection the submission stays `UNRESOLVED_ISSUES` and the website's resubmit button may
stay grey. Through the API it goes: mark the rejected item resolved (`PATCH
/v1/reviewSubmissionItems/<item id>` with `{"resolved":true}`), then `PATCH
/v1/reviewSubmissions/<id>` with `{"submitted":true}` (Mac 0.30.1, 2026-12-16).
`appstore-listing.mjs` stops at the categories once the app is live (409 on the live
`appInfos`): a version's texts alone go through `appStoreVersionLocalizations`.
