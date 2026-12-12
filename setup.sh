#!/bin/zsh
set -e
HERE=${0:A:h}

say() { print -r -- "setup: $*"; }
fail() { print -r -- "setup: $*" >&2; exit 1; }

[[ $(uname -m) == arm64 ]] || fail "needs an Apple Silicon Mac (D3DMetal runs only there)"
major=$(sw_vers -productVersion | cut -d. -f1)
(( major >= 14 )) || fail "needs macOS 14 or later (this is $(sw_vers -productVersion))"
xcrun --find swiftc >/dev/null 2>&1 || fail "needs Apple's command line tools: run  xcode-select --install  then run setup.sh again"

eval "$(/usr/bin/python3 -I "$HERE/gamecfg.py" shell)"
say "config: $CFG_CONFIG"

/usr/bin/python3 -I "$HERE/wrapperctl.py" legendary >/dev/null || fail "couldn't download Legendary (Epic support); see the message above"
say "Legendary ok (checksum checked)"

zsh "$HERE/library-src/build.sh"

if (( ${#CFG_PROBLEMS} )); then
  say "built, but the Wine wrapper isn't set up yet:"
  for p in $CFG_PROBLEMS; do print -r -- "  - $p"; done
  say "open Game Library: it can set up Wine, Windows and Steam for you (Set Up button), or see README.md"
else
  say "done: open \"$CFG_LIBRARY_FOLDER/$CFG_LIBRARY_NAME.app\""
fi
