# Game Library

A free, native macOS front end for playing Windows games from Steam and the Epic Games Store on Apple Silicon, through a Wine wrapper with Apple's D3DMetal.

It doesn't ship Wine, D3DMetal, Steam or any game. On first launch it downloads Wine (with D3DMetal) from Sikarugir and Steam from Valve; you bring your own legitimately bought games. Game Library launches them with per-game settings and fixes.

## What it does

- **One library** for your Steam and Epic games, with Play buttons, play time and cover art.
- **Per-game profiles** (`profiles/`): graphics layer (D3DMetal, DXVK or DXMT), frame rate cap, ray tracing on/off, DLSS through MetalFX, Wine registry fixes and game config edits applied at every launch. Profiles for unknown games are created automatically by scanning the game's files (`gamescan.py`).
- **Epic Games** through [Legendary](https://github.com/legendary-gl/legendary) (downloaded when you first need it, checksum checked, run as a separate program). You sign in on Epic's own page and paste the code into the app; it is passed to Legendary and never stored by Game Library.
- **Performance overlay**: fps, frame time, CPU and GPU use, chip and battery temperature and thermal state, drawn over the game window only. Turn it on, move it and resize it in each game's settings.
- **Performance recording** (`perfrec.py`) and **snapshots** of your Wine prefix and game settings (`snapctl.py`) so you can roll back.
- **Desktop launchers** for single games.

## Install (DMG)

1. Download `Game-Library-<version>.dmg` from [Releases](../../releases) and drag **Game Library** into Applications.
2. It isn't notarized (that needs a paid Apple developer account), so macOS blocks it the first time: double-click it, click **Done**, then go to **System Settings → Privacy & Security** and click **Open Anyway**. Only once.
3. Game Library walks you through setup:
   - Apple's free developer tools (macOS asks you to confirm),
   - **Set Up**: downloads Sikarugir's Wine wrapper template (it includes Apple's D3DMetal) and Wine engine from Sikarugir's GitHub releases, checks their checksums, creates Windows inside it and installs Steam silently from Valve (about 350 MB, a couple of minutes),
   - then sign in to Steam or Epic and install games you own.

Everything lives in `~/Games/Game Library`.

Needs an Apple Silicon Mac with macOS 14 or later and about 3 GB free (plus your games).

## Build from source

1. `xcode-select --install`
2. Put the code where you want your games folder to be, for example `~/Games/GameLibrary`, and run `zsh setup.sh`. It downloads Legendary (checksum verified) and builds `Game Library.app` into `~/Applications`.
3. Open Game Library and click **Set Up**, or put your own Sikarugir wrapper `.app` (with D3DMetal) in the folder.
4. `zsh library-src/make-dmg.sh` builds the DMG.

The first run writes `~/.config/gamelibrary/config.json` with what it found. Edit it to change names, folders, the bundle ID or Desktop launchers; `config.example.json` shows the fields, and `python3 gamecfg.py show` prints the resolved values and any problems.

## Command line

```
zsh steam.sh help            all commands
zsh steam.sh play APPID      launch a Steam game (or epic-<AppName>)
python3 profilectl.py get APPID
python3 profilectl.py set APPID overlay=true
```

## Notes and limits

- Games with kernel anti-cheat don't run under Wine; Game Library refuses to launch the ones it detects rather than trying to get around it.
- Exclusive fullscreen in some Unreal Engine games loses mouse clicks under Wine; their profiles switch them to borderless at launch.
- The overlay reads temperatures through a private macOS API (no password needed). Clock speeds, power and voltage need `sudo powermetrics`, so they aren't shown.
- The DMG app is signed ad hoc, not notarized, hence the one-time Open Anyway. Built from source, it isn't blocked.

## License

MIT, see `LICENSE`. Legendary is GPL-3.0 and is downloaded and run as a separate program, not included here. Wine, Sikarugir, D3DMetal (Apple), Steam and games have their own licenses; Game Library downloads them from their publishers and doesn't redistribute them.
