# Game Library Roadmap

Current release: 1.5.0

## 1.2.4 - Verify what is already shipped
- Done: clean install of the DMG on an empty account, F1 23 run recorded, Works mark.
- Still to test in a real game: quick-close message in the app, RENNSPORT "Skip the Unreal starter".

## 1.3.0 - Fixes problems on its own (released)
- Auto-rescue: a game that starts but sits idle for 90 seconds is closed, ray tracing and MetalFX are turned off (then Metal 3), and it starts again. Seen working correctly (no false alarm) on a real game; not yet seen rescuing a real hang.
- Undo Last Change: puts a game's settings back to before the last change.
- Anti-cheat warning: Get Games asks before installing a game that anti-cheat blocks or may block.
- Metal HUD: per-game toggle for Apple's frame rate and GPU time overlay. Not yet seen on screen in a game.

## 1.4.0 - Know and protect your games (released)
- Crash explainer: plain-words reasons on a failed or fast-closing launch (anti-cheat, Denuvo, missing runtimes, Steam never started it, hang not fixed). Tested against simulated cases; not yet seen after a real crash.
- Run stats: fast closes and fixed hangs counted per game. Play time, last played and size were already on the game page.
- Save backups to iCloud: optional copy of each new backup to your own iCloud Drive. Tested against a temporary folder, not yet against real iCloud Drive.
- Disk space view: what each game and each Game Library folder uses, with a Show button.

## 1.5.0 - Performance and library (released)
- Compared by settings: sessions are grouped by the settings they ran with and compared by average fps and 5% low. A true fixed-scene benchmark is not possible for arbitrary games, so this compares your real sessions.
- Battery Mode: on battery, the frame cap plus (per game) ray tracing and MetalFX off for that launch. The saved settings are not changed. Tested by simulating battery and plugged-in launches; not yet seen on a real unplug.
- Add Launcher to Desktop: a one-click app per game, available in installs from the download as well.
- Auto-import: installed Steam and Epic games already appear in the library with a starter profile, and Get Games lists owned games that are not installed. Games in a second Steam library folder are not found yet.

## 1.6.0 - Sharing and mods
- **Share profile.** Export a profile as JSON with paths and personal data stripped. One-click import. Repo hosts a known-good list, starting with F1 23 (DXR and MetalFX off).
- **Mod toggle.** On/off for UE4SS and similar, per game, with a backup before enabling. Single-player games without anti-cheat only. Uses the per-exe override.
- **Controller check.** Detect a connected controller and warn if the game will not see it.

## Later
- Find games in extra Steam library folders (for example on another drive).

## Engineering, any release
- Automated tests for gamecfg, libraryctl and profilectl, which hold all the logic.
- README troubleshooting section: DXR and MetalFX can hang a game, check them first.
- Keep the DMG check for personal data in make-dmg.sh.

## Not on the roadmap
- F1 25 and any game behind kernel anti-cheat. EA Javelin refuses Wine, and no workaround will be built.
- Paid tools, cracks, repacks, modified game files.

## Release rules
- Back up before changing files.
- Test in the real app before a release.
