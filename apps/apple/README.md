# BitSpring for Mac and iPhone (SwiftUI)

The native Apple apps: SwiftUI with the system's Liquid Glass over the Rust core, in place of the
Svelte UI in a Tauri web view. The Android twin is `apps/android` (Jetpack Compose over the same
core); the two are kept side by side, type for type.

- `BitSpringKit/`: the Swift package both apps are made of.
  - `BitSpringCore`: the Rust core through its C door (`crates/apple`).
  - `BitSpringModel`: what the screens know, without SwiftUI: the core's types, `PlayerApi`,
    `PlayerStore` (queue, shuffle, repeat, polling, outputs), `LibraryStore` (the library's
    status, albums and tracks, its lists worked out off the main actor: `LibraryQuery`),
    `MarksStore` (hearts and stars), `PlaylistStore` (playlists, smart rules, the picker that
    adds to one, import and export), `LyricsStore` and `LyricsTiming`, `TagEditor` (the tag
    editor's fields and save), `AlbumChecks` (the quality and rip checks' findings), `AbxStore`
    (the blind test), `StreamingStore` (Qobuz and TIDAL as Streaming.svelte has them, and
    `SignInRule`, the sign-in window's rule), `UiSettings`
    (`ui-settings.json`, the web UI's keys), `WebSettingsImport` (the Tauri app's settings,
    once), `Strings` (the shared translations), `Readout`
    (the signal card in words), `FakeBackend` and `FakeLibrary` (a stand-in core with demo
    scenes and a dozen albums; a big made-up library for timing).
  - `BitSpringUI`: the shell, the Player, the Library, the sheets and Settings, shared by both
    apps.
- `project.yml`: the two app targets for [xcodegen](https://github.com/yonaskolb/XcodeGen),
  `BitSpring-iOS` and `BitSpring-macOS`, each a few lines that start the core and show
  `RootView`. The generated `BitSpring.xcodeproj` is not committed.
- `iOS/`, `macOS/`, `Shared/`: those few lines and each target's Info.plist keys.
- `design/shots/`: screenshots of the demo scenes.

The translations stay in `apps/desktop/src/lib/locales`: the apps bundle that folder as it is
and read it at runtime.

## Building

From the repository root, install the desktop npm dependencies first. The Rust core embeds the
remote control's fonts from that directory. Build the XCFramework before running SwiftPM or Xcode.

```sh
(cd apps/desktop && npm ci)
crates/apple/build.sh --debug
(cd apps/apple/BitSpringKit && swift test)
(
  cd apps/apple
  xcodegen
  xcodebuild -project BitSpring.xcodeproj -scheme BitSpring-iOS \
    -destination 'generic/platform=iOS Simulator' build
  xcodebuild -project BitSpring.xcodeproj -scheme BitSpring-macOS build
)
```

Or open `apps/apple/BitSpring.xcodeproj` and run either scheme. Simulator builds are arm64 only.
For Swift tests or Mac builds alone, `crates/apple/build.sh --debug --host-only` builds just this
Mac's slice. Run the full build again before building for iOS.

Debug builds are "BitSpring N" with the bundle identifier `dev.local.hifi.native`: they install
beside the shipping app, and their core keeps its library and settings in folders of their own
(`CoreFolders` follows the identifier). For iPhone and Mac App Store archives, build the
core with `crates/apple/build.sh --store` and archive the corresponding scheme with the
`Release` configuration and your Apple Developer team. Both archives use
`app.bitspring.player` to keep their Tauri installations' data. The Mac App Store archive
uses the existing sandbox entitlements.

For the Mac website build, build the core with `crates/apple/build.sh`, generate the project
with `xcodegen generate --spec apps/apple/project-website.yml` from the repository root, and
archive `BitSpring-macOS` in `BitSpringWebsite.xcodeproj` with `-configuration ReleaseWebsite`.
This build uses `dev.local.hifi`, includes streaming, and checks its Sparkle appcast at
`https://bitspring.app/updates/sparkle.xml`. Use `project.yml` for App Store archives.

Ship notarized website builds. The existing Tauri bridge installs the first Swift app from
`/updates/darwin-swift.json` on macOS 14 or later. Pin that manifest to the migration build and
publish subsequent Swift updates through the Sparkle appcast with the `bitspring-macos-website`
signing key. Use separate derived data for the two Mac configurations and finish archiving one
variant before replacing the shared XCFramework with the other.

## Launch arguments

| Argument | What it does |
|---|---|
| `-demo <scene>` | Starts on the stand-in core, which plays nothing and keeps settings in memory only. Scenes: `bitperfect` (192/24 FLAC to a USB DAC), `processed` (44.1/16 upsampled, with an equalizer), `dsd` (DSD128 as DoP), `lossy` (an MP3), `none` (nothing playing), `error` (the DAC unplugged mid-track), `idleerror` (unplugged with nothing loaded), `advance` (the queue couldn't go on to the next track), `empty` (nothing playing, an empty library), `scanning` (the library mid-scan), `upsampled` (44.1 kHz upsampled through the long linear-phase filter), `dsdout` (PCM to DSD128, stepped down to the 5th-order modulator; DSD64 on the iPhone), `levelling` (levelling by album, the library mid-measurement), `convolution` (an impulse response loaded, crossfeed on), `crash` (a crash report waiting), `remote` (the phone remote on, its code shown: the Mac's), `headphones` (AirPods picked: the headphone hint); on the Equalizer tab: `eq` (a ten-band preset playing on the DAC, two more kept), `eqprofile` (a headphone profile from the catalogue playing), `eqbypass` (Compare on), `eqedit` (a band just moved, the preamp set by hand so the curve clips), `eqpick` (the hint taken up: the headphone picker open with the AirPods typed in), `eqimport` (pasted text that is no preset, and the core's refusal); in the Library: `playlists` (a playlist open, one of its files gone; a smart and an empty one beside it), `smartedit` (the rule editor), `pick` (the picker adding a track), `tags` (the tag editor for a compilation, its artists differing), `tagsone` (for one track); on the Lyrics face: `lyrics` (timed words following the music), `lyricsplain` (untimed), `lyricsnone` (none, the online lookup off), `lyricsoffline` (LRCLIB out of reach); the quality check and the rip check, in the Library: `quality` ("Polar Night Suite" checked: upsampled, the library measured), `qgenuine`, `qupsampled`, `qlossy` (from MP3), `qunclear` (one track's report open), `checking` (an album's check under way), `dynamics` (the track list by DR), `rip` (one track differing), `ripverified` (verified, another pressing), `ripunknown` (a disc the database doesn't know), `ripask` (the question before going online), `ripping` (reading the album), `ripoffline` (the database out of reach); the blind test, over the player: `abx` (the equalizer's test, its first trial), `abxfilters` (the long filter against the standard one, a few trials in), `abxresult` (14 of 16), `abxprep` (being prepared), `abxsame` (two identical sides), `abxfiles` (two editions, the Mac's test against another file). Every scene but `empty` has the same dozen albums and three playlists. |
| `-tab <player\|library\|eq\|queue>` | With `-demo`: the tab to start on. |
| `-face <cover\|signal\|lyrics>` | With `-demo`: the player's face. |
| `-language <code>` | With `-demo`: the app's own language setting (`ru`, `ar`, ...). |
| `-libview <albums\|artists\|tracks\|genres\|folders>`, `-libfolder <path>`, `-search <text>` | With `-demo`: the library's section (with `-libfolder`, the folder open in Folders), and a search typed into it. |
| `-libsort <artist\|title\|year\|added>` | With `-demo`: the albums' order. |
| `-ratings YES` | With `-demo`: Settings › Star ratings on (the stars in the lists and on the player). |
| `-layout <cover\|side>` | Mac, with `-demo`: Settings › Layout (`side`: Queue beside, the queue in a pane at the side). |
| `-album <title>` | That album's page open in the Library tab, once the library is in (with or without `-demo`). |
| `-playlist <name>` | That playlist open in the Library's playlists (with or without `-demo`); `-rules YES` with it opens a smart playlist's rule editor. |
| `-tags <album title>` | The tag editor open for that album, once the library is in (with or without `-demo`). |
| `-sheet <output\|enhancers\|settings\|folders\|sleep>` | A sheet open at the start (with or without `-demo`); on the Mac the output and Enhancers open as their popovers under the header's keys, the sleep timer at the player's moon. |
| `-eqBand <n>`, `-queuePopover YES` | Mac, debug builds: that band selected on the Equalizer; the mini player's queue open. |
| `-scrollTo <part>` | With `-sheet`: the sheet full height, scrolled to that part (Enhancers: `upsampling`, `dsd`, `eq`, `crossfeed`, `level`, `lossy`; Settings: `playback`, `appearance`, `network`, `about`). Without a sheet, on the Equalizer tab (one column): `bands`, `ir`; on an album's page: `checks` (the head's foot, with the checks' keys and findings, and the first tracks). |
| `-libraryFolder <path>` | Real core: that folder into the library (the Mac), unless it is there already. |
| `-open <path>` | Real core: plays this file or folder at the start (repeatable: the queue, in order). On the Mac it needs `-output`. `-paused YES`: the first track loaded and held at its start (nothing is heard). |
| `-output <name>` | Real core: the output to play on, by its name or uid as the list has it; no such output, nothing is opened. |
| `-checkAlbum <title>`, `-report <track>` | Debug builds: that album's quality checked (the command only: nothing plays) and then one track's report open; the verdicts and DR in the log ("BitSpring check:"). |
| `-ripAlbum <title>` | Debug builds: that album's rip check, only if the web UI would offer it (one request to the CUETools Database). |
| `-abx <processing\|filters\|files>` | Debug builds: a blind test of what plays (`-abxVia enhancers`: from the processing sheet's key), or of `-abxA` against `-abxB` with nothing playing; `-abxForce YES` lets the keys work on identical sides (digital silence), `-abxTrials`, `-abxAnswers <n>`, then `-abxEnd close\|tab\|stay` after `-abxEndAfter <s>`; the player's state before, during and after in the log. |
| `-importWebSettingsFrom <folder>` | Debug builds, at a first start (no `ui-settings.json` yet): the web UI's settings taken over from that WebKit store (a `WebsiteData` folder or its `Default`), as a release build takes them from the Tauri app's web view (`WebSettingsImport`). |
| `-libraryReturn <album title>` | Debug builds: the album grid's place through another section and back, then that album's page opened over the grid and closed; the log says which album the grid has at its top at each step ("BitSpring check: libraryReturn"). |
| `-cycleTabs <seconds>` | Debug builds: the header's tabs taken in turn, one every that many seconds, for as long as the app runs, each change a "tab" point (named after the tab) in Instruments' Points of Interest: a tab change to profile over and over (`xctrace record --template 'Animation Hitches' --instrument 'Points of Interest' --attach <pid>`; start the app with `open`, as `--launch` may pick another copy of BitSpring N). |
| `-countBodies YES` | Debug builds: every five seconds, how many times the long lists' rows (and the root view) were worked out, in the log ("BitSpring bodies:"): which rows a scroll makes, and whether rows are drawn again while music plays. |
| `-snapshot <prefix>` | Mac, debug builds: every few seconds each window (a sheet is one) drawn by the app itself into `<prefix>.<n>.png` and `<prefix>.<n>.layers.png`, for a Mac whose display is asleep or shared (the window server's captures come out blank then; glass and materials come out flat here). |
| `-demoStreaming NO` | With `-demo` on the Mac: no streaming, as the App Store build (no Streaming tab), for its screenshots. |
| `-demoHeadphone <model>` | With `-demo eqprofile` (and the other Equalizer scenes): the kept headphone profile is that model's (`"Audeze LCD-2"`, as in the store's screenshots) instead of the Sennheiser HD 650. |
| `-windowsize <w>x<h>` | Mac, debug builds: the window made that many points and centred once it is up (`1440x900` gives the Mac App Store's 2880 × 1800 on a Retina display). |
| `-AppleLanguages (ar)` | The system language for the app, as for any app. |

Without `-demo` the app starts the Rust core and shows what it says: the real outputs, and the
music opened with Add files (the Queue's toolbar, the empty player, File › Add files… on the
Mac), dropped on the Mac's window, handed over by Finder, or opened in the app from Files on the
iPhone. On the iPhone picked and opened files are copied into the app's music folder (the
library there), as the Tauri app did; on the Mac they play where they are.

```sh
# Quiet test files on the iPhone simulator (it plays to the Mac's default output)
xcrun simctl launch booted dev.local.hifi.native -open /path/a.flac -open /path/b.flac
```

```sh
# iPhone simulator
xcrun simctl install booted <DerivedData>/Build/Products/Debug-iphonesimulator/BitSpringN.app
xcrun simctl launch booted dev.local.hifi.native -demo bitperfect -face signal
# Mac
open -n <DerivedData>/Build/Products/Debug/BitSpringN.app --args -demo processed
```

The folded iPhone Duo simulator has two displays: `xcrun simctl io <udid> screenshot
--display=1 shot.png` takes the outer one.

## Layout

The player decides its arrangement from the space it is given, never from the device or the
orientation: one column when tall and narrow, the display beside the keys when wide and short
(a phone on its side), and the display beside the keys and the queue when wide and tall (the
unfolded Duo, a Mac window), with the content width capped. One layout changes shape
(`AnyLayout`), so the face, a scrub in progress and an open sheet survive a resize.

The Mac has its own screens in the design's terms (`BitSpringUI/Mac`, design/mock/mac-*.html): one
page at a time under the header (the shelf and the other sections under one bar, an artist's page, an
album's and a playlist's in Now Playing's two columns), the Equalizer with the curve in a pane of glass,
Enhancers, the output and the sleep timer as popovers at their keys, its own Settings sheet, the mini
player floating over the foot of the Library and the Equalizer. What follows is the iPhone's and the Duo's.

The Library keeps its section switch and action menu above the results. An album or playlist
opens on one scrolling page on a phone. With enough room (at least 700 points wide and more than
500 high), its cover and playback controls sit on the leading side, with the details and tracks
on the other. The gutter follows the Duo's fold (`Midline`). The open page, search, and filters
live in the stores. Folding keeps the same selection and preserves the Library list underneath.

The Equalizer puts the output switch, preset name, tools, Compare, and phase above the curve.
The selected band has an editor just below the curve, with a disclosure for all bands. Presets,
headphones, and convolution sit below on a phone or across the fold on the open Duo. In wide,
short space the curve stays beside the scrolling controls. The draft, selection, undo history,
and picker live in `EqStore`. Drag a dot to move its band, pinch to change its Q, or double tap
to add a band. `EqMath` is checked against engine results in `Tests/BitSpringModelTests/Reference`.

Playlists can be reordered or have tracks removed from the detail page. The playlist name,
Edit mode, partial smart rules, and picker live in `PlaylistStore`. Tag edits live in
`TagEditor`. The picker, rule editor, paste sheet, tag editor, and file panels can open from
any tab (`LibrarySheets`). On the Lyrics face, timed words follow the position, and a tap
seeks. The app gives the listener four seconds after a manual scroll before resuming follow.

The album's More menu contains Check quality, Verify the rip, and the option to exclude the
album's folder. The page shows progress and findings with the album facts. A track's menu
opens its quality report, whose spectrum is drawn in a dark display. The results live in
`AlbumChecks`, with the dynamic-range measurements in `LibraryStore`.

The blind test (AbxDialog.svelte) is a sheet hung on the whole app, its state in `AbxStore`: the
processing sheet's two keys (the processing, the long filter) start it once that sheet has gone,
and on the Mac the quality report's "Blind test against another file". It notes what played, has
the player (`PlayerStore.inBlindTest`: the menus, the letter keys and the media keys leave it alone;
pause, resume and seek from outside act on the test's sound), and every way of closing it (the
close key, a swipe, Esc, music handed over from Finder) stops the test's sound and plays on what
it interrupted from where it was, paused if it was. A fold, a switch of tab or the app going to
the background keep the test; a call or another app taking the audio pauses it. Keys on the Mac
(and with a keyboard): A, B and X by letter or place, 1 and 2 to answer, Space to pause.

The iPhone presents Enhancers in a system sheet with hairlines between sections and glass
segments. The sections use two columns where the sheet is at least 660 points wide
(`CardColumns`). A pending choice and the scroll position survive a resize.

## Streaming on Mac

The Streaming tab appears when the core reports that Qobuz and TIDAL are available. The Mac App
Store core and the iPhone core do not expose it. Each service has its own sign-in and catalogue.
The site build can search, play, queue and save service playlists, and look up missing entries
from a local playlist on a signed-in service.

The silent Mac demo includes scenes for catalogue and account states:
`streaming`, `streamsearch`, `streamalbum`, `streamfav`, `streamlists`, `streamplaylist`,
`streamimport`, `streamtidal`, `streamexpired`, `streamoffline`, `streamfind`, `streamplaying`,
`signin`, `signinclosed` and `signinself`. The sign-in scenes use a local fixture.

## Folders played through

A queue started in the Folders section goes on, as its last track starts, with the next folder of
the tree (`PlayOn.swift`, Android's PlayOn.kt rule for rule; Settings, "Play folders through", on
by default). `PlayerStore` looks whenever the queue, the track, the modes or the status change and
asks `LibraryStore` for the folder, so the core has it to open ahead and no screen needs to be up.
A queue changed at its end, repeat or shuffle stop it. `folderPlayOnTail` keeps the last track a
folder put there, for a queue that comes back after a restart.

## Where listening stopped

As on Android (core/ResumeStore.kt), the queue and the place in it are kept beside
`ui-settings.json`: `resume.json` when the queue, the entry or the state changes, and
`resume-position.json` (the position alone) every ten seconds while music plays, when the app goes
to the background and when it quits (`ResumeStore`, the rules in `Resume.swift`). The next start
shows that track paused at its place, with nothing opened on the output until Play. Entries whose
files are gone leave the queue once the library has been looked at whole; on the iPhone, files
are found again in the app's folder when an update has moved it.

## Settings from the Tauri app

The Tauri app's web UI kept its settings in its web view's localStorage; a release build takes
them over once, at the first start, before anything reads `ui-settings.json` and only while there
is none (`WebSettingsImport`, called from `AppStart`). It looks in
`<home>/Library/WebKit/<Tauri identifier>/WebsiteData/Default` (and without the identifier, where
WebKit puts a sandboxed Mac app's), finds the folder whose `origin` file names `tauri://localhost`,
and reads a copy of its `LocalStorage/localstorage.sqlite3` with the write-ahead log beside it
(WebKit leaves its writes there, unmerged); WebKit's files are never opened or changed. Each key is
checked against the shape the web UI kept it in, `look` is left behind, unknown keys are kept. The
file is written whatever happens (empty when there was nothing, or nothing readable), so it never
runs again. Debug builds import nothing unless given `-importWebSettingsFrom`.
`Tests/BitSpringModelTests/Reference/webkit-store.json` is a store WebKit itself wrote (made by
`webkit-store-probe.swift` beside it), kept as text: each file's path under `WebsiteData` and its
bytes in base64, laid out again by the test in a folder of its own. A source scan (F-Droid's) then
finds no binaries in the repository.

Test music for the library is digital silence: short FLAC files of `anullsrc`, tagged and with
covers drawn by ffmpeg's test sources, never anyone's real music.
