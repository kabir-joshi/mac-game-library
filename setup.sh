#!/bin/zsh
set -e
HERE=${0:A:h}
LGD_VER=0.21.1
LGD_SHA=d87978321dba9cb731fab40c72f0a30bed55baca8b5341ab21024c5733cd837e
LGD_URL="https://github.com/legendary-gl/legendary/releases/download/$LGD_VER/legendary_macOS_arm64"

say() { print -r -- "setup: $*"; }
fail() { print -r -- "setup: $*" >&2; exit 1; }

[[ $(uname -m) == arm64 ]] || fail "needs an Apple Silicon Mac (D3DMetal runs only there)"
major=$(sw_vers -productVersion | cut -d. -f1)
(( major >= 14 )) || fail "needs macOS 14 or later (this is $(sw_vers -productVersion))"
xcrun --find swiftc >/dev/null 2>&1 || fail "needs Apple's command line tools: run  xcode-select --install  then run setup.sh again"

eval "$(/usr/bin/python3 -I "$HERE/gamecfg.py" shell)"
say "config: $CFG_CONFIG"

LGD_DIR="$CFG_TOOLS/legendary-$LGD_VER"
if [[ -x "$LGD_DIR/legendary" ]] && [[ $(shasum -a 256 "$LGD_DIR/legendary" | cut -d' ' -f1) == $LGD_SHA ]]; then
  say "Legendary $LGD_VER already in place"
else
  say "downloading Legendary $LGD_VER (Epic Games support, GPL-3.0, from its GitHub release)"
  mkdir -p "$LGD_DIR"
  tmp="$LGD_DIR/legendary.download"
  curl -fL --proto '=https' -o "$tmp" "$LGD_URL"
  got=$(shasum -a 256 "$tmp" | cut -d' ' -f1)
  if [[ $got != $LGD_SHA ]]; then
    mv "$tmp" "$tmp.bad"
    fail "Legendary download has the wrong checksum ($got); kept as $tmp.bad and not used"
  fi
  chmod 755 "$tmp"; mv "$tmp" "$LGD_DIR/legendary"
  xattr -d com.apple.quarantine "$LGD_DIR/legendary" 2>/dev/null || true
  say "Legendary checksum ok"
fi
ln -sfn "legendary-$LGD_VER/legendary" "$CFG_TOOLS/legendary"

zsh "$HERE/library-src/build.sh"

if (( ${#CFG_PROBLEMS} )); then
  say "built, but the Wine wrapper isn't set up yet:"
  for p in $CFG_PROBLEMS; do print -r -- "  - $p"; done
  say "see README.md, step 2"
else
  say "done: open \"$CFG_LIBRARY_FOLDER/$CFG_LIBRARY_NAME.app\""
fi
