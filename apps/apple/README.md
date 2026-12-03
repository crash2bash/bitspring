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
    `SignInRule`, the sign-in page's rule; no screens yet), `UiSettings`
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

The Rust library must exist before Xcode or SwiftPM builds anything (no build phase runs cargo
yet):

```sh
crates/apple/build.sh --debug        # all slices, into BitSpringKit/Frameworks (git ignores it)
crates/apple/build.sh --debug --host-only   # only this Mac's slice, for `swift test`
```

Then:

```sh
cd apps/apple/BitSpringKit && swift test     # the core, the model, the translations
cd apps/apple && xcodegen                     # writes BitSpring.xcodeproj
xcodebuild -project BitSpring.xcodeproj -scheme BitSpring-iOS \
  -destination 'generic/platform=iOS Simulator' build
xcodebuild -project BitSpring.xcodeproj -scheme BitSpring-macOS build
```

or open `BitSpring.xcodeproj` and run either scheme. Simulator builds are arm64 only (the Rust
library has no x86_64 simulator slice).

Debug builds are "BitSpring N" with the bundle identifier `dev.local.hifi.native`: they install
beside the shipping app, and their core keeps its library and settings in folders of their own
(`CoreFolders` follow the identifier), never the user's real ones. The release identifiers
(`app.bitspring.player` for the iPhone and the Mac App Store, `dev.local.hifi` for the Mac
build from the website), signing and entitlements come in a later stage; `project.yml` marks
where.

## Launch arguments

| Argument | What it does |
|---|---|
| `-demo <scene>` | Starts on the stand-in core, which plays nothing and keeps settings in memory only. Scenes: `bitperfect` (192/24 FLAC to a USB DAC), `processed` (44.1/16 upsampled, with an equalizer), `dsd` (DSD128 as DoP), `lossy` (an MP3), `none` (nothing playing), `error` (the DAC unplugged mid-track), `idleerror` (unplugged with nothing loaded), `advance` (the queue couldn't go on to the next track), `empty` (nothing playing, an empty library), `scanning` (the library mid-scan), `upsampled` (44.1 kHz upsampled through the long linear-phase filter), `dsdout` (PCM to DSD128, stepped down to the 5th-order modulator; DSD64 on the iPhone), `levelling` (levelling by album, the library mid-measurement), `convolution` (an impulse response loaded, crossfeed on), `crash` (a crash report waiting), `remote` (the phone remote on, its code shown: the Mac's), `headphones` (AirPods picked: the headphone hint); on the Equalizer tab: `eq` (a ten-band preset playing on the DAC, two more kept), `eqprofile` (a headphone profile from the catalogue playing), `eqbypass` (Compare on), `eqedit` (a band just moved, the preamp set by hand so the curve clips), `eqpick` (the hint taken up: the headphone picker open with the AirPods typed in), `eqimport` (pasted text that is no preset, and the core's refusal); in the Library: `playlists` (a playlist open, one of its files gone; a smart and an empty one beside it), `smartedit` (the rule editor), `pick` (the picker adding a track), `tags` (the tag editor for a compilation, its artists differing), `tagsone` (for one track); on the Lyrics face: `lyrics` (timed words following the music), `lyricsplain` (untimed), `lyricsnone` (none, the online lookup off), `lyricsoffline` (LRCLIB out of reach); the quality check and the rip check, in the Library: `quality` ("Polar Night Suite" checked: upsampled, the library measured), `qgenuine`, `qupsampled`, `qlossy` (from MP3), `qunclear` (one track's report open), `checking` (an album's check under way), `dynamics` (the track list by DR), `rip` (one track differing), `ripverified` (verified, another pressing), `ripunknown` (a disc the database doesn't know), `ripask` (the question before going online), `ripping` (reading the album), `ripoffline` (the database out of reach); the blind test, over the player: `abx` (the equalizer's test, its first trial), `abxfilters` (the long filter against the standard one, a few trials in), `abxresult` (14 of 16), `abxprep` (being prepared), `abxsame` (two identical sides), `abxfiles` (two editions, the Mac's test against another file). Every scene but `empty` has the same dozen albums and three playlists. |
| `-tab <player\|library\|eq\|queue>` | With `-demo`: the tab to start on. |
| `-face <cover\|signal\|lyrics>` | With `-demo`: the player's face. |
| `-language <code>` | With `-demo`: the app's own language setting (`ru`, `ar`, ...). |
| `-libview <albums\|artists\|tracks\|genres>`, `-search <text>` | With `-demo`: the library's section, and a search typed into it. |
| `-libsort <artist\|title\|year\|added>` | With `-demo`: the albums' order. |
| `-ratings YES` | With `-demo`: Settings › Star ratings on (the stars in the lists and on the player). |
| `-album <title>` | That album's page open in the Library tab, once the library is in (with or without `-demo`). |
| `-playlist <name>` | That playlist open in the Library's playlists (with or without `-demo`); `-rules YES` with it opens a smart playlist's rule editor. |
| `-tags <album title>` | The tag editor open for that album, once the library is in (with or without `-demo`). |
| `-sheet <output\|enhancers\|settings\|folders>` | A sheet open at the start (with or without `-demo`); on the Mac the output and Enhancers open as their popovers under the header's keys. |
| `-eqBand <n>`, `-queuePopover YES` | Mac, debug builds: that band selected on the Equalizer; the mini player's queue open. |
| `-scrollTo <part>` | With `-sheet`: the sheet full height, scrolled to that part (Enhancers: `upsampling`, `dsd`, `eq`, `crossfeed`, `level`, `lossy`; Settings: `playback`, `network`, `about`). Without a sheet, on the Equalizer tab (one column): `bands`, `ir`; on an album's page: `checks` (the head's foot, with the checks' keys and findings, and the first tracks). |
| `-libraryFolder <path>` | Real core: that folder into the library (the Mac), unless it is there already. |
| `-open <path>` | Real core: plays this file or folder at the start (repeatable: the queue, in order). On the Mac it needs `-output`. `-paused YES`: the first track loaded and held at its start (nothing is heard). |
| `-output <name>` | Real core: the output to play on, by its name or uid as the list has it; no such output, nothing is opened. |
| `-checkAlbum <title>`, `-report <track>` | Debug builds: that album's quality checked (the command only: nothing plays) and then one track's report open; the verdicts and DR in the log ("BitSpring check:"). |
| `-ripAlbum <title>` | Debug builds: that album's rip check, only if the web UI would offer it (one request to the CUETools Database). |
| `-abx <processing\|filters\|files>` | Debug builds: a blind test of what plays (`-abxVia enhancers`: from the processing sheet's key), or of `-abxA` against `-abxB` with nothing playing; `-abxForce YES` lets the keys work on identical sides (digital silence), `-abxTrials`, `-abxAnswers <n>`, then `-abxEnd close\|tab\|stay` after `-abxEndAfter <s>`; the player's state before, during and after in the log. |
| `-importWebSettingsFrom <folder>` | Debug builds, at a first start (no `ui-settings.json` yet): the web UI's settings taken over from that WebKit store (a `WebsiteData` folder or its `Default`), as a release build takes them from the Tauri app's web view (`WebSettingsImport`). |
| `-snapshot <prefix>` | Mac, debug builds: every few seconds each window (a sheet is one) drawn by the app itself into `<prefix>.<n>.png` and `<prefix>.<n>.layers.png`, for a Mac whose display is asleep or shared (the window server's captures come out blank then; glass and materials come out flat here). |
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
Enhancers and the output as popovers under their keys, its own Settings sheet, the mini player floating
over the foot of the Library and the Equalizer. What follows is the iPhone's and the Duo's.

The library the same way (`LibraryLayout`): where the Library tab has room (at least 700 wide and
500 high: the unfolded Duo, a Mac window) the lists sit on the leading side and the album open
beside them, the gutter on the window's midline on the iPhone (`Midline`); elsewhere one column,
the album pushed over the lists. The album open, the pages pushed, the search and the lists'
settings live in `LibraryStore`, above every layout, so a fold or a resize keeps them; the lists
stay the same views, so they keep their scroll.

The equalizer the same way (`EqArrangement`): one column that scrolls (the presets, the curve at a
usable height, the bands); the curve beside the rest where the space is wide and short (a phone on
its side); the curve and the bands on the leading side, the presets and the convolution on the
other where it is wide and tall (at least 700 by 420: the unfolded Duo, a Mac window), the gutter
on the window's midline on the iPhone. The draft, the band selected, the undo steps and an open
picker live in `EqStore`, so a fold keeps them. On the curve a dot dragged moves its band and holds
the page still; a touch that starts away from the dots scrolls the page; two fingers pinch the
selected band's Q; a double tap adds a band. The curve's maths (`EqMath`) is checked against
numbers the engine computed (`Tests/BitSpringModelTests/Reference`).

The playlists are the library's fifth section: the list on the leading side and the playlist open
beside it where the library has room (as an album), pushed over the list elsewhere. What is open,
a name being typed, the phone's Edit mode, a half-filled rule and the picker live in
`PlaylistStore`; the tag editor's typing in `TagEditor`; so a fold keeps them. The picker, the rule
editor, the paste sheet, the tag editor and the playlists' file panels hang on the whole app
(`LibrarySheets`): they open from any tab. On the Lyrics face timed words follow the position
(run on between polls by a moment at most), the sung line a third of the way down; a tap seeks;
the listener's own scroll is left alone for four seconds; each line runs in its own direction.

The quality check, dynamics and the rip check live on an album's page, under its keys: "Check
quality" (three tracks at a time, its progress in the key, until every track is checked and
measured) and "Verify the rip" (for an album that looks like a CD rip: 16-bit 44.1 kHz stereo
lossless; asked before it goes online), then the findings in a strip ("Rip:", "Quality:", "Dynamic
range:") and the album's own folder with "Don't show this folder". Each track's verdict is a badge
and its DR a figure: at the row's end where the list is at least 520 wide (the badge opens the
report), under the title on a phone (the report from the row's menu, which also checks one track).
The report (QualityDialog.svelte) draws the spectrum in a `Canvas` at the width it gets, its labels
at fixed sizes. What was found lives in `AlbumChecks` and the dynamics in `LibraryStore` (fetched
only when the core's `rev` moves), so a fold, a resize or another album keeps them.

The blind test (AbxDialog.svelte) is a sheet hung on the whole app, its state in `AbxStore`: the
processing sheet's two keys (the processing, the long filter) start it once that sheet has gone,
and on the Mac the quality report's "Blind test against another file". It notes what played, has
the player (`PlayerStore.inBlindTest`: the menus, the letter keys and the media keys leave it alone;
pause, resume and seek from outside act on the test's sound), and every way of closing it (the
close key, a swipe, Esc, music handed over from Finder) stops the test's sound and plays on what
it interrupted from where it was, paused if it was. A fold, a switch of tab or the app going to
the background keep the test; a call or another app taking the audio pauses it. Keys on the Mac
(and with a keyboard): A, B and X by letter or place, 1 and 2 to answer, Space to pause.

The processing sheet (Enhancers) is one column of cards, or two side by side where the sheet is
at least 660 points wide (a Mac window, a large sheet); one layout whose column count changes
(`CardColumns`), so the cards, a choice being sent and the scroll survive a resize.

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
`Tests/BitSpringModelTests/Reference/WebKitStore` is a store WebKit itself wrote (its `probe.swift`
made it).

Test music for the library is digital silence: short FLAC files of `anullsrc`, tagged and with
covers drawn by ffmpeg's test sources, never anyone's real music.
