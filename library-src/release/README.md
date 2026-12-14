# Game Library

> **1.7.0 is the final update.** Game Library is no longer actively developed. Releases stay available and keep working, and the code stays here under the MIT license, so you're welcome to fork it. Issues and pull requests may not get an answer. New Sikarugir engines won't be added to `engines.json` from here on; `python3 enginectl.py upstream` lists them with their checksums if you want to pin one yourself.

A free, native macOS front end for playing Windows games from Steam and the Epic Games Store on Apple Silicon, through a Wine wrapper with Apple's D3DMetal.

It doesn't ship Wine, D3DMetal, Steam or any game. On first launch it downloads Wine (with D3DMetal) from Sikarugir and Steam from Valve; you bring your own legitimately bought games. Game Library launches them with per-game settings and fixes.

The hard part, running Windows games at all, is Wine's and Apple's work (see [Credits](#credits)). Game Library is the part around it: setup, per-game fixes, launching, and telling you what will and won't run. All of its source is here, and releases after 1.6.0 are built from this repository by GitHub Actions, not on someone's Mac.

## What it focuses on

1. **Setup with almost no effort.** One Set Up button gets Wine, D3DMetal and Steam; every download is checked against a pinned SHA-256 before it's used.
2. **Being honest before you download.** Games carry Works / Won't Run / Not Checked labels from your own runs and the public anti-cheat list, and kernel anti-cheat is flagged before you spend 80 GB on it.
3. **Experimenting safely.** Every change to Windows is preceded by an APFS snapshot (a copy-on-write clone, so it costs almost no space), and newer Wine engines can be tried and rolled back.

Everything else (the overlay, per-game graphics settings, session history) is there to support those three.

![F1 23 running on an M5 MacBook Pro at 61 fps, with the performance overlay](docs/images/ingame-f1-23.jpg)

*F1 23 at Silverstone on a 14" M5 MacBook Pro, with Game Library's performance overlay (top right).*

<p>
  <img src="docs/images/f1m24-monaco.jpg" alt="F1 Manager 2024, Monaco" width="32%">
  <img src="docs/images/f1m24-onboard.jpg" alt="F1 Manager 2024 onboard in qualifying" width="32%">
  <img src="docs/images/f1m24-map.jpg" alt="F1 Manager 2024 3D track map at 60 fps" width="32%">
</p>

*F1 Manager 2024 (Epic Games Store), with mods, at Monaco.*

<sub>Game screenshots, cover art and logos belong to their publishers (EA, Codemasters, Frontier, Cyanide and others) and are shown only to illustrate the app. Game Library isn't affiliated with or endorsed by any of them, by Valve or by Epic Games.</sub>

![Game Library home](docs/images/home.png)

<p>
  <img src="docs/images/recently-played.png" alt="Library with compatibility badges" width="49%">
  <img src="docs/images/settings.jpg" alt="Per-game settings" width="49%">
</p>

## What it does

- **One library** for your Steam and Epic games, with play time and cover art. On macOS 26 and later it uses the system's Liquid Glass look: a glass sidebar, a full-width artwork header for the selected game with Play, settings and more, a Continue Playing row and your whole library below. Each game shows whether it Works, Won't Run or hasn't been checked yet, based on your own runs and the anti-cheat list. Older macOS versions get the same layout without the glass.
- **Everything in one window**: Search, Get Games, Downloads, Play Sessions, Save Backups, Storage, Snapshots, Wine Engine and Controller are pages in the sidebar. Downloads lists the Steam and Epic games you own but haven't installed, each labeled by whether anti-cheat will get in the way.
- **Per-game profiles** (`profiles/`): graphics layer (D3DMetal, DXVK or DXMT), frame rate cap, ray tracing on/off, DLSS through MetalFX, Wine registry fixes and game config edits applied at every launch. Profiles for unknown games are created automatically by scanning the game's files (`gamescan.py`).
- **Epic Games** through [Legendary](https://github.com/legendary-gl/legendary) (downloaded when you first need it, checksum checked, run as a separate program). You sign in on Epic's own page and paste the code into the app; it is passed to Legendary and never stored by Game Library.
- **Performance overlay**: fps, frame time, CPU and GPU use, chip and battery temperature and thermal state, drawn over the game window only. Turn it on, move it and resize it in each game's settings.
- **Performance recording** (`perfrec.py`) and **snapshots** of your Wine prefix and game settings (`snapctl.py`) so you can roll back.
- **Play sessions**: every time you play, a summary is saved (average fps, 5% low, chip peak, time spent hot, battery used). **Library → Play Sessions** charts them per game.
- **Thermal guard**: if a session ran hot for a while, the next launch lowers the frame rate cap one step; once a session stays cool, it goes back to your cap. It only changes the cap and says so in the launcher log.
- **Auto-tune** (off by default): tries each sensible cap over a few real sessions and keeps the highest one your Mac holds without running hot.
- **Battery cap** (off by default): a lower frame rate cap for when a game starts on battery. Turn on **Library → Battery Frame Rate Cap**, then pick the cap in each game's settings (Smart features). While it's off, starting on battery changes nothing. The overlay shows battery left and time remaining, and Play Sessions shows how much battery an hour each game uses.
- **Wine engine trials** (**Library → Wine Engine**): try a newer Sikarugir engine without risk. The engines offered are listed with their SHA-256 in [`engines.json`](engines.json), so a file that changes upstream is refused. Windows is snapshotted first and your old engine is kept. Play as usual and the window compares fps, 5% lows and temperatures per game at the same frame rate cap; then keep it or switch back (optionally restoring Windows from the snapshot).
- **Windows runtimes** (each game's settings): checks the DLLs a game imports against what Windows in Wine has, installs Microsoft's Visual C++ runtimes (downloaded from microsoft.com, signing certificate checked) and runs the runtime installers that came with the game, silently. Handy for Epic games, which don't install their own prerequisites.
- **Fix hangs automatically** (each game's settings, on by default): if a game starts but sits idle for 90 seconds, Game Library closes it, turns off ray tracing and MetalFX (then tries Metal 3), saves the change to that game's profile after taking a snapshot, and starts it again, at most twice. Snapshots can undo it.
- **Undo Last Change** (each game's settings): puts a game's settings back to how they were before the last change, and says what it will change first. Pressing it twice redoes the change.
- **Metal HUD** (each game's settings): shows Apple's built-in overlay with frame rate and GPU time. It applies the next time the game starts.
- **Anti-cheat warning before you install**: in **Get Games**, a game with anti-cheat that is known to block or may block asks you to confirm before it installs, and says why. Nothing is worked around.
- **Why it closed** (shown on a game's page when a launch fails or the game closes within a minute): plain-words reasons from the launcher log and what Game Library knows about the game, such as anti-cheat, Denuvo, missing Windows runtimes, Steam never starting it, or a hang the automatic fixes could not clear. The game's page also counts fast closes and fixed hangs.
- **Disk Space** (**Library → Disk Space**): how much room each game, the Wine prefix, the engine, snapshots, save backups and logs take, with a Show button for each. Snapshots share space with your live files, so they are shown as an upper limit and left out of the total.
- **Copy Save Backups to iCloud Drive** (**Library**, off by default): when on, each new save backup is also copied to a Game Library Saves folder in your own iCloud Drive, and old copies are removed to match what you keep locally.
- **Compared by settings** (**Library → Play Sessions**): sessions of 10 minutes or more are grouped by the settings they ran with (graphics layer, ray tracing, MetalFX, frame cap, on battery or plugged in) with average fps, 5% low and the gap to the best group. It is not a fixed benchmark, since the scene differs between sessions.
- **Battery Mode** (**Library** menu, off by default): when a game starts on battery it is capped to its Battery frame rate cap, and, with each game's "Lighter graphics on battery" on, ray tracing and MetalFX are off for that launch. Your saved settings are not changed.
- **Add Launcher to Desktop** (a game's **More** menu): makes a one-click app for that game on your Desktop that starts it through Game Library.
- **Save backups**: before each launch, if your saves changed, they are copied (unchanged files are shared, so backups are small). Restore one from **Library → Save Backups**; the current saves are backed up first.
- **Compatibility labels** from the public [AreWeAntiCheatYet](https://areweanticheatyet.com) list, shown in each game's settings and in **Get Games**, so you know before installing if anti-cheat will block a game. A game is labeled **Works** once it has run for 3 minutes or more on your Mac; if a game closes within a minute of starting, its page says so and points to the launcher log. Game Library checks for a new version each time it opens.
- **Get Games**: search Steam, or list games on your Steam account that aren't installed, and install them through Steam (Steam checks you own them).
- **Shared profiles**: game settings and fixes in this repository's `profiles/` folder can be applied to your copy with **Use Shared Profile**.
- **Controller test** (**Library → Controller Test**): shows whether macOS sees your controller and its live input.
- **Menu bar menu** with your recent games and Quit Steam and Games. Hide it in **Library → Show in Menu Bar**.
- **Updates**: checks this repository's releases once a day; the DMG app can download, verify and install the new version itself. It also tells you when Sikarugir publishes a newer Wine engine, but doesn't install it, because newer engines can break games; it becomes available to try once it's pinned in `engines.json` (`python3 enginectl.py upstream` lists new ones with their hashes).
- **Report a Problem** (Help menu): makes a report with your settings and recent logs, with your name, Mac name, account names, IDs and sign-in tokens taken out, and opens a new GitHub issue for you to paste it into.
- **Desktop launchers** for single games.

## Screenshots

| | |
|---|---|
| ![Downloads](docs/images/downloads.png) | ![Storage](docs/images/storage.png) |
| **Downloads**: games on your Steam and Epic accounts, labeled by whether they'll run | **Storage**: what each game and part of the setup uses |
| ![Snapshots](docs/images/snapshots.png) | ![Wine Engine](docs/images/wine-engine.png) |
| **Snapshots**: a rollback point before every change | **Wine Engine**: try a newer Wine, switch back anytime |
| ![Epic Games](docs/images/epic.png) | |
| **Epic Games**: Epic titles next to your Steam ones | |

## Install (DMG)

1. Download `Game-Library-<version>.dmg` from [Releases](../../releases) and drag **Game Library** into Applications.
2. It isn't notarized (that needs a paid Apple developer account), so macOS blocks it the first time: double-click it, click **Done**, then go to **System Settings → Privacy & Security** and click **Open Anyway**. Only once.
3. Game Library walks you through setup:
   - Apple's free developer tools (macOS asks you to confirm),
   - **Set Up**: downloads Sikarugir's Wine wrapper template (it includes Apple's D3DMetal) and Wine engine from Sikarugir's GitHub releases, checks their checksums, creates Windows inside it and installs Steam silently from Valve (about 350 MB, a couple of minutes),
   - then sign in to Steam or Epic and install games you own.

Everything lives in `~/Games/Game Library`.

Needs an Apple Silicon Mac with macOS 14 or later and about 3 GB free (plus your games).

### Check a download

Releases after 1.6.0 are built by the [Release workflow](.github/workflows/release.yml) from the tagged commit, and GitHub signs a record of which commit and workflow made each DMG. With the [GitHub CLI](https://cli.github.com):

```
gh attestation verify Game-Library-<version>.dmg -R kabir-joshi/mac-game-library
```

It passes only if that exact file came out of this repository's build. Each release also lists the DMG's SHA-256 in `SHA256SUMS.txt`.

## Build from source

1. `xcode-select --install`
2. Put the code where you want your games folder to be, for example `~/Games/GameLibrary`, and run `zsh setup.sh`. It downloads Legendary (checksum verified) and builds `Game Library.app` into `~/Applications`.
3. Open Game Library and click **Set Up**, or put your own Sikarugir wrapper `.app` (with D3DMetal) in the folder.
4. `zsh library-src/make-dmg.sh` builds the DMG, the same command the release workflow runs.

To build only the DMG without setting anything up, a clone and the developer tools are enough:

```
git clone https://github.com/kabir-joshi/mac-game-library.git
cd mac-game-library
zsh library-src/make-dmg.sh
```

Run the tests with `python3 -m unittest discover -s tests -t tests`. They use a throwaway config and folder, never your real setup, and CI runs them on every push and pull request. See [CONTRIBUTING.md](CONTRIBUTING.md) before opening a pull request.

Built-in settings live in `defaults.json`; your own overrides go in the config file below.

The first run writes `~/.config/gamelibrary/config.json` with what it found. Edit it to change names, folders, the bundle ID or Desktop launchers; `config.example.json` shows the fields, and `python3 gamecfg.py show` prints the resolved values and any problems.

## Command line

```
zsh steam.sh help            all commands
zsh steam.sh play APPID      launch a Steam game (or epic-<AppName>)
python3 profilectl.py get APPID
python3 profilectl.py set APPID overlay=true
```

## Sharing a game profile

If you got a game running well, open its settings, check it works, then copy `profiles/<APPID>.json` (Steam app ID, or `epic-<AppName>`) into a pull request. Leave out the `detected`, `bottleneck` and `savedGames` blocks and the `settings` you set for your own Mac; `library-src/export.sh` does this for you. Other people then get it with **Use Shared Profile**.

## Notes and limits

- Games with kernel anti-cheat don't run under Wine; Game Library refuses to launch the ones it detects rather than trying to get around it.
- Exclusive fullscreen in some Unreal Engine games loses mouse clicks under Wine; their profiles switch them to borderless at launch.
- The overlay reads temperatures through a private macOS API (no password needed). Clock speeds, power and voltage need `sudo powermetrics`, so they aren't shown.
- The DMG app is signed ad hoc, not notarized, hence the one-time Open Anyway. Built from source, it isn't blocked.

## Credits

Game Library is a launcher. Running Windows games on a Mac at all is the work of these projects; support them if you can.

- [Wine](https://www.winehq.org): runs Windows programs on macOS. Everything here stands on it.
- [CodeWeavers](https://www.codeweavers.com): pays for a large share of Wine's development, including much of the Mac work. If CrossOver suits you, buying it funds Wine.
- [Sikarugir](https://github.com/Sikarugir-App): the free Wine wrapper and engine builds Game Library sets up.
- [Apple D3DMetal](https://developer.apple.com/games/game-porting-toolkit/): Direct3D-to-Metal translation from the Game Porting Toolkit.
- [Legendary](https://github.com/legendary-gl/legendary): open-source Epic Games client.
- [AreWeAntiCheatYet](https://areweanticheatyet.com): the anti-cheat list behind the compatibility labels (MIT).
- DXVK, DXMT and MoltenVK: the other graphics layers you can pick per game.

## License

Game Library's own code is MIT, see `LICENSE`. That license covers only the code in this repository. Game Library depends on software it doesn't include and whose licenses differ:

- **Wine** is LGPL-2.1. **Legendary** is GPL-3.0 and runs as a separate program.
- **Sikarugir's** wrapper and engines are downloaded from Sikarugir's releases. Not every part of the wrapper is open source; its own terms apply.
- **D3DMetal** is Apple's proprietary software from the Game Porting Toolkit and is covered by Apple's license, not by this one. It reaches your Mac inside Sikarugir's wrapper.
- **Steam**, the **Epic Games** services and every **game** are their owners' software and trademarks.

Game Library downloads these from their publishers when you set it up and doesn't redistribute any of them.
