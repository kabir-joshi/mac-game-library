# Game Library

A free, native macOS front end for playing Windows games from Steam and the Epic Games Store on Apple Silicon, through a Wine wrapper with Apple's D3DMetal.

It does not include Wine, D3DMetal, Steam or any game. You bring a Wine wrapper and your own legitimately bought games; Game Library launches them with per-game settings and fixes.

## What it does

- **One library** for your Steam and Epic games, with Play buttons, play time and cover art.
- **Per-game profiles** (`profiles/`): graphics layer (D3DMetal, DXVK or DXMT), frame rate cap, ray tracing on/off, DLSS through MetalFX, Wine registry fixes and game config edits applied at every launch. Profiles for unknown games are created automatically by scanning the game's files (`gamescan.py`).
- **Epic Games** through [Legendary](https://github.com/legendary-gl/legendary) (downloaded by `setup.sh`, run as a separate program). You sign in on Epic's own page and paste the code into the app; it is passed to Legendary and never stored by Game Library.
- **Performance overlay**: fps, frame time, CPU and GPU use, chip and battery temperature and thermal state, drawn over the game window only. Turn it on, move it and resize it in each game's settings.
- **Performance recording** (`perfrec.py`) and **snapshots** of your Wine prefix and game settings (`snapctl.py`) so you can roll back.
- **Desktop launchers** for single games.

## Requirements

- An Apple Silicon Mac with macOS 14 or later (the overlay's frame rate reading needs a recent macOS; everything else works without it).
- Apple's command line tools: `xcode-select --install`.
- A Wine wrapper `.app` with D3DMetal, for example one made with [Sikarugir](https://github.com/Sikarugir-App/Sikarugir). D3DMetal comes from Apple's Game Porting Toolkit, which Apple licenses separately: download it yourself from Apple; this project can't ship it.

## Setup

1. **Get the code** and put it in the folder where your wrapper will live, for example `~/Games/GameLibrary`.
2. **Put your Wine wrapper** (`Something.app`, containing `Contents/SharedSupport/prefix`) in that same folder, with Steam installed inside it if you use Steam. If there is exactly one wrapper there, it is found automatically.
3. **Run setup:**
   ```
   zsh setup.sh
   ```
   It checks your Mac, downloads Legendary (checksum verified), and builds `Game Library.app` into `~/Applications`.
4. Open **Game Library**.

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
- Apps are built and signed locally (ad hoc), so Gatekeeper doesn't block them.

## License

MIT, see `LICENSE`. Legendary is GPL-3.0 and is downloaded and run as a separate program, not included here. Wine, D3DMetal, Steam and games have their own licenses.
