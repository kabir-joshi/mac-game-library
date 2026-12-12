#!/usr/bin/env python3
USAGE = """\
snapctl.py take [--reason TEXT] [--auto] [--if-changed]   take a snapshot; prints its JSON
snapctl.py list                      snapshots, newest first, plus current engine and Wine status (JSON)
snapctl.py restore ID [--with-saves] put the Wine setup back as it was in snapshot ID (Steam and Wine closed)
snapctl.py delete ID                 delete a snapshot
snapctl.py engine-check              before Wine starts: snapshot if the engine changed since the last launch
"""
import ctypes
import fnmatch
import importlib.util
import json
import os
import plistlib
import re
import shutil
import subprocess
import sys
import time

sys.dont_write_bytecode = True

HERE = os.path.dirname(os.path.realpath(__file__))
_spec = importlib.util.spec_from_file_location('gamecfg', os.path.join(HERE, 'gamecfg.py'))
GAMECFG = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(GAMECFG)
try:
    CFG = GAMECFG.resolve()
except GAMECFG.ConfigError as e:
    sys.exit(f'snapctl: {e}')
ROOT = CFG['base']
W = CFG['wrapper']
PREFIX = CFG['prefix']
SNAPS = CFG['snapshots']
STATEFILE = os.path.join(SNAPS, '.state.json')
PROFILES = CFG['profiles']
PROFILE_STATE = os.path.join(PROFILES, '.state')
LOCK = os.path.join(CFG['logs'], '.play.lock')
KEEP_AUTO = 10
USER = os.path.relpath(CFG['userDir'], PREFIX) if CFG['userDir'] else 'drive_c/users/?'
LIVE_ONLY = [
    'drive_c/Program Files (x86)/Steam',
    f'{USER}/AppData/Local/Steam',
    f'{USER}/Temp',
    f'{USER}/AppData/Local/Temp',
    'drive_c/windows/temp',
]
ID_RE = re.compile(r'\d{8}-\d{6}(-\d+)?')

_libc = ctypes.CDLL('/usr/lib/libSystem.B.dylib', use_errno=True)
_libc.clonefile.argtypes = [ctypes.c_char_p, ctypes.c_char_p, ctypes.c_uint32]
CLONE_NOFOLLOW = 0x0001


class SnapError(Exception):
    pass


def log(msg):
    try:
        os.makedirs(CFG['logs'], exist_ok=True)
        with open(os.path.join(CFG['logs'], 'snapshots.log'), 'a', encoding='utf-8') as f:
            f.write(f"{time.strftime('%Y-%m-%d %H:%M:%S')} {msg}\n")
    except OSError:
        pass


def die(msg):
    print(f'snapctl: {msg}', file=sys.stderr)
    sys.exit(1)


def profilectl():
    spec = importlib.util.spec_from_file_location('profilectl', os.path.join(HERE, 'profilectl.py'))
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def read_json(path, default=None):
    try:
        with open(path, encoding='utf-8') as f:
            return json.load(f)
    except (OSError, ValueError):
        return default


def write_json(path, data):
    tmp = path + '.tmp'
    with open(tmp, 'w', encoding='utf-8') as f:
        json.dump(data, f, indent=2)
        f.write('\n')
    os.replace(tmp, path)


def clone(src, dst):
    if _libc.clonefile(os.fsencode(src), os.fsencode(dst), CLONE_NOFOLLOW) != 0:
        e = ctypes.get_errno()
        raise OSError(e, os.strerror(e), src)


def clone_tree(src, dst, skip):
    if src in skip:
        return
    if os.path.isdir(src) and not os.path.islink(src) and any(s.startswith(src + '/') for s in skip):
        os.mkdir(dst)
        for entry in os.scandir(src):
            clone_tree(entry.path, os.path.join(dst, entry.name), skip)
        shutil.copystat(src, dst, follow_symlinks=False)
    else:
        clone(src, dst)


def remove(path):
    parent = os.path.realpath(os.path.dirname(path))
    roots = [os.path.realpath(r) for r in (ROOT, SNAPS, PROFILES, os.path.dirname(PREFIX))]
    if not any(parent == r or parent.startswith(r + '/') for r in roots):
        raise SnapError(f'refusing to delete outside {", ".join(roots)}: {path}')

    def fix(func, p, _exc):
        os.chmod(os.path.dirname(p), 0o755)
        if not os.path.islink(p):
            os.chmod(p, 0o755)
        func(p)

    if os.path.isdir(path) and not os.path.islink(path):
        shutil.rmtree(path, onerror=fix)
    elif os.path.lexists(path):
        os.unlink(path)


def tree_size(path):
    size = files = 0
    for dirpath, dirnames, filenames in os.walk(path):
        for n in filenames:
            try:
                size += os.lstat(os.path.join(dirpath, n)).st_size
                files += 1
            except OSError:
                pass
    return size, files


def wine_running():
    checks = [(['pgrep', '-x', 'wineserver'], 'Wine'),
              (['pgrep', '-f', r'Steam\\steam\.exe'], 'Steam'),
              (['pgrep', '-f', W + '/Contents/'], f'The {os.path.basename(W)} wrapper')]
    for args, name in checks:
        if subprocess.run(args, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL).returncode == 0:
            return name
    return None


def engine():
    c = os.path.join(W, 'Contents')
    try:
        with open(os.path.join(c, 'SharedSupport/wine/version'), encoding='utf-8') as f:
            wine = f.read().strip()
    except OSError:
        wine = 'unknown'
    m = re.search(r'\d+(\.\d+)+', wine)
    wine_v = m.group(0) if m else wine

    def stamp(p):
        try:
            st = os.stat(p)
            return f'{st.st_size}-{int(st.st_mtime)}'
        except OSError:
            return 'missing'

    try:
        with open(os.path.join(c, 'Info.plist'), 'rb') as f:
            info = plistlib.load(f)
    except (OSError, ValueError):
        info = {}
    on = lambda k: str(info.get(k, '')) in ('1', 'True', 'true')

    def version(folder):
        try:
            with open(os.path.join(c, 'SharedSupport/renderer', folder, 'version'), encoding='utf-8') as f:
                return ' + '.join(line.strip() for line in f if line.strip())
        except OSError:
            return 'missing'

    fw = os.path.join(c, 'SharedSupport/renderer/d3dmetal/external/D3DMetal.framework')
    try:
        with open(os.path.join(fw, 'Versions/Current/Resources/Info.plist'), 'rb') as f:
            d3dm_v = plistlib.load(f).get('CFBundleShortVersionString', '')
    except (OSError, ValueError):
        d3dm_v = '?'
    builds = {'d3dmetal': f"{d3dm_v}:{stamp(os.path.join(fw, 'Versions/Current/D3DMetal'))}",
              'dxvk': version('dxvk'), 'dxmt': version('dxmt')}
    if on('D3DMETAL'):
        renderer, rver = 'D3DMetal', d3dm_v
    elif on('DXVK'):
        renderer, rver = 'DXVK', re.sub(r'^DXVK-([A-Za-z]+-)?(async-)?', '', version('dxvk').split(' + ')[0])
    else:
        renderer, rver = 'DXMT', version('dxmt')
    label = f'Wine {wine_v} · {renderer} {rver}'.strip()
    ident = 'v2|' + '|'.join([wine, stamp(os.path.join(c, 'SharedSupport/wine/bin/wine'))]
                             + [f'{k}={v}' for k, v in sorted(builds.items())])
    return {'label': label, 'wine': wine, 'renderer': renderer, 'rendererVersion': rver, 'id': ident}


def is_game_id(s):
    return bool(re.fullmatch(r'\d+|epic-[A-Za-z0-9_.-]{1,80}', s))


def game_settings():
    out = {}
    for f in sorted(os.listdir(PROFILES)):
        if f.endswith('.json') and is_game_id(f[:-5]):
            prof = read_json(os.path.join(PROFILES, f), {})
            out[f[:-5]] = {'name': prof.get('name'), 'settings': prof.get('settings', {})}
    return out


def saved_game_paths(stage_prefix):
    rels = []
    for f in sorted(os.listdir(PROFILES)):
        if not (f.endswith('.json') and is_game_id(f[:-5])):
            continue
        for entry in read_json(os.path.join(PROFILES, f), {}).get('savedGames', []):
            d = entry['dir'].replace('%APPDATA%', f'{USER}/AppData/Roaming') \
                            .replace('%LOCALAPPDATA%', f'{USER}/AppData/Local').replace('%USERPROFILE%', USER)
            names = set()
            for base in (PREFIX, stage_prefix):
                if os.path.isdir(os.path.join(base, d)):
                    names.update(os.listdir(os.path.join(base, d)))
            for n in sorted(names):
                if not any(fnmatch.fnmatch(n, pat) for pat in entry.get('except', [])):
                    rels.append(f'{d}/{n}')
    return rels


def snapshots():
    out = []
    if os.path.isdir(SNAPS):
        for name in os.listdir(SNAPS):
            if ID_RE.fullmatch(name):
                m = read_json(os.path.join(SNAPS, name, 'meta.json'))
                if m:
                    m['id'] = name
                    out.append(m)
    out.sort(key=lambda m: m.get('epoch', 0), reverse=True)
    return out


def new_partial():
    os.makedirs(SNAPS, exist_ok=True)
    for name in os.listdir(SNAPS):
        p = os.path.join(SNAPS, name)
        if name.startswith('.partial-') and time.time() - os.lstat(p).st_mtime > 600:
            remove(p)
    base = time.strftime('%Y%m%d-%H%M%S')
    for n in range(1, 100):
        sid = base if n == 1 else f'{base}-{n}'
        tmp = os.path.join(SNAPS, f'.partial-{sid}')
        if os.path.exists(os.path.join(SNAPS, sid)):
            continue
        try:
            os.mkdir(tmp)
            return sid, tmp
        except FileExistsError:
            continue
    raise SnapError('could not pick a snapshot name')


def prune():
    removed = []
    autos = [m for m in snapshots() if m.get('kind') == 'auto']
    for m in autos[KEEP_AUTO:]:
        remove(os.path.join(SNAPS, m['id']))
        removed.append(m['id'])
        log(f"pruned {m['id']} (keeping the newest {KEEP_AUTO} automatic snapshots)")
    return removed


def write_meta(tmp, sid, kind, reason, running, settings, extra=None):
    size, files = tree_size(os.path.join(tmp, 'prefix'))
    now = time.time()
    meta = {'version': 1, 'id': sid, 'created': time.strftime('%Y-%m-%dT%H:%M:%S', time.localtime(now)),
            'epoch': now, 'kind': kind, 'reason': reason, 'engine': engine(),
            'wineRunning': running, 'games': settings, 'sizeBytes': size, 'files': files}
    meta.update(extra or {})
    write_json(os.path.join(tmp, 'meta.json'), meta)
    return meta


def take(kind='manual', reason=None, if_changed=False):
    state = read_json(STATEFILE, {})
    running = wine_running()
    same = state.get('liveMatches')
    if if_changed and not running and same and os.path.isdir(os.path.join(SNAPS, same)):
        log(f'skipped ({reason}): nothing has run since snapshot {same}')
        return {'skipped': True, 'sameAs': same}
    t0 = time.time()
    sid, tmp = new_partial()
    try:
        clone_tree(PREFIX, os.path.join(tmp, 'prefix'), {os.path.join(PREFIX, r) for r in LIVE_ONLY})
        if os.path.isdir(PROFILE_STATE):
            clone(PROFILE_STATE, os.path.join(tmp, 'profiles-state'))
        meta = write_meta(tmp, sid, kind, reason or 'Snapshot', running, game_settings())
        os.rename(tmp, os.path.join(SNAPS, sid))
    except BaseException:
        remove(tmp)
        raise
    state['liveMatches'] = None if running else sid
    write_json(STATEFILE, state)
    meta['seconds'] = round(time.time() - t0, 2)
    log(f"took {sid} [{kind}] in {meta['seconds']} s: {meta['reason']}" + (f' ({running} was running)' if running else ''))
    meta['pruned'] = prune()
    return meta


def take_lock():
    os.makedirs(os.path.dirname(LOCK), exist_ok=True)
    try:
        os.mkdir(LOCK)
    except FileExistsError:
        if time.time() - os.stat(LOCK).st_mtime < 240:
            raise SnapError('A game is being launched. Try again when it has started or finished.')
        os.rmdir(LOCK)
        os.mkdir(LOCK)


def restore(sid, with_saves=False):
    snap = os.path.join(SNAPS, sid)
    if not ID_RE.fullmatch(sid) or not os.path.isfile(os.path.join(snap, 'meta.json')):
        raise SnapError(f'no snapshot {sid}')
    target = read_json(os.path.join(snap, 'meta.json'), {})
    busy = wine_running()
    if busy:
        raise SnapError(f'{busy} is running. Quit Steam and the game, then try again.')
    take_lock()
    try:
        return _restore(sid, snap, target, with_saves)
    finally:
        os.rmdir(LOCK)


def _restore(sid, snap, target, with_saves):
    t0 = time.time()
    stage = PREFIX + '.restoring'
    if os.path.lexists(stage):
        remove(stage)
    clone(os.path.join(snap, 'prefix'), stage)
    saves = [] if with_saves else saved_game_paths(stage)
    for rel in saves:
        remove(os.path.join(stage, rel))

    current_settings = game_settings()
    uid, utmp = new_partial()
    moves = []

    def mv(a, b):
        os.rename(a, b)
        moves.append((a, b))

    try:
        for rel in LIVE_ONLY + saves:
            live, staged = os.path.join(PREFIX, rel), os.path.join(stage, rel)
            if not os.path.lexists(live):
                continue
            if os.path.lexists(staged):
                remove(staged)
            os.makedirs(os.path.dirname(staged), exist_ok=True)
            mv(live, staged)
        mv(PREFIX, os.path.join(utmp, 'prefix'))
        mv(stage, PREFIX)
        if os.path.isdir(PROFILE_STATE):
            mv(PROFILE_STATE, os.path.join(utmp, 'profiles-state'))
        if os.path.isdir(os.path.join(snap, 'profiles-state')):
            clone(os.path.join(snap, 'profiles-state'), PROFILE_STATE)
    except BaseException:
        if os.path.isdir(PROFILE_STATE) and os.path.isdir(os.path.join(utmp, 'profiles-state')):
            remove(PROFILE_STATE)
        for a, b in reversed(moves):
            os.rename(b, a)
        for p in (stage, utmp):
            if os.path.lexists(p):
                remove(p)
        raise

    for rel in saves:
        live = os.path.join(PREFIX, rel)
        if os.path.lexists(live):
            dst = os.path.join(utmp, 'prefix', rel)
            os.makedirs(os.path.dirname(dst), exist_ok=True)
            clone(live, dst)
    epoch = target.get('epoch')
    when = time.strftime('%b %-d, %-I:%M %p', time.localtime(epoch)) if epoch else sid
    write_meta(utmp, uid, 'auto', f'Before restoring the snapshot from {when}', None, current_settings,
               {'undoOf': sid})
    os.rename(utmp, os.path.join(SNAPS, uid))

    pc = profilectl()
    restored_settings = {}
    for appid, g in target.get('games', {}).items():
        path = os.path.join(PROFILES, f'{appid}.json')
        if not os.path.exists(path):
            continue
        prof, _, _, _, schema = pc.load(appid)
        keys = {s['key'] for s in schema}
        want = {k: v for k, v in g.get('settings', {}).items() if k in keys}
        if prof.get('settings', {}) != want:
            prof['settings'] = want
            pc.write_json(path, prof)
            restored_settings[appid] = want

    state = read_json(STATEFILE, {})
    state['liveMatches'] = sid
    write_json(STATEFILE, state)
    log(f"restored {sid} in {round(time.time() - t0, 2)} s (saved games {'restored' if with_saves else 'kept'}; "
        f"undo snapshot {uid}; settings {restored_settings or 'unchanged'})")
    return {'restored': sid, 'undo': uid, 'savedGames': 'restored' if with_saves else 'kept',
            'keptSavedGames': saves, 'settings': restored_settings,
            'seconds': round(time.time() - t0, 2), 'pruned': prune()}


def engine_check():
    state = read_json(STATEFILE, {})
    eng = engine()
    last = state.get('engine')
    took = None
    if last and not last.get('id', '').startswith('v2|'):
        old = last.get('id', '').split('|')
        cur = dict(x.split('=', 1) for x in eng['id'].split('|')[3:])
        if old[:2] == eng['id'].split('|')[1:3] and len(old) > 4 and cur['d3dmetal'].endswith(':' + old[4]):
            last = eng
    if last and last.get('id') != eng['id'] and not wine_running():
        took = take('auto', f'Before the first launch with {eng["label"]} (was {last.get("label")})')
    state = read_json(STATEFILE, {})
    state.update({'engine': eng, 'lastLaunch': time.strftime('%Y-%m-%dT%H:%M:%S'), 'liveMatches': None})
    os.makedirs(SNAPS, exist_ok=True)
    write_json(STATEFILE, state)
    return {'engine': eng['label'], 'changed': bool(last and last.get('id') != eng['id']),
            'snapshot': took and took.get('id')}


def main(argv):
    if len(argv) < 2:
        die(USAGE)
    cmd, args = argv[1], argv[2:]
    try:
        if cmd == 'take':
            reason = None
            if '--reason' in args:
                i = args.index('--reason')
                if i + 1 >= len(args):
                    die('--reason needs a text')
                reason = args[i + 1]
            out = take('auto' if '--auto' in args else 'manual', reason, '--if-changed' in args)
        elif cmd == 'list':
            out = {'snapshots': snapshots(), 'engine': engine(), 'wineRunning': wine_running(),
                   'liveMatches': read_json(STATEFILE, {}).get('liveMatches'), 'keepAuto': KEEP_AUTO}
        elif cmd == 'restore':
            if not args:
                die('restore needs a snapshot id')
            out = restore(args[0], '--with-saves' in args)
        elif cmd == 'delete':
            if not args or not ID_RE.fullmatch(args[0]) or not os.path.isdir(os.path.join(SNAPS, args[0])):
                die('no such snapshot')
            remove(os.path.join(SNAPS, args[0]))
            log(f'deleted {args[0]}')
            state = read_json(STATEFILE, {})
            if state.get('liveMatches') == args[0]:
                state['liveMatches'] = None
                write_json(STATEFILE, state)
            out = {'deleted': args[0]}
        elif cmd == 'engine-check':
            r = engine_check()
            print(f"{r['engine']}" + (f", changed: snapshot {r['snapshot']} taken first" if r['snapshot']
                                       else ', changed (Wine was running, no snapshot)' if r['changed'] else ''))
            return
        else:
            die(f'unknown command {cmd}')
    except SnapError as e:
        die(str(e))
    print(json.dumps(out, indent=2))


if __name__ == '__main__':
    main(sys.argv)
