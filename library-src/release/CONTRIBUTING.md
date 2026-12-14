# Contributing

Thanks for looking. This is a small project, so the rules are short.

## Before you start

- Open an issue first for anything bigger than a small fix, so we can agree on the approach.
- Only legitimately owned games. No cracks, repacks, modified game files, or anything that gets around anti-cheat. Pull requests that do are closed.
- Never paste credentials, tokens, `epic/legendary/user.json`, or full Steam logs with your account name into an issue. **Help → Report a Problem** makes a report with those removed.

## How changes land

1. Branch from `main` (`fix/…`, `feature/…`).
2. Make the change, with a test when it changes behaviour.
3. Run the tests: `python3 -m unittest discover -s tests -t tests`.
4. Open a pull request against `main`. CI runs the tests and builds the app on macOS.
5. Someone reviews it, then it's merged. Nothing goes to `main` directly.

## Code

- Python scripts are run with `/usr/bin/python3 -I` and use only the standard library.
- Built-in settings belong in `defaults.json`, not in code. Engines are added to `engines.json` with their SHA-256; `python3 enginectl.py upstream` lists new ones.
- Scripts must only touch Game Library's own Wine: match processes through `steamlib.sh` / `winproc.py`, never with a bare `pgrep`/`pkill` on a Windows program name.
- Don't leave settings in the login session: anything set with `launchctl setenv` is cleared again (`clear_env`).
- Swift targets macOS 14; newer APIs go behind `#available`.

## Game profiles

Profiles in `profiles/` are JSON. A new one should say what it fixes and on which Mac and engine it was tested.
