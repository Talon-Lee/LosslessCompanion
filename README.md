# Lossless Companion for Windows

**English** | [繁體中文](README.zh-TW.md)

![Lossless Companion](docs/images/splash.png)

A companion player for Apple Music on Windows. It puts your Apple Music playlists and the lossless files on your drive in one window and in one queue:

- **Songs you have as local files** play in WASAPI exclusive mode straight to your DAC, in the format of the file and without the Windows mixer. Songs of the same format follow each other without a gap.
- **Songs that only exist on Apple Music** are played by the Apple Music app in the background. With [AMExclusive](https://github.com/AntiOblivionis/AMExclusive) they reach the DAC in exclusive mode as well.
- **Matching** finds out which of your files are in your Apple Music library, across Traditional and Simplified Chinese, different spellings and different editions.

This branch is the Windows app. The Mac app is on the [`main`](https://github.com/Talon-Lee/LosslessCompanion/tree/main) branch.

## Screenshots

The library in these pictures is made up.

| Home | Playlist and queue |
|---|---|
| ![Home](docs/images/home-en.jpg) | ![Playlist and queue](docs/images/playlist-queue-en.jpg) |

| Albums | Player |
|---|---|
| ![Albums](docs/images/albums-en.jpg) | ![Player](docs/images/player-en.jpg) |

## Requirements

- Windows 11, 64-bit. Windows 10 from version 2004 on should work but has not been tried.
- For streaming: the Apple Music app from the Microsoft Store and a subscription
- For exclusive output of streams: [AMExclusive](https://github.com/AntiOblivionis/AMExclusive/releases)
- An external USB DAC (recommended; any output device works)

## Installation

1. Download `LosslessCompanion-<version>-Setup.exe` from [Releases](https://github.com/Talon-Lee/LosslessCompanion/releases) and run it. It installs for your user only and needs no administrator rights.
2. The setup is not signed, so Windows SmartScreen may warn about an unknown publisher. The release notes give the SHA-256 of the file, so that you can check your download with `Get-FileHash`.
3. Later versions install themselves: the app looks for a new release on GitHub, checks its SHA-256 and sets it up when you quit, or at once with the button in Settings. You can turn this off there.
4. On the first start, add the folder with your music. Your Apple Music library is read from the Apple Music app's own database and never changed.

For lossless streams, set these in Apple Music under Settings › Playback:

| Setting | Value | Why |
|---|---|---|
| Lossless audio | On, streaming at Hi-Res Lossless | Otherwise streams are AAC 256 kbps |
| Dolby Atmos | Off | In exclusive mode on a stereo DAC, Apple Music skips Atmos songs |
| Sound Check | Off | It changes the volume of the samples |

Settings, matches and caches are in `%LOCALAPPDATA%\LosslessCompanion`. Uninstalling keeps them.

## Using the app

- Double-click a song to play it, or use Play or Shuffle at the top of a page. Each playlist can prefer local files, use only local files or use only Apple Music.
- **Songs you start in Apple Music itself** appear in the play bar too, and next, previous and pause work on them. You can turn this off in Settings.
- **Queue**: the list icon at the right of the play bar. Local and streamed songs can be mixed in any order.
- **Player**: click the artwork or the title in the play bar, or press Ctrl+L.
- **VU meter**: shows local files as they play. For an exclusive stream it needs the changed AMExclusive described below; without that it follows the matched local file, if there is one.
- **Task bar**: right-click the button of the app to play, pause, skip or quit.
- **Signal path**: click the format next to the volume slider to see every step between the file and the DAC.
- **Unmatched** lists files that have a similar song in your Apple Music library, for you to decide. **Local Only** has those without one. When a song has no match, right-click it to choose its file by title, artist or location.
- **Search** covers your files, your Apple Music library and the Apple Music catalog. For the catalog the search text goes to Apple's public iTunes Search API.
- Four themes, light and dark, in Traditional Chinese or English. All shortcuts are in Settings › Keyboard Shortcuts.

Local files can be FLAC, ALAC, WAV, AIFF or CAF. Lossy files are hidden.

## Exclusive streams and AMExclusive

AMExclusive is a separate project by AntiOblivionis and is not part of the setup. Lossless Companion talks to it so that the DAC can pass between local files and streams.

The app works best with a changed AMExclusive. The change is in [`amexclusive/pause-release.patch`](amexclusive/pause-release.patch), on top of its commit 34099a9 (1.93):

- The DAC is given back as soon as Lossless Companion asks for it.
- A stream stops exactly between two songs when a local file is next.
- A stream goes on without repeating or skipping music after a pause.
- When another stream is next in the queue, the song that Apple Music would play next by itself is not heard.
- The level of what goes to the DAC is reported, for the VU meter. The samples are only measured, never changed.

With the released AMExclusive versions the app works too, but changing from a stream to a local file takes a few seconds, some music may repeat or be left out after a pause, and the next song of Apple Music can be heard for a moment before the one of the queue.

## What has been tested

On one PC with Windows 11, one USB DAC (CS43198) and Apple Music 1.7.3.59, with an earlier version of the app and the change on top of AMExclusive 184a595:

- Lossless streams of 16-bit/44.1 kHz and 24-bit/44.1, 48, 88.2 and 96 kHz reached the exclusive output unchanged and in their own format.
- The change between a local file and a stream took 0.16 seconds or less, in both directions. Albums played on without a stop of the DAC.

On the same PC with the change on top of AMExclusive 1.93: 16-bit/44.1 kHz and 24-bit/44.1 and 48 kHz streams reached the exclusive output in their own format, without gaps, also after jumps, pauses and a change to a local file.

Only tested against a simulated DAC and a simulated Apple Music so far: the VU meter for streams, and keeping Apple Music's own next song silent.

Not tested: streams of 176.4 and 192 kHz, media keys, other DACs.

**Known limitations**

- The Mac app's inbox, file organizing and tag writing are not included.
- Library entries without an Apple Music catalog ID cannot be started from the app.
- Apple Music for Windows has no interface for other programs. Lossless Companion starts songs through its window, which is invisible meanwhile and minimised afterwards. You can open it from the taskbar at any time.

## Building

Works on Linux; the scripts expect the .NET 10 SDK, `g++`, `mingw-w64`, `nasm` and NSIS.

```bash
native/ffmpeg.sh linux      # FFmpeg, only the audio decoders; fetches the source
native/ffmpeg.sh win64
native/build.sh             # the audio engine: lcaudio.dll, and liblcaudio.so for the tests
dotnet test tests
./build.sh                  # out/LosslessCompanion and out/LosslessCompanion-<version>-Setup.exe
```

| Folder | |
|---|---|
| `native/` | audio engine in C++: decoding, WASAPI output, tags |
| `src/Core` | library, matching, queue, Apple Music database, AMExclusive's pipe |
| `src/App` | interface (Avalonia); `src/App/Windows` is what only Windows has |
| `setup/` | setup program and the licences of what is built in |
| `amexclusive/` | the change to AMExclusive |
| `tools/` | `Check` tries out one part at a time on a PC, and `Check import` brings the matches you made in the Mac app over; `demo.py` makes the library in the screenshots |

`LC_DATA` puts settings and caches into another folder. The pictures above come from the app itself, without Windows: `python3 tools/demo.py /tmp/demo`, then
`LC_DATA=/tmp/demo/data dotnet run --project src/App -f net10.0 -- size=1440x900 go=Albums shot=albums.png`.

## License and credits

[GNU General Public License v3.0](LICENSE), like the Mac app.

- [FFmpeg](https://ffmpeg.org), LGPL-2.1 or later: decoding, linked into `lcaudio.dll`
- [AMExclusive](https://github.com/AntiOblivionis/AMExclusive), MIT: exclusive output inside Apple Music. The patch in `amexclusive/` is under the same licence.
- [Avalonia](https://avaloniaui.net), SkiaSharp, .NET and Fluent System Icons, MIT; [OpenCC](https://github.com/BYVoid/OpenCC), Apache-2.0

All licence texts are in `setup/licenses` and are installed with the app. Apple Music is a trademark of Apple Inc.; this project is not affiliated with Apple.

Powered by Talon and Claude.
