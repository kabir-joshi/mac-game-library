#!/usr/bin/python3 -I
USAGE = """\
savectl.py paths APPID              JSON: the save folders found for a game
savectl.py backup APPID [--reason T] copy them into the saves folder (skips if nothing changed); keeps the newest N
savectl.py list APPID               JSON: backups, newest first
savectl.py restore APPID ID         put a backup back (Wine must be closed); the current saves are backed up first
savectl.py icloud [on|off]          JSON: whether new save backups are also copied to iCloud Drive (off by default)
"""
import fnmatch
import importlib.util
import json
import os
import re
import shutil
import subprocess
import sys
import time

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
    sys.exit(f'savectl: {e}')
SMART = CFG['smart']
USERDIR = CFG['userDir']
SAVES = CFG['saves']
PLACEHOLDERS = {'%APPDATA%': 'AppData/Roaming', '%LOCALAPPDATA%': 'AppData/Local', '%USERPROFILE%': ''}


def die(msg, code=2):
    print(f'savectl: {msg}', file=sys.stderr)
    sys.exit(code)


def read_json(path, default=None):
    try:
        with open(path, encoding='utf-8') as f:
            return json.load(f)
    except (OSError, ValueError):
        return default


def norm(s):
    return re.sub(r'[^a-z0-9]', '', (s or '').lower())


def profile(appid):
    prof = read_json(os.path.join(CFG['profiles'], f'{appid}.json'), {}) or {}
    default = read_json(os.path.join(CFG['profiles'], 'default.json'), {}) or {}
    settings = {**default.get('defaults', {}), **prof.get('defaults', {}), **prof.get('settings', {})}
    return prof, settings


def game_keys(appid, prof):
    det = prof.get('detected') or {}
    keys = {norm(prof.get('name')), norm(det.get('name')), norm(det.get('installdir'))}
    for e in (det.get('exes') or []) + (prof.get('exes') or []):
        n = e.get('name') if isinstance(e, dict) else e
        if n:
            keys.add(norm(os.path.splitext(os.path.basename(str(n).replace('\\', '/')))[0]))
    if not appid.startswith('epic-'):
        try:
            text = open(os.path.join(CFG['steamDir'], 'steamapps', f'appmanifest_{appid}.acf'), encoding='utf-8').read()
            for k in ('installdir', 'name'):
                m = re.search(rf'"{k}"\s+"([^"]+)"', text)
                if m:
                    keys.add(norm(m.group(1)))
        except OSError:
            pass
    return {k for k in keys if len(k) >= 4}


def skipped(name):
    return any(fnmatch.fnmatch(name, p) or fnmatch.fnmatch(name.lower(), p.lower()) for p in SMART['saveSkip'])


def folder_size(path, extra=()):
    total = 0
    for root, dirs, files in os.walk(path):
        dirs[:] = [d for d in dirs if not skipped(d) and not (root == path and any(fnmatch.fnmatch(d, p) for p in extra))]
        for f in files:
            if not skipped(f):
                try:
                    total += os.lstat(os.path.join(root, f)).st_size
                except OSError:
                    pass
    return total


def find_paths(appid):
    prof, _ = profile(appid)
    found = []
    if not USERDIR or not os.path.isdir(USERDIR):
        return found, ['no Windows user folder yet']
    notes = []
    explicit = prof.get('savedGames') or []
    for p in explicit:
        rel = p.get('dir', '') if isinstance(p, dict) else str(p)
        for k, v in PLACEHOLDERS.items():
            rel = rel.replace(k, v)
        rel = rel.replace('\\', '/').strip('/')
        full = os.path.join(USERDIR, rel)
        if rel and os.path.isdir(full):
            found.append({'root': 'user', 'rel': rel, 'except': list(p.get('except', [])) if isinstance(p, dict) else []})
    if not explicit:
        keys = game_keys(appid, prof)
        roots = ['AppData/Roaming', 'AppData/Local', 'Saved Games', 'Documents', 'Documents/My Games']
        low = os.path.join(USERDIR, 'AppData/LocalLow')
        if os.path.isdir(low):
            roots += [os.path.join('AppData/LocalLow', d) for d in sorted(os.listdir(low))]
        for r in roots:
            base = os.path.join(USERDIR, r)
            if not os.path.isdir(base) or os.path.islink(base):
                continue
            for d in sorted(os.listdir(base)):
                full = os.path.join(base, d)
                if os.path.isdir(full) and not os.path.islink(full) and norm(d) in keys:
                    found.append({'root': 'user', 'rel': os.path.join(r, d)})
        steam = CFG['steamDir']
        if steam and not appid.startswith('epic-'):
            ud = os.path.join(steam, 'userdata')
            if os.path.isdir(ud):
                for u in sorted(os.listdir(ud)):
                    remote = os.path.join(ud, u, appid, 'remote')
                    if os.path.isdir(remote):
                        found.append({'root': 'steam', 'rel': os.path.join('userdata', u, appid, 'remote')})
    cap = SMART['saveMaxMB'] * 1024 * 1024
    kept = []
    for f in found:
        size = folder_size(full_path(f), f.get('except') or ())
        f['bytes'] = size
        if size > cap:
            notes.append(f"{f['rel']} skipped: {size // 1048576} MB is over the {SMART['saveMaxMB']} MB limit")
        elif size > 0:
            kept.append(f)
    return kept, notes


def full_path(f):
    return os.path.join(USERDIR if f['root'] == 'user' else CFG['steamDir'], f['rel'])


def label(f):
    return f"{f['root']}--" + re.sub(r'[^A-Za-z0-9._-]+', '_', f['rel'])


def game_dir(appid):
    return os.path.join(SAVES, appid)


def backups(appid):
    d = game_dir(appid)
    if not os.path.isdir(d):
        return []
    out = []
    for b in sorted(os.listdir(d), reverse=True):
        if b.endswith('.partial'):
            continue
        m = read_json(os.path.join(d, b, 'backup.json'))
        if m:
            m['id'] = b
            out.append(m)
    return out


def excludes(extra=()):
    args = []
    for p in list(SMART['saveSkip']) + list(extra or []):
        args += ['--exclude', p]
    return args


def rsync(args):
    return subprocess.run(['/usr/bin/rsync'] + args, capture_output=True, text=True)


def changed(src, prev, extra=()):
    if not os.path.isdir(prev):
        return True
    r = rsync(['-a', '-n', '-i', '--delete', '--checksum'] + excludes(extra) + [src.rstrip('/') + '/', prev.rstrip('/') + '/'])
    return r.returncode != 0 or bool(r.stdout.strip())


def wine_running():
    w = CFG['wrapper']
    if not w:
        return False
    r = subprocess.run(['/usr/bin/pgrep', '-f', w + '/Contents/'], capture_output=True)
    return r.returncode == 0


def cmd_backup(appid, reason, keep=None, force=False):
    _, settings = profile(appid)
    keep = int(settings.get('saveBackups', 5) or 0) if keep is None else keep
    if keep <= 0:
        return {'skipped': 'save backups are off for this game'}
    paths, notes = find_paths(appid)
    if not paths:
        return {'skipped': 'no save folder found', 'notes': notes}
    old = backups(appid)
    prev = os.path.join(game_dir(appid), old[0]['id']) if old else ''
    if prev and not force and not any(changed(full_path(f), os.path.join(prev, label(f)), f.get('except')) for f in paths):
        return {'skipped': 'saves unchanged since the last backup', 'latest': old[0]['id']}
    os.makedirs(game_dir(appid), exist_ok=True)
    for stale in os.listdir(game_dir(appid)):
        if stale.endswith('.partial'):
            shutil.rmtree(os.path.join(game_dir(appid), stale), ignore_errors=True)
    bid = time.strftime('%Y%m%d-%H%M%S')
    n = 1
    while os.path.exists(os.path.join(game_dir(appid), bid)):
        n += 1
        bid = time.strftime('%Y%m%d-%H%M%S') + f'-{n}'
    dest = os.path.join(game_dir(appid), bid)
    tmp = dest + '.partial'
    os.makedirs(tmp, exist_ok=True)
    for f in paths:
        args = ['-a'] + excludes(f.get('except'))
        if prev and os.path.isdir(os.path.join(prev, label(f))):
            args += ['--link-dest', os.path.join(prev, label(f))]
        r = rsync(args + [full_path(f).rstrip('/') + '/', os.path.join(tmp, label(f)) + '/'])
        if r.returncode != 0:
            shutil.rmtree(tmp, ignore_errors=True)
            die(f"copying {f['rel']} failed: {r.stderr.strip()[:300]}", 1)
    meta = {'date': time.strftime('%Y-%m-%dT%H:%M:%S%z'), 'reason': reason,
            'folders': [{'root': f['root'], 'rel': f['rel'], 'label': label(f), 'bytes': f['bytes'],
                         'except': f.get('except', [])} for f in paths]}
    with open(os.path.join(tmp, 'backup.json'), 'w', encoding='utf-8') as fh:
        json.dump(meta, fh, indent=2)
    os.replace(tmp, dest)
    pruned = []
    for b in backups(appid)[keep:]:
        shutil.rmtree(os.path.join(game_dir(appid), b['id']), ignore_errors=True)
        pruned.append(b['id'])
    out = {'backup': bid, 'folders': [f['rel'] for f in paths], 'pruned': pruned, 'notes': notes}
    cloud = mirror(appid)
    if cloud:
        out['icloud'] = cloud
    return out


def icloud_root():
    return os.path.expanduser(CFG['icloud']['folder'])


def icloud_ready():
    return os.path.isdir(os.path.dirname(icloud_root()))


def mirror(appid):
    if not CFG['icloud']['enabled']:
        return None
    if not icloud_ready():
        return {'error': "iCloud Drive isn't available, so nothing was copied"}
    dest = os.path.join(icloud_root(), appid)
    keep = {b['id'] for b in backups(appid)}
    os.makedirs(dest, exist_ok=True)
    for bid in sorted(keep):
        if os.path.isdir(os.path.join(dest, bid)):
            continue
        tmp = os.path.join(dest, bid + '.partial')
        shutil.rmtree(tmp, ignore_errors=True)
        r = rsync(['-a', os.path.join(game_dir(appid), bid) + '/', tmp + '/'])
        if r.returncode != 0:
            shutil.rmtree(tmp, ignore_errors=True)
            return {'error': f'copying to iCloud Drive failed: {r.stderr.strip()[:200]}'}
        os.replace(tmp, os.path.join(dest, bid))
    for name in os.listdir(dest):
        if name not in keep:
            shutil.rmtree(os.path.join(dest, name), ignore_errors=True)
    return {'copied': sorted(keep)}


def mirror_all():
    out = {}
    for appid in sorted(os.listdir(SAVES)) if os.path.isdir(SAVES) else []:
        if GAMECFG.GAME_ID.fullmatch(appid) and os.path.isdir(os.path.join(SAVES, appid)):
            out[appid] = mirror(appid)
    return out


def cmd_icloud(arg):
    global CFG
    if arg not in (None, 'on', 'off'):
        die('icloud takes on or off')
    if arg == 'on' and not icloud_ready():
        die("iCloud Drive isn't turned on for this Mac, so there is nowhere to copy to")
    if arg:
        import contextlib
        import io
        with contextlib.redirect_stdout(io.StringIO()):
            GAMECFG.cmd_set('icloud.enabled', 'true' if arg == 'on' else 'false')
        CFG = GAMECFG.resolve()
        if arg == 'on':
            mirror_all()
    print(json.dumps({'enabled': bool(CFG['icloud']['enabled']), 'available': icloud_ready(), 'folder': icloud_root()}))


def cmd_restore(appid, bid):
    if wine_running():
        die('quit the game, Steam and other Windows programs first', 3)
    src = os.path.join(game_dir(appid), os.path.basename(bid))
    meta = read_json(os.path.join(src, 'backup.json'))
    if not meta:
        die(f'no backup {bid}')
    before = cmd_backup(appid, f'Before restoring {bid}', keep=max(len(backups(appid)) + 1, 1), force=True)
    for f in meta['folders']:
        target = full_path(f)
        os.makedirs(target, exist_ok=True)
        r = rsync(['-a', '--delete'] + excludes(f.get('except')) + [os.path.join(src, f['label']).rstrip('/') + '/', target.rstrip('/') + '/'])
        if r.returncode != 0:
            die(f"restoring {f['rel']} failed: {r.stderr.strip()[:300]}", 1)
    return {'restored': bid, 'undo': before.get('backup'), 'folders': [f['rel'] for f in meta['folders']]}


def main(argv):
    if len(argv) >= 2 and argv[1] == 'icloud' and len(argv) <= 3:
        cmd_icloud(argv[2] if len(argv) == 3 else None)
        return
    if len(argv) < 3:
        die(USAGE.strip())
    cmd, appid = argv[1], argv[2]
    if not GAMECFG.GAME_ID.fullmatch(appid):
        die('APPID must be a Steam appid or epic-<AppName>')
    if cmd == 'paths':
        paths, notes = find_paths(appid)
        print(json.dumps({'paths': [{**f, 'path': full_path(f)} for f in paths], 'notes': notes}))
    elif cmd == 'backup':
        reason = argv[argv.index('--reason') + 1] if '--reason' in argv[3:-1] else 'Before launch'
        print(json.dumps(cmd_backup(appid, reason, force='--force' in argv)))
    elif cmd == 'list':
        _, settings = profile(appid)
        print(json.dumps({'keep': int(settings.get('saveBackups', 5) or 0), 'backups': backups(appid)}))
    elif cmd == 'restore' and len(argv) == 4:
        print(json.dumps(cmd_restore(appid, argv[3])))
    else:
        die(USAGE.strip())


if __name__ == '__main__':
    main(sys.argv)
