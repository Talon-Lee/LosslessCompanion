# LosslessCompanion

macOS player (SwiftUI, macOS 26) that plays local files bit-perfect and acts as an Apple Music companion. Apple Music audio goes through the `LosslessCompanion Bridge` virtual device (`Driver/`, based on BlackHole) to the DAC in hog mode. Bundle ID `com.talonlee.LosslessCompanionHog`. License GPL-3.0, public repo `Talon-Lee/LosslessCompanion`.

## Layout

- `LosslessCompanion/`: app sources (`App`, `AppleMusic`, `Engine`, `Library`, `Playback`, `UI`, `Update`), `Localizable.xcstrings`.
- `LosslessCompanionTests/`: unit tests.
- `Driver/`: HAL plugin with `build.sh`, `install.sh` (needs sudo; the user runs it in Terminal.app), `uninstall.sh`, `probe`.
- `Tools/`: measurement tools (`bridge`, `clocklock`, `compare`, `drift`, `feed`, `setrate`); build them from the `.swift` files. `update-test.sh` tests in-app updates end to end.
- `docs/DEVELOPMENT.zh-TW.md`: developer notes. `README.md` and `README.zh-TW.md` are the user guides.
- `dist/LosslessCompanion.app`: the installed build the user runs every day (git-ignored).
- `Archive/` and `Backups/`: old versions and dated backups, local only (listed in `.git/info/exclude`). Never edit or build from them.

## Build and test

```bash
xcodebuild test -scheme LosslessCompanion -destination 'platform=macOS' -derivedDataPath /tmp/lc-dd-test
```

```bash
xcodebuild -scheme LosslessCompanion -configuration Release -derivedDataPath /tmp/lc-dd build
```

## Installing a new build into dist/

Ask the user first. The app is their everyday player.

1. Check that Music is not playing (`osascript -e 'tell application "Music" to return player state'`) and that the user is not listening to local files.
2. Quit the app (`osascript -e 'tell application id "com.talonlee.LosslessCompanionHog" to quit'`) and wait with `pgrep -f 'LosslessCompanion.app/Contents/MacOS'` until it and its helpers exit.
3. Back up the current `dist/LosslessCompanion.app`, then copy the Release app into `dist/`.
4. Sign with the local certificate so permissions persist across builds. Ad-hoc signing loses the Documents, Automation and audio capture grants on every build:
   ```bash
   codesign -d --entitlements - --xml dist/LosslessCompanion.app > /tmp/ent.plist
   ```
   ```bash
   codesign --force --options runtime --entitlements /tmp/ent.plist --timestamp=none -s 00952883734BEE0911FC2F206467FEB6074BBD1A dist/LosslessCompanion.app
   ```
   The certificate is "LosslessCompanion Local Signing" in the login keychain. Signing can wait on a keychain prompt; the user should choose 永遠允許. Check `codesign -dr - dist/LosslessCompanion.app` shows `certificate leaf`.
5. Relaunch with `open dist/LosslessCompanion.app`.
6. Check the Dock. If the kept-in-Dock tile has no running dot (a second LosslessCompanion icon appears instead), the Dock missed the swapped bundle: unregister build copies in `/tmp` with `lsregister -u <path>` (lsregister lives in `/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/`; `lsregister -dump` lists them) and run `killall Dock`.

## Releasing (in-app updates)

Installed copies (0.4 and later) update themselves from GitHub releases. A release that breaks one of these rules is ignored or refused by every installed copy. Publish only when the user asks.

- Tag `mac-v<version>`, equal to `MARKETING_VERSION` and higher than the last one. Raise `CURRENT_PROJECT_VERSION` too.
- Asset name `LosslessCompanion-<version>.dmg`, made by `Installer/build.sh <Release app> <output folder>`. It signs with the local certificate by default and checks the finished dmg with the same rules as the app. Never publish a `SIGN_IDENTITY=-` build: it cannot be used for in-app updates.
- The certificate hash is listed in `UpdateVerifier.certificates`. Losing the private key ends in-app updates for every installed copy. To change certificates, first ship a version that lists both and is still signed with the old one.
- Notes: English first, then `## 繁體中文`. Text between `<!-- lc:web-only -->` and `<!-- /lc:web-only -->` is not shown in the app. Add `<!-- lc:needs-installer -->` when the Bridge must be replaced too; the app then offers the installer instead of updating itself.
- After changing anything in `LosslessCompanion/Update/` or `Installer/`, run `Tools/update-test.sh` (`list` shows the scenarios). It uses test copies only.

## Automatic checkpoints and backups

A Claude Code hook (`UserPromptSubmit` in `.claude/settings.local.json`, this Mac only) runs `Tools/checkpoint.sh` before each prompt is handled. It never changes the working tree, the index, `HEAD` or `main`, and it never deletes old checkpoints or backups.

- Checkpoint: if any file changed, all files git does not ignore are saved as a commit under `refs/checkpoints/<YYYYMMDD-HHMMSS>`. Normal pushes do not send these; never use `git push --mirror`.
- Backup: if `dist/LosslessCompanion.app` changed since the last automatic backup, it is archived to `Backups/dist-LosslessCompanion-<timestamp>-auto.tar.gz`.
- `Tools/checkpoint.sh list` lists both. `Tools/checkpoint.sh restore-help [name]` prints the restore commands and changes nothing.
- If its line says `FAILED`, tell the user before editing anything.
- The hook saves the state before a prompt's work, so the last changes of a session are saved at the next prompt. Working without the hook (for example, editing through folder access), run `Tools/checkpoint.sh` by hand before the first edit.
- These do not replace the named backup in the install steps above.

## Conventions

- Before designing or changing any UI, icon, image, chart or page, read `docs/美學設計.md` and follow it; it is the user's template for all visual work. Update it when a rule or a listed gap changes.
- The skills in `.claude/skills/` (`apple-design`, `emil-design-eng`, `review-animations`, `write-swift`; local only, see `SOURCE.md` there) are for motion and interaction detail, and for Swift. Where they disagree with `docs/美學設計.md`, `docs/美學設計.md` wins.
- Use `Theme.ink` / `Theme.secondaryInk` instead of `Color.primary` / `Color.secondary`; tune theme colors only in `ColorTheme.palette(isDark:)` (`UI/Theme.swift`).
- Edit `Localizable.xcstrings` with a JSON round trip (`json.dumps(indent=2, ensure_ascii=False, separators=(',', ': '))`, sorted keys, no trailing newline). Do not let Xcode sync strings; it reformats the whole file.
- Off-screen previews: debug builds read `LC_PREVIEW*` environment variables (see `App/PreviewHarness.swift`). Use `CFFIXED_USER_HOME` for an isolated home, but note it does not isolate UserDefaults.
- Commit and push only when the user asks. Local "Checkpoint: …" commits on `main` are the user's convention.
