<a href="https://bitspring.app">
  <img src=".github/readme/banner.png" alt="BitSpring. Bit for bit: a free, bit-perfect music player for Mac, Windows, Linux and Android" width="100%">
</a>

<p align="center">
  <a href="https://bitspring.app/download/"><b>Download</b></a>
  &nbsp;&nbsp;|&nbsp;&nbsp;
  <a href="https://bitspring.app">Website</a>
  &nbsp;&nbsp;|&nbsp;&nbsp;
  <a href="https://github.com/crash2bash/bitspring/releases">What's new</a>
  &nbsp;&nbsp;|&nbsp;&nbsp;
  <a href="https://discord.gg/qgATVwMPXg">Discord</a>
  &nbsp;&nbsp;|&nbsp;&nbsp;
  <a href="#building">Build from source</a>
</p>

<p align="center">
  <a href="https://github.com/crash2bash/bitspring/releases/latest"><img alt="Latest release" src="https://img.shields.io/github/v/release/crash2bash/bitspring?style=flat-square&label=release&labelColor=16232a&color=c9a45c"></a>
  <img alt="macOS, Windows, Linux, Android" src="https://img.shields.io/badge/runs_on-macOS_%7C_Windows_%7C_Linux_%7C_Android-2b414c?style=flat-square&labelColor=16232a">
  <a href="LICENSE"><img alt="GPLv3 license" src="https://img.shields.io/github/license/crash2bash/bitspring?style=flat-square&labelColor=16232a&color=2b414c"></a>
  <img alt="Written in Rust" src="https://img.shields.io/badge/engine-Rust-2b414c?style=flat-square&logo=rust&logoColor=e8edea&labelColor=16232a">
  <a href="https://discord.gg/qgATVwMPXg"><img alt="Discord" src="https://img.shields.io/badge/chat-Discord-2b414c?style=flat-square&logo=discord&logoColor=e8edea&labelColor=16232a"></a>
</p>

BitSpring is a free, open-source music player that sends your DAC exactly what is in the file: no
resampling, no system mixer, no surprises. EQ, crossfeed and upsampling are there when you want
them, and off means bit-perfect again.

<img src=".github/readme/hero.png" alt="BitSpring on a Mac and on an Android phone: the queue, the track playing, and the Bit-perfect indicator with the signal path from the file to the headphones" width="100%">

## What it does

- **Bit-perfect by default.** The player takes the DAC for itself: exclusive (hog) mode with
  integer output on the Mac, WASAPI Exclusive on Windows, the bit-perfect USB path on Android 14
  and later, and ALSA straight to the sound card on Linux.
- **Every track at its own sample rate**, from CD to 768 kHz, with gapless playback. If the DAC
  can't do a rate, the player resamples carefully and says so.
- **The formats you have:** FLAC, ALAC, WAV, AIFF, CAF, MKA, APE, WavPack, TTA, MP3, AAC, Ogg
  Vorbis and Opus. DSD (DSF, DFF, SACD ISO) plays natively over DoP, or as PCM if the DAC can't
  take it.
- **Sound shaping when you ask for it:** parametric EQ with AutoEQ headphone profiles and Equalizer
  APO / EasyEffects import, crossfeed, and upsampling to 192, 384 or 768 kHz. Turn any of them on
  and the indicator switches from *Bit-perfect* to *Processing* and lists what is being done.
- **Upsampling filters of your choice:** the standard one, or a long linear-phase or
  minimum-phase filter of 64 thousand or a million taps (150 dB down from the recording's own
  limit, a transition under 1 Hz wide), or a short apodizing one. If the processor can't keep up,
  the player moves to a shorter filter and says so.
- **PCM to DSD on the fly:** any file can go to the DAC as DSD64, DSD128 or DSD256 over DoP,
  made by a 5th- or 7th-order sigma-delta modulator (119 dB of signal-to-noise in the audio band
  at DSD64 with the seventh order, 160 dB at DSD256). The equalizer and the rest of the processing
  run ahead of the modulator. Off by default; if the processor can't keep up, the player moves to
  a lighter setting and says so.
- **Every output has its own sound:** the equalizer, crossfeed, upsampling and the rest are kept
  per output device, so the correction made for the headphones on the DAC doesn't play on the
  speakers or on a device plugged in for the first time. A new output starts bit-perfect; for
  Bluetooth headphones the player knows, it offers their correction profiles.
- **Volume levelling** by track or by album: one fixed gain per track towards −18 LUFS, nothing
  compressed. The player reads ReplayGain tags, measures the files that have none (EBU R128), and
  can write the result into their tags. Off by default.
- **Crossfade between albums:** in a playlist or a shuffled queue, the end of a track can fade
  out under the start of the next, for 2 to 12 seconds. The next track of the same album still
  follows gapless, and only the seconds of the overlap are mixed. Off by default.
- **What is really in the file.** The quality check looks at a file's spectrum and tells you when
  "hi-res" is really a CD or an MP3 inside a bigger file. It also measures the dynamic range (DR
  and loudness range), and for an album ripped from CD it can compare the audio with other
  people's rips of the same disc in the CUETools Database.
- **Blind test (ABX).** Do you hear the hi-res edition, the equalizer, or the long upsampling
  filter? The player lines the two up, matches their loudness, switches without telling which is
  which, and gives the odds that you were guessing.
- **Local API** for Home Assistant, a Stream Deck or your own scripts, on the same local server
  as the phone remote: off until you switch it on. See [docs/api.md](docs/api.md).
- **Nothing to sign up for:** no account, no ads, no in-app purchases, nothing collected.

<table>
  <tr>
    <td width="50%"><img src=".github/readme/screens/library-glass.webp" alt="Library: albums with their bit depth and sample rate"></td>
    <td width="50%"><img src=".github/readme/screens/eq-glass.webp" alt="Equalizer: a six-band parametric EQ curve for planar headphones"></td>
  </tr>
  <tr>
    <td align="center">Library, with each album's bit depth and sample rate</td>
    <td align="center">Equalizer on: the indicator turns violet and reads <i>Processing</i></td>
  </tr>
</table>

## Download

| Platform | Get it |
| --- | --- |
| **Mac**, Apple Silicon and Intel | [BitSpring-mac.dmg](https://bitspring.app/download/#mac) |
| **Windows** 10 and 11 | [Microsoft Store](https://apps.microsoft.com/detail/9NDVJBXLSHVM) (no Qobuz or TIDAL) or [BitSpring-windows-setup.exe](https://bitspring.app/download/#windows) |
| **Linux**, any distribution | [AppImage or .deb](https://bitspring.app/download/#linux) (the AppImage updates itself; the .deb is for Ubuntu, Debian and Mint) |
| **Android** 9 and later | [Google Play](https://play.google.com/store/apps/details?id=app.bitspring.player) (no Qobuz or TIDAL) or [BitSpring-android.apk](https://bitspring.app/download/#android), which also reads DSD, SACD images, CUE sheets and zip or rar archives from the phone's storage |
| **iPhone** | [App Store](https://apps.apple.com/app/id6841891518) (free; no Qobuz or TIDAL) |

Install notes for each platform are at [bitspring.app/download](https://bitspring.app/download/).
Each platform has versions of its own; [RELEASING.md](RELEASING.md) explains the numbering.

## Community

Ask for help, share how BitSpring works with your DAC, try betas and vote for what comes next on
the [BitSpring Discord](https://discord.gg/qgATVwMPXg). Bugs are welcome there or in
[GitHub Issues](https://github.com/crash2bash/bitspring/issues).

## Building

Needs Rust and Node.js. From `apps/desktop`:

```sh
npm ci
npx tauri dev                 # run the desktop app
npx tauri build               # installer for this computer
npm run build:appstore        # Mac App Store build (sandboxed, no streaming or self-update)
```

<details>
<summary><b>What's where</b></summary>

- `crates/engine`: the audio engine (decoding, DSP, CoreAudio / WASAPI / AAudio / ALSA / iOS output)
- `crates/streaming`: Qobuz and TIDAL (website builds only)
- `crates/cli`: a command-line player for testing the engine
- `apps/desktop`: the app (Tauri 2 + Svelte 5) for Mac, Windows, Linux, iPhone and Android
- `apps/website`: the website
- `.github/readme`: the images on this page and the HTML they are rendered from

</details>

## License

BitSpring player is licensed under the [GNU General Public License, version 3 only](LICENSE).
Versions already distributed under MIT may still be used under those terms. [NOTICE](NOTICE)
preserves the original copyright and license notices, and adds a permission to combine the
player with Google's In-App Review library, as the Google Play build does. Third-party
components retain their own licenses. The separate website source is licensed under [MIT](apps/website/LICENSE).
