#!/bin/zsh
set -e
HERE=${0:A:h}
ROOT=${HERE:h}
DEST=${1:?usage: export.sh DEST_FOLDER}
DEST=${DEST:A}
[[ $DEST != $ROOT && $DEST != $ROOT/* || $DEST == $ROOT/release* || $DEST == $ROOT/library-src/build/* ]] || { print -r -- "export.sh: pick a folder outside $ROOT (or under $ROOT/release)" >&2; exit 2; }
if [[ -e $DEST && -n "$(ls -A "$DEST" | grep -v '^\.git$')" ]]; then
  print -r -- "export.sh: $DEST is not empty; give an empty or new folder" >&2; exit 2
fi
mkdir -p "$DEST/library-src" "$DEST/profiles"
cp "$ROOT"/{gamecfg,gamescan,profilectl,epicctl,perfrec,snapctl,wrapperctl,sessionctl,savectl,libraryctl,reportctl,updatectl,runtimectl,enginectl,rescuectl,diskctl,launcherctl,winproc}.py "$ROOT"/{steam,steamlib,setup}.sh "$ROOT"/{defaults,engines}.json "$ROOT/VERSION" "$DEST/"
cp "$HERE"/*.swift "$HERE"/build.sh "$HERE"/export.sh "$HERE"/make-dmg.sh "$DEST/library-src/"
mkdir -p "$DEST/library-src/release"
cp "$HERE"/release/* "$DEST/library-src/release/"
cp "$HERE/release/README.md" "$HERE/release/LICENSE" "$HERE/release/CONTRIBUTING.md" "$HERE/release/config.example.json" "$DEST/"
mkdir -p "$DEST/tests"
cp "$ROOT"/tests/*.py "$DEST/tests/"
cp "$HERE/release/gitignore" "$DEST/.gitignore"
/usr/bin/python3 -I - "$ROOT/profiles" "$DEST/profiles" <<'PY'
import json, os, re, sys
src, dst = sys.argv[1:3]
drop = ('detected', 'bottleneck', 'savedGames')
for name in sorted(os.listdir(src)):
    if not name.endswith('.json'):
        continue
    d = json.load(open(os.path.join(src, name)))
    if d.get('auto') and not d.get('shared'):
        print('skipped', name, '(created automatically; set "shared": true in it to publish)')
        continue
    for path in d.pop('exportOmit', []):
        parts = path.split('.')
        cur = d
        for part in parts[:-1]:
            cur = cur.get(part, {}) if isinstance(cur, dict) else {}
        if isinstance(cur, dict):
            cur.pop(parts[-1], None)
    if name != 'default.json':
        for k in drop:
            d.pop(k, None)
        d['settings'] = {}
        d['notes'] = [re.sub(r'\s*\(NOTES row \d+\)', '', n) for n in d.get('notes', [])]
    text = json.dumps(d, indent=2, ensure_ascii=False) + '\n'
    if re.search(r'/Users/|/home/', text):
        sys.exit(f'export: {name} still has a personal path; not exported')
    open(os.path.join(dst, name), 'w').write(text)
    print('profile', name)
PY
chmod 755 "$DEST"/*.sh "$DEST"/library-src/*.sh
if [[ -e "$DEST/library-src/icons" ]] || [[ -n "$(find "$DEST" -name '*.icns' -o -name '*.exe' -o -name '*.dll' -o -name '*.msi' | head -1)" ]]; then
  print -r -- "export.sh: game icons or Windows binaries ended up in $DEST; not exported cleanly" >&2; exit 1
fi
if grep -rIl -E "/Users/[^/\"' ]+|@icloud|@gmail" "$DEST" --exclude=export.sh --exclude=make-dmg.sh; then
  print -r -- "export.sh: the files above contain a personal path or address; check them before publishing" >&2; exit 1
fi
print -r -- "exported to $DEST"
