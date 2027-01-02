# LosslessCompanion

**English** | [繁體中文](README.zh-TW.md)

![LosslessCompanion](docs/images/splash.png)

LosslessCompanion is a companion player for Apple Music on macOS. It puts your Apple Music playlists and the lossless files on your drive in one window:

- **Songs you have as local files** play in Bit-Perfect exclusive mode straight to your DAC, with an MD5 check after every track.
- **Songs that only exist on Apple Music** are played by Apple Music in the background, and the DAC's sample rate follows each song automatically.
- **Hog mode** sends Apple Music streams into the exclusively held DAC as well. In testing, a whole song came out sample-for-sample identical to the local FLAC, apart from Music's own fade-in at the start.
- **Automatic matching** finds the lossless files on your drive for your Apple Music songs by title, artist, album and length. Uncertain matches are left alone, and you can always pick a file yourself.
- **Complete album pages**: when Apple Music has only part of an album, its songs and the ones on your drive are shown as one album. Songs that exist only as local files are tagged Local Only.
- **Songs played directly in Apple Music** also show up in the play bar, with title, artwork, progress and format.
- **In-app updates**: when there is a new version, a small label appears in the sidebar. Click it to download the version, replace the app and open it again.
- **The inbox**: drop new songs into the Inbox folder inside your music folder. ALAC is converted to FLAC, tagged from Apple Music and filed into the right category automatically.

You can download an installer or build the app yourself. No paid Apple Developer account is needed.

## Download

| System | Installer | Version | Requires |
|---|---|---|---|
| macOS | [LosslessCompanion-0.4.dmg](https://github.com/Talon-Lee/LosslessCompanion/releases/download/mac-v0.4/LosslessCompanion-0.4.dmg) | 0.4 | macOS 26 or later |
| Windows | [LosslessCompanion-0.2.0-Setup.exe](https://github.com/Talon-Lee/LosslessCompanion/releases/download/windows-v0.2.0/LosslessCompanion-0.2.0-Setup.exe) | 0.2.0 | 64-bit Windows 11 |

Neither installer is signed by a developer registered with Apple or Microsoft, so the system warns you the first time:

- **macOS**: open `LosslessCompanion.pkg` in the dmg. When macOS says it was not opened, click Done. Then go to System Settings › Privacy & Security, scroll down to Security and click Open Anyway.
- **Windows**: when SmartScreen appears, click More info, then Run anyway.

The macOS installer puts the app in Applications and can also install the Bridge virtual device that Hog mode needs. See [Installation](#installation).

Notes and SHA-256 checksums for every version are on the [Releases](https://github.com/Talon-Lee/LosslessCompanion/releases) page. The Windows source and guide are on the [`windows` branch](https://github.com/Talon-Lee/LosslessCompanion/tree/windows); the rest of this page is about the Mac app.

## Screenshots

| Home | Playlist and queue |
|---|---|
| ![Home](docs/images/home-en.png) | ![Playlist and queue](docs/images/playlist-queue-en.png) |

| Albums | Player |
|---|---|
| ![Albums](docs/images/albums-en.png) | ![Player](docs/images/player-en.png) |

| Complete album page | Signal path |
|---|---|
| ![Complete album page](docs/images/album-en.png) | ![Signal path](docs/images/signal-path-en.png) |

![Settings](docs/images/settings-en.png)

### Motion

- **Selection**: in the sidebar, settings and queue, the highlight slides to the new row with a soft light following it.
- **Button tips**: rest the pointer on a button in the play bar or player and a tip grows out of it, with its name and shortcut.
- **Player**: when you open it from the play bar, the artwork grows from the bar into the player, and shrinks back when you close it.
- **Signal path**: the panel grows out of the format label at the right of the play bar.
- **Queue**: when the song changes, the list and the light move to the new song together. When you add, remove or drag songs, the other rows make room or close the gap. After clearing, the button turns into Undo in place.
- **Theme and light/dark**: the new colors open as a circle from where you clicked.

Keyboard actions mostly apply at once, without animation. With Reduce Motion turned on in macOS, movement and scaling become a fade or apply at once.

During playback only the parts that change are updated (the status, the VU needles and the waveform). The whole page is not recalculated every second, which keeps long playlists smoother.

## Requirements

- macOS 26 or later (used every day on an Apple Silicon MacBook Air; installing and opening 0.3 was also checked on clean Apple Silicon and Intel Macs, on Intel only with the command line installer)
- The Apple Music app (streaming needs an Apple Music subscription with Lossless enabled in Music's settings)
- An external USB DAC (recommended; the built-in speakers work too)
- Xcode 26, only if you build the app yourself

## Installation

### 1. Install the app

1. Stop any music. Download [LosslessCompanion-0.4.dmg](https://github.com/Talon-Lee/LosslessCompanion/releases/download/mac-v0.4/LosslessCompanion-0.4.dmg), open it and double-click `LosslessCompanion.pkg`.
2. The installer is not notarized by Apple, so macOS blocks it the first time. Click Done, go to System Settings › Privacy & Security, scroll down to Security, click Open Anyway and confirm with your password.
3. Follow the installer. It needs an administrator password and puts the app in Applications.
4. On the way it lists what will be installed. You need LosslessCompanion Bridge only for Hog mode; untick it if you do not want it. You can run the installer again later to add it. Installing the Bridge stops all sound for a few seconds.

**Updating from 0.3 or earlier**: these versions cannot update themselves, so install this one by hand. Quit LosslessCompanion with ⌘Q, then install as above. The old version in Applications is replaced, and your settings and library data stay. The Bridge has not changed since 0.2, so if you already have it you can untick it and the sound will not stop. If your old version is somewhere else, delete it afterwards.

The signature has changed, so macOS will probably ask for the permissions once more; allow all of them. If System Settings shows a permission as on but the app says it is missing, Settings › Support in the app lists the steps.

**Later updates**: from 0.4 on, the app can update itself, see [Automatic updates](#automatic-updates).

You can also build it yourself:

```bash
xcodebuild -project LosslessCompanion.xcodeproj -scheme LosslessCompanion -configuration Release -derivedDataPath /tmp/lc-build build
```

Then copy `/tmp/lc-build/Build/Products/Release/LosslessCompanion.app` to Applications or wherever you like.

Keep `-derivedDataPath` outside your Documents folder. Putting it inside the project has caused disk I/O errors in the build database.

### 2. Install the Bridge virtual device (only for Hog mode)

You only need this device if you want Apple Music streams to hold the DAC exclusively too. Without it, local files still play exclusively and streams play the usual way.

Tick LosslessCompanion Bridge in the installer. You do not have to restart the Mac. Then:

1. Open LosslessCompanion. When it asks for the microphone, click Allow: the app only reads the input side of the Bridge. It never uses a real microphone and saves no audio.
2. Choose your DAC under Settings › Playback and Output › Exclusive Output Device, then check that Hog mode is on under Settings › Apple Music (it is on by default). While a stream plays, the text below Hog mode says "Bridging" and shows the sample rate.

Installing the Bridge does not change your default output, and it never receives alert sounds. Hog mode makes it the default output only while bridging and then switches back to the output you last chose yourself.

**If it does not work**

- **Hog mode is grayed out and says "Install the LosslessCompanion Bridge virtual device first."**: the device is not loaded. Restart the Mac. If that does not help, run the installer again and make sure the Bridge is ticked.
- **It says "The bridge did not start: No microphone permission…"**: turn on LosslessCompanion in System Settings › Privacy & Security › Microphone, then reopen the app.

**To remove the Bridge**, quit LosslessCompanion and run these two lines in Terminal. Enter your Mac login password (nothing appears while you type). All sound stops for a few seconds.

```bash
sudo rm -rf /Library/Audio/Plug-Ins/HAL/LosslessCompanionBridge.driver
```

```bash
sudo killall -9 coreaudiod
```

<details>
<summary>Advanced: build the Bridge yourself</summary>

You do not need this if you used the installer.

1. Open Terminal and install Apple's Command Line Tools. You do not need Xcode. Click Install in the window that appears and wait for it to finish. If it says the tools are already installed, go on to the next step.

   ```bash
   xcode-select --install
   ```

2. Run these three lines in order to download the source code and build the device. It worked if the last line is `built build/LosslessCompanionBridge.driver`. You can ignore the warnings before it.

   ```bash
   git clone https://github.com/Talon-Lee/LosslessCompanion.git
   ```

   ```bash
   cd LosslessCompanion/Driver
   ```

   ```bash
   ./build.sh
   ```

3. Stop any music, then install. You need an administrator account. Enter your Mac login password (nothing appears while you type). All sound stops for a few seconds.

   ```bash
   ./install.sh
   ```

4. Wait a few seconds, then check that the device has loaded. It worked if one line starts with `LOADED`. "LosslessCompanion Bridge" also appears in Audio MIDI Setup.

   ```bash
   swiftc probe.swift -o probe && ./probe
   ```

5. Quit LosslessCompanion with ⌘Q and open it again.

To remove it, run `./uninstall.sh` in the same `Driver` folder.

</details>

See [Driver/README.md](Driver/README.md) for how the device works.

### 3. First launch

The logo appears first, then macOS asks for a few permissions. Allow all of them:

| Permission | Why |
|---|---|
| Control "Music" | Syncing playlists and playing streams |
| Documents folder | Reading your local library (`~/Documents/HI-RES` by default; change it in Settings) |
| Media & Apple Music | Reading the Music library |
| Microphone | Hog mode reads the input side of the Bridge virtual device. No real microphone is used and no audio is saved |
| System audio recording (optional) | "Verify stream samples" checks in the background whether Music's output was changed, and the VU meter and the waveform of streams use it to measure Apple Music's level. No audio is saved |
| Notifications | Shows the new song at the top right when the track changes while the app is in the background |

> **Notes**
> - An app you build yourself is signed ad hoc, so macOS asks again after every rebuild.
> - If the app stays on "Scanning local files", the Documents prompt is usually still waiting for an answer. It may be hidden behind a full-screen app. You can also turn it on in System Settings › Privacy & Security › Files and Folders.
> - Without microphone permission, Hog mode stays off and Apple Music plays the usual way instead of going silent.

Data is stored in `~/Library/Application Support/LosslessCompanionHog`.

## Using the app

### Sidebar

- **Local Library**: Recently Added, Artists, Albums, Songs, Genres, Composers, Compilations, Unmatched, Local Only and Inbox. Grouping matches Apple Music. Songs matched to Music use Music's metadata; the rest use file tags.
- **Apple Music**: the 120 most recently added albums in your Music library, plus all your playlists. When Music has only part of an album and your drive has more of it, the album page lists the whole album and tags the songs that exist only as local files with Local Only.
- **Artist pages**: besides the local albums, “Apple Music Library” lists the artist's albums in your Music library; click one to open its album page. Albums that are also on your drive say “Also on This Mac”. The section is hidden while a format filter is on.
- **Search**: a switch on the results page chooses between Local (files on your drive) and Apple Music (your Music library plus the Apple Music catalog). Both match Traditional and Simplified Chinese. The catalog comes from Apple's public iTunes Search API, so this sends the search text to Apple; its results open in Music. Album, artist, song and playlist pages also have their own search field.
- **The + next to Local Library**: creates a folder playlist. It only remembers the folder, so its contents follow your library.

### Playing

- Double-click a song, or use Play or Shuffle in the page header. A single click selects a song: ↑ and ↓ move the selection, Return plays it and Esc clears it.
- **Playback source**: each playlist can be set to Prefer Local, Local Only or Apple Music Only. Right-click a song to play it from the other source just this once.
- **Repeat**: the repeat button (⌘R) goes through Off, All, Album and One. Album returns to the first song after the last song of the current album and leaves the other songs in the queue alone. "Play Album on Repeat", in the ⋯ menu of an album page and in the right-click menu of an album, starts from the first song.
- Drag the progress bar to seek, and hold Option while dragging to move in finer steps. Local songs show a loudness waveform there once they have been analyzed. Apple Music streams learn theirs as you listen: parts you have not heard yet stay a thin line, and the next time the song plays it is already there (this needs system audio recording permission, except in Hog mode). Right-click the play bar to show or hide the waveform and the VU meter.
- The status next to the volume slider shows the current source (Local or Stream), the format and the output device. Click it to open the signal path.
- When you play a song directly in Apple Music, the play bar, the player and the Dock menu show it too. The app only mirrors it, and Next and Previous are passed to Music. Your earlier queue stays in the queue list so you can go back to it, and songs you add meanwhile start after Music's current song ends.
- To go back a page, press ⌘[, use the side button of the mouse, or swipe with three fingers if your trackpad is set to swipe between pages that way. All shortcuts are listed in Settings › Keyboard Shortcuts.
- Media keys and Control Center: the app takes over during local exclusive playback and leaves them to Apple Music when idle or while showing a song played directly in Music.

### Context menus

- Play Next, Add to Queue
- Go to Local Album, Go to Apple Music Album
- Show in Playlist: jumps from a streamed search result to the playlist that contains it and highlights the song
- Match Local File: choose the local file for an Apple Music song, also from the play bar and the queue. Search by title, or switch to File Locations to type a folder or file name or paste a path, or choose the file in the Finder. A song that is playing is not interrupted; the new file is used the next time it plays
- Organize Files, Merge Albums, Create Folder Playlist, Export (albums)

### Queue

Open it with the list icon at the right of the play bar. It has three sections: Played, Now Playing and Up Next.

- Drag songs in Up Next to reorder them. To remove one, point at it and click ×, or right-click it.
- "Clear Queue" only removes Up Next; the current song keeps playing. The button turns into Undo for 8 seconds, or until the song changes.
- Local songs with the same format are joined into one exclusive session and play gaplessly.

### Player

Click the artwork or title in the play bar, or press ⌘L. It shows only the current song, with its waveform and VU meter, on top of the main window. Press Esc or the close button to dismiss it.

### Signal path

Click the status next to the volume slider in the play bar, and the panel opens from there. Click outside it or press Esc to close it:

- **Local playback**: source format, decoder, output format, whether system mixing is bypassed, device and DAC volume.
- **Apple Music streams**: codec, DAC format, volume, effects, device and interruptions. If anything would change the sound, a yellow warning appears in the play bar.

### Library tools

- **Unmatched**: local files that are not in your Music library. Review them one by one, link them manually, or mark them local-only.
- **Local Only**: unmatched local files with no similar song in your Music library at all (for example rare releases or your own recordings) move out of the review page into their own category, together with anything you marked local-only. Only files with a close candidate stay in Unmatched for review. Marked files can be unmarked from this page. Nothing is split until your Music library has loaded.
- **Format filters**: filter albums, songs and artist pages by Hi-Res, sample rate, bit depth and file type.
- **Organize Files**: preview first, then rename files and write tags from Music's metadata. The audio data does not change by a single bit, and modification dates are kept.
- **Merge Albums**: show an album split across several folders as one, or actually move the files together.
- **Export**: zip the albums on the current page. Audio is not recompressed or converted.
- **Undo**: the last 30 organize and merge operations can be undone from Settings › Review and Organize.

### Inbox

The app creates a folder called 收件匣 (Inbox) inside your music folder (the first local folder in Settings, `~/Documents/HI-RES` by default). Put songs or whole album folders in it and the app will:

1. **Convert**: ALAC m4a files are converted with the built-in `afconvert` to FLAC at the same bit depth, carrying over tags, lyrics and artwork. The FLAC is compared with the original sample by sample, and only an exact match sends the original to the Trash. AAC is lossy, so converting it to FLAC would not improve the sound; it stays as m4a.
2. **Tag**: it looks in your Music library first, then in Apple's public iTunes Search API (this sends the title and artist name). The title, artist and length all have to match.
3. **File**: if the artist already has a folder, the song goes there. A new artist goes into the category for its genre, for example Anime and J-Pop into JPOP, Mandopop into CN & Indie Rock, Classical and Soundtrack into Classical & OST, and everything else into 西洋樂壇. Folders and file names follow the "Artist - Album (Year)/01 - Title" pattern.

Songs that match confidently are filed straight away. Songs that Apple Music cannot find, whose category was guessed, or whose destination already has a file with the same name are listed on the Inbox page in the sidebar, where you can edit the tags and category before filing. Filing is recorded in Organize History and can be undone; undone songs return to the inbox and wait for you to confirm. The inbox is not part of the library, so songs appear in albums and songs only after they are filed.

The inbox workflow is based on the music import steps of [NexTags](https://github.com/lumakes-apps/NexTags).

### Dock menu and notifications

Right-click the app's Dock icon for the current song, Repeat, Play/Pause, Next and Previous, like Apple Music's Dock menu. While the app is in the background, each new song shows a notification with its title, artist, album and artwork; clicking it brings the app back. Turn the notifications off in Settings › Playback and Output.

### Automatic updates

When there is a new version, a small label such as "v0.5 available" appears next to Settings at the bottom left of the sidebar. Click it to see what is new, then click Update and Restart. The app downloads the new version, checks it, replaces itself and opens again.

- **Nothing is updated until you click.** Restarting stops playback and clears the queue, so the app never restarts on its own. Your settings, library data and macOS permissions stay.
- **You can check at any time** with LosslessCompanion › Check for Updates… in the menu bar or in Settings › About. Skip This Version hides a version you do not want.
- **Checking contacts GitHub**, after the app opens and then about every 12 hours. It only reads this project's public list of releases and sends nothing about you or your library. To stop it, turn off Settings › About › Check for Updates Automatically. The app then connects only when you click Check for Updates….
- **Every download is checked** by SHA-256 and signature. A version that is not signed with the same certificate is not installed. If the new version does not open, the old one is put back.
- **Updating replaces the app, not the Bridge.** A few versions may need a new Bridge too. The window then says so and lets you download the installer instead.
- Keep the app in a folder you can change, such as Applications. On a read-only disk, or when it is opened straight from the dmg, you get the installer download instead.

### Settings

Open Settings at the bottom left of the sidebar. The search field finds a setting in any category:

- **Library**: add, remove or rescan music folders, reload all artwork.
- **Appearance & Language**: light/dark, four themes (Default, Moon Haze, Harbor Dawn, Snow Country), Traditional Chinese/English (applies after relaunching).
- **Playback and Output**: exclusive output device, default playback source, keep running in the background after closing the window, song notifications in the background. Each DAC also has its own wait after a sample rate change (raise it if song starts get cut off) and a switch to fix its volume at 100% during playback.
- **Waveform and VU Meter**: show or hide each one, and set the VU meter's reference level.
- **Apple Music**: sync playlists now, show songs played directly in Apple Music (on by default; affects the display only, not sound quality), follow Apple Music Autoplay (when off, Music pauses after the last song in the queue), Hog mode on/off, verify stream samples.
- **Review and Organize**: reviewed matches and Organize History.
- **Keyboard Shortcuts**.
- **Support**: common problems and their fixes. Click a question to open its answer in place, or find it with the search field. The last one, Report a Problem, copies the versions, device and permission states, without personal data.
- **About**.

![Hog mode](docs/images/settings-hog-en.png)

## How Bit-Perfect playback works

### Local files

- The DAC is held exclusively (hog mode) in a non-mixable integer format, so samples go straight to the driver.
- Each playback session runs in a separate helper process, so the DAC is restored even if the app is force-quit.
- After every track the output samples are checked against an MD5, and FLAC files are also checked against their embedded MD5.

### Which device streams play on

Music only plays to the macOS system output. Once you choose a DAC in Settings › Playback and Output, the app therefore makes that DAC (or the Bridge, in Hog mode) the system output while it plays Apple Music. When you stop playback or quit, it switches back to the output you last chose yourself. In Hog mode it waits until Music has been stopped for 10 minutes, or until you change the output.

- If you change the output in System Settings or Control Center during playback, the app remembers your new choice and moves the sound back to the DAC. If the output is taken away more than 3 times in 30 seconds, the app stops trying: the play bar shows the device that is really playing, with a warning, and the app tries again the next time you press play.
- A change you make while paused is left alone until you resume. In Hog mode, changing the output while paused or stopped also releases the DAC right away. After 10 minutes of pause the output is switched back too.
- During playback, sound from other apps comes out of the same DAC.
- If the DAC is not connected, or you chose to follow the system default, the app never changes the system output.

### Apple Music (normal mode)

The DAC's sample rate follows each song. If the DAC is set to fewer bits than a lossless song has, the app switches it to a deeper format; it never lowers the bit depth, and it does not change the format back when you quit. If the DAC refuses, its format stays as it was and the play bar shows a warning. Raising the bit depth has only been tested with a simulated DAC so far, not yet with a real one. macOS converts Music's floating-point output to the DAC's format. That last step is done by the system and cannot be verified by the app.

### Apple Music (Hog mode)

1. Apple Music plays into the LosslessCompanion Bridge virtual device.
2. The app holds the physical DAC exclusively and passes the samples from the Bridge on unchanged.
3. The Bridge's clock follows the DAC, so the two stay phase-locked and no samples are added or dropped. Over 10 minutes the largest error measured was 1 sample.
4. Music's floating-point output differs from the original integers by only a few units in the last place (below about −140 dB). Rounding to the source's bit depth restores the original values exactly.

Measured: Apple Music playing 大風吹 (ALAC 16-bit/44.1 kHz) reached the DAC sample-for-sample identical to the local FLAC, apart from the fade-in at the start. When the next song was 48 kHz/24-bit, the bridge switched automatically.

**Known limitations**

- Music fades in every time you press play, so that short opening never matches the original file.
- If you press play in Music itself, about the first 0.4 seconds go straight to the DAC before the bridge takes over. Songs started from the app do not have this problem.
- While bridging, sounds from other apps are mixed into the Bridge too.
- During local exclusive playback macOS may move the default output to the Bridge, so alert sounds are not heard during that time.
- The app releases the DAC after Music has been stopped for 10 minutes. It does not do so at once because reopening the Bridge takes a few seconds before a song can start. To free the DAC sooner, change the system output, play a local file, turn off Hog mode or quit the app.

## Development

```bash
xcodebuild test -project LosslessCompanion.xcodeproj -scheme LosslessCompanion -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/lc-dd
```

There are more than 1,100 unit tests. Every playback test uses fake transports and never touches Music or an audio device.

```
LosslessCompanion/
  App/          entry point, settings, debug preview and command tools
  Engine/       Bit-Perfect exclusive output, helper processes, Hog mode bridge (StreamBridge.swift)
  Library/      local scanning, artwork, matching, review, file organizing
  AppleMusic/   AppleScript, playlist sync, sample rate switching, stream checks
  Playback/     playback coordinator and transports
  Update/       checks for, downloads and switches to a new version
  UI/           interface
LosslessCompanionTests/   unit tests
Driver/         LosslessCompanion Bridge virtual audio device (adapted from BlackHole)
Installer/      scripts and contents of the dmg
Tools/          measurement tools for clock drift, clock locking, bridging and sample comparison, checkpoint.sh for local backups, and update-test.sh, which tests the automatic update
docs/           documentation images and development notes
```

The interface is written in Traditional Chinese first. English translations are in `LosslessCompanion/Localizable.xcstrings` and permission prompts in `InfoPlist.xcstrings`. Development notes and verification records (in Chinese) are in [docs/DEVELOPMENT.zh-TW.md](docs/DEVELOPMENT.zh-TW.md).

### Measurement tools

Build the tools in `Tools/` with `swiftc -O <name>.swift -o <name>`. The tools that talk to a DAC have its UID at the top of the file; change it to your own device.

| Tool | Purpose |
|---|---|
| `drift` | Measures the clock difference between the Bridge and the DAC (ppm) |
| `clocklock` | Makes the Bridge clock follow the DAC and reports the phase error |
| `bridge` | A standalone bridge that can record the samples sent to the DAC |
| `feed` | Writes a file straight into the Bridge, bypassing Music |
| `compare` | Compares a recording with the original file sample by sample |

## Relationship with LosslessSwitcher

The exclusive output engine and the player card come from [LosslessSwitcher](https://github.com/vincentneo/LosslessSwitcher). This app also handles sample rate switching and detects when Music gets stuck, so you do not need LosslessSwitcher while it is running. If LosslessSwitcher is running, this app leaves stream sample rate switching to it.

## License and credits

This project is licensed under the [GNU General Public License v3.0](LICENSE).

- [LosslessSwitcher](https://github.com/vincentneo/LosslessSwitcher) by Vincent Neo, GPL-3.0: the source of the exclusive output engine and the player card.
- [BlackHole](https://github.com/ExistentialAudio/BlackHole) by Existential Audio, GPL-3.0: the source of the Bridge virtual device. Its original license is in `Driver/LICENSE-BlackHole`.
- [NexTags](https://github.com/lumakes-apps/NexTags), MIT: the inbox's convert, tag and file workflow is based on its import steps.

Powered by Talon and Claude.
