#!/usr/bin/python3 -I
USAGE = """\
updatectl.py check --current V           JSON: is a newer release out, and is a newer Wine engine published
updatectl.py download                    fetch the newest DMG, check its SHA-256, unpack the app; prints its path
updatectl.py install NEWAPP OLDAPP PID   after PID quits: move OLDAPP to the Trash, put NEWAPP in its place, open it
"""
import hashlib
import importlib.util
import json
import os
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile
import urllib.request

sys.dont_write_bytecode = True

HERE = os.path.dirname(os.path.realpath(__file__))


def load_module(name):
    spec = importlib.util.spec_from_file_location(name, os.path.join(HERE, f'{name}.py'))
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


GAMECFG = load_module('gamecfg')
try:
    CFG = GAMECFG.resolve()
except GAMECFG.ConfigError as e:
    sys.exit(f'updatectl: {e}')
PROJECT = CFG['project']
HEADERS = {'User-Agent': f"{CFG['library']['name'].replace(' ', '')}/1", 'Accept': 'application/vnd.github+json'}
WORK = os.path.join(CFG['downloads'], 'update')


def die(msg, code=1):
    print(f'updatectl: {msg}', file=sys.stderr)
    sys.exit(code)


def api(path):
    req = urllib.request.Request(f'https://api.github.com/{path}', headers=HEADERS)
    with urllib.request.urlopen(req, timeout=20) as r:
        return json.loads(r.read())


def vtuple(v):
    return tuple(int(x) for x in re.findall(r'\d+', v or '')[:4]) or (0,)


def latest_release():
    rel = api(f"repos/{PROJECT['repo']}/releases/latest")
    asset = next((a for a in rel.get('assets', []) if a['name'].startswith(PROJECT['dmgPrefix'])
                  and a['name'].endswith('.dmg')), None)
    return rel, asset


def engine_update():
    wine = CFG['wine']
    m = re.search(r'github\.com/([^/]+/[^/]+)/releases/download/([^/]+)/([^/]+)$', wine['engineURL'])
    if not m:
        return None
    repo, tag, current = m.groups()
    family = re.sub(r'[\d._]+\.tar\.xz$', '', current)
    try:
        rel = api(f'repos/{repo}/releases/tags/{tag}')
    except Exception:
        return None
    names = [a['name'] for a in rel.get('assets', []) if a['name'].startswith(family) and a['name'].endswith('.tar.xz')]
    newer = [n for n in names if vtuple(n) > vtuple(current)]
    return {'current': current, 'newest': max(newer, key=vtuple)} if newer else None


def cmd_check(current):
    try:
        rel, asset = latest_release()
    except Exception as e:
        die(f'couldn\'t reach GitHub: {type(e).__name__}: {e}')
    latest = rel.get('tag_name', '').lstrip('v')
    out = {'current': current, 'latest': latest, 'newer': vtuple(latest) > vtuple(current),
           'page': rel.get('html_url', ''), 'notes': (rel.get('body') or '')[:4000],
           'asset': asset['name'] if asset else None, 'size': asset['size'] if asset else 0,
           'engine': engine_update()}
    print(json.dumps(out))


def cmd_download():
    rel, asset = latest_release()
    if not asset:
        die('the newest release has no DMG')
    d = asset.get('digest') or ''
    digest = d[7:] if d.startswith('sha256:') else ''
    if not re.fullmatch(r'[0-9a-f]{64}', digest):
        die('GitHub didn\'t publish a SHA-256 for the DMG, so it won\'t be installed')
    shutil.rmtree(WORK, ignore_errors=True)
    os.makedirs(WORK)
    dmg = os.path.join(WORK, asset['name'])
    req = urllib.request.Request(asset['browser_download_url'], headers={'User-Agent': HEADERS['User-Agent']})
    h = hashlib.sha256()
    with urllib.request.urlopen(req, timeout=60) as r, open(dmg, 'wb') as f:
        while True:
            b = r.read(1 << 20)
            if not b:
                break
            h.update(b)
            f.write(b)
    if h.hexdigest() != digest:
        die(f'checksum mismatch ({h.hexdigest()[:12]}… vs {digest[:12]}…); not installed')
    mnt = tempfile.mkdtemp(dir=WORK, prefix='mnt-')
    r = subprocess.run(['/usr/bin/hdiutil', 'attach', '-nobrowse', '-readonly', '-quiet', '-mountpoint', mnt, dmg],
                       capture_output=True, text=True)
    if r.returncode != 0:
        die(f'couldn\'t open the DMG: {r.stderr.strip()}')
    try:
        apps = [n for n in os.listdir(mnt) if n.endswith('.app')]
        if len(apps) != 1:
            die('the DMG doesn\'t contain exactly one app')
        new = os.path.join(WORK, apps[0])
        subprocess.run(['/usr/bin/ditto', os.path.join(mnt, apps[0]), new], check=True)
    finally:
        subprocess.run(['/usr/bin/hdiutil', 'detach', '-quiet', mnt], capture_output=True)
        try:
            os.rmdir(mnt)
        except OSError:
            pass
    with open(os.path.join(new, 'Contents', 'Info.plist'), 'rb') as f:
        info = plistlib.load(f)
    if info.get('CFBundleIdentifier') != CFG['library']['bundleID']:
        die(f"the new app's bundle ID ({info.get('CFBundleIdentifier')}) isn't {CFG['library']['bundleID']}")
    v = subprocess.run(['/usr/bin/codesign', '--verify', '--deep', '--strict', new], capture_output=True, text=True)
    if v.returncode != 0:
        die(f'the new app\'s signature is broken: {v.stderr.strip()[:200]}')
    subprocess.run(['/usr/bin/xattr', '-dr', 'com.apple.quarantine', new], capture_output=True)
    os.remove(dmg)
    print(json.dumps({'app': new, 'version': info.get('CFBundleShortVersionString')}))


SWAP = r'''
new="$1"; old="$2"; pid="$3"
while kill -0 "$pid" 2>/dev/null; do sleep 0.5; done
trash="${GL_UPDATE_TRASH:-$HOME/.Trash}"
if [ -z "$GL_UPDATE_TRASH" ] && [ -x /usr/bin/trash ]; then /usr/bin/trash "$old" || exit 1
else mv "$old" "$trash/$(basename "$old" .app) $(date +%Y%m%d-%H%M%S).app" || exit 1; fi
/usr/bin/ditto "$new" "$old" && rm -rf "$new" && echo "$(date '+%F %T') updated $old" && { [ -n "$GL_UPDATE_NO_OPEN" ] || /usr/bin/open "$old"; }
'''


def cmd_install(new, old, pid):
    if not (new.endswith('.app') and old.endswith('.app') and os.path.isdir(new) and os.path.isdir(old)):
        die('both paths must be apps')
    if os.path.realpath(os.path.dirname(new)) != os.path.realpath(WORK):
        die('the new app must come from updatectl download')
    with open(os.path.join(old, 'Contents', 'Info.plist'), 'rb') as f:
        if plistlib.load(f).get('CFBundleIdentifier') != CFG['library']['bundleID']:
            die('that isn\'t this library\'s app')
    os.makedirs(CFG['logs'], exist_ok=True)
    log = open(os.path.join(CFG['logs'], 'update.log'), 'a')
    subprocess.Popen(['/bin/sh', '-c', SWAP, 'swap', new, old, str(int(pid))], stdout=log, stderr=log,
                     start_new_session=True)
    print(json.dumps({'scheduled': True}))


def main(argv):
    if len(argv) < 2:
        die(USAGE.strip(), 2)
    if argv[1] == 'check':
        cmd_check(argv[argv.index('--current') + 1] if '--current' in argv[2:-1] else '0')
    elif argv[1] == 'download':
        cmd_download()
    elif argv[1] == 'install' and len(argv) == 5:
        cmd_install(argv[2], argv[3], argv[4])
    else:
        die(USAGE.strip(), 2)


if __name__ == '__main__':
    main(sys.argv)
