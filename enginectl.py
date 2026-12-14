#!/usr/bin/python3 -I
USAGE = """\
enginectl.py status                 JSON: engine in use, the engines pinned in engines.json, kept engines, trial state
enginectl.py upstream               JSON: engines Sikarugir has published that engines.json doesn't pin yet
enginectl.py try NAME               snapshot Windows, download engine NAME (checksum checked) and switch to it
enginectl.py compare                JSON: per game, sessions on the old engine vs the trial engine
enginectl.py keep                   end the trial on the new engine (the old one stays in the engines folder)
enginectl.py back [--restore-windows]  switch back to the engine used before the trial
enginectl.py remove NAME            move a kept engine that isn't in use to the Trash
"""
import glob
import hashlib
import importlib.util
import json
import os
import plistlib
import re
import shutil
import subprocess
import sys
import time
import urllib.request

sys.dont_write_bytecode = True

HERE = os.path.dirname(os.path.realpath(__file__))


def load_module(name):
    spec = importlib.util.spec_from_file_location(name, os.path.join(HERE, f'{name}.py'))
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


GAMECFG = load_module('gamecfg')
WINPROC = load_module('winproc')
try:
    CFG = GAMECFG.resolve()
except GAMECFG.ConfigError as e:
    sys.exit(f'enginectl: {e}')
ET = CFG['engineTrial']
ENGINES = CFG['engines']
TRIAL = os.path.join(ENGINES, 'trial.json')
CACHE = os.path.join(CFG['cache'], 'engines.json')
LOGFILE = os.path.join(CFG['logs'], 'engines.log')
NAME_RE = re.compile(r'[A-Za-z0-9_.-]{1,80}')


class EngineError(Exception):
    pass


def die(msg, code=2):
    print(f'enginectl: {msg}', file=sys.stderr)
    sys.exit(code)


def log(msg):
    os.makedirs(CFG['logs'], exist_ok=True)
    with open(LOGFILE, 'a', encoding='utf-8') as f:
        f.write(f"{time.strftime('%Y-%m-%d %H:%M:%S')} {msg}\n")


def read_json(path, default=None):
    try:
        with open(path, encoding='utf-8') as f:
            return json.load(f)
    except (OSError, ValueError):
        return default


def write_json(path, data):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path + '.tmp', 'w', encoding='utf-8') as f:
        json.dump(data, f, indent=2)
    os.replace(path + '.tmp', path)


def wrapper():
    w = CFG['wrapper']
    if not w or not os.path.isdir(os.path.join(w, 'Contents/SharedSupport/wine')):
        raise EngineError('the Wine wrapper wasn\'t found')
    return w


def wine_dir():
    return os.path.join(wrapper(), 'Contents/SharedSupport/wine')


def version_label(wdir):
    try:
        with open(os.path.join(wdir, 'version'), encoding='utf-8') as f:
            return f.read().strip()
    except OSError:
        return 'unknown'


def stem(name):
    return re.sub(r'\.tar\.xz$', '', name)


def plist(w):
    with open(os.path.join(w, 'Contents/Info.plist'), 'rb') as f:
        return plistlib.load(f)


def set_plist(w, values):
    p = os.path.join(w, 'Contents/Info.plist')
    d = plist(w)
    d.update(values)
    with open(p + '.tmp', 'wb') as f:
        plistlib.dump(d, f)
    os.replace(p + '.tmp', p)


def current_name():
    return plist(wrapper()).get('GameLibraryEngine') or stem(os.path.basename(CFG['wine']['engineURL']))


def wine_running():
    if os.environ.get('GL_TEST_IGNORE_WINE'):
        return False
    return WINPROC.wrapper_running(wrapper())


def vkey(name):
    return [int(x) for x in re.findall(r'\d+', name)]


MANIFEST = os.path.join(HERE, 'engines.json')


def pinned():
    m = read_json(MANIFEST)
    if not isinstance(m, dict) or not isinstance(m.get('engines'), list):
        raise EngineError(f'{MANIFEST} is missing or broken')
    out = [e for e in m['engines'] if isinstance(e, dict) and NAME_RE.fullmatch(e.get('name', ''))
           and re.fullmatch(r'[0-9a-f]{64}', e.get('sha256', '')) and e.get('url', '').startswith('https://')]
    out.sort(key=lambda e: vkey(e['name']), reverse=True)
    return [dict(e) for e in out]


def published(refresh=False):
    return pinned()


def upstream(refresh=False):
    cached = read_json(CACHE)
    if cached and not refresh and time.time() - cached.get('at', 0) < 6 * 3600:
        return cached['engines']
    req = urllib.request.Request(f"https://api.github.com/repos/{ET['repo']}/releases?per_page=20",
                                 headers={'User-Agent': 'GameLibrary/1', 'Accept': 'application/vnd.github+json'})
    with urllib.request.urlopen(req, timeout=30) as r:
        rels = json.load(r)
    out = []
    for rel in rels:
        for a in rel.get('assets', []):
            n = a.get('name', '')
            if n.startswith(ET['prefix']) and n.endswith('.tar.xz') and (a.get('digest') or '').startswith('sha256:'):
                out.append({'name': stem(n), 'file': n, 'url': a['browser_download_url'], 'size': a.get('size', 0),
                            'sha256': a['digest'][7:], 'published': a.get('created_at', ''),
                            'release': rel.get('tag_name', '')})
    out.sort(key=lambda e: vkey(e['name']), reverse=True)
    os.makedirs(os.path.dirname(CACHE), exist_ok=True)
    write_json(CACHE, {'at': time.time(), 'engines': out})
    return out


def kept():
    out = []
    for d in sorted(glob.glob(os.path.join(ENGINES, '*', 'wine'))):
        name = os.path.basename(os.path.dirname(d))
        out.append({'name': name, 'version': version_label(d)})
    return out


def status(refresh=False):
    w = wrapper()
    cur = current_name()
    try:
        pub = published(refresh)
        offline = False
    except Exception:
        pub, offline = [], True
    for e in pub:
        e['current'] = e['name'] == cur
        e['newer'] = vkey(e['name']) > vkey(cur)
    return {'current': cur, 'version': version_label(wine_dir()), 'published': pub, 'offline': offline,
            'kept': kept(), 'trial': read_json(TRIAL), 'wineRunning': wine_running(),
            'freeGB': round(shutil.disk_usage(os.path.dirname(w)).free / 1e9, 1), 'needGB': ET['minFreeGB']}


def sha256(path):
    h = hashlib.sha256()
    with open(path, 'rb') as f:
        for chunk in iter(lambda: f.read(1 << 20), b''):
            h.update(chunk)
    return h.hexdigest()


def take_snapshot(reason):
    r = subprocess.run([sys.executable, '-I', os.path.join(HERE, 'snapctl.py'), 'take', '--reason', reason],
                       capture_output=True, text=True, timeout=1800)
    if r.returncode != 0:
        raise EngineError(f'couldn\'t snapshot Windows first: {r.stderr.strip()[-200:]}')
    return json.loads(r.stdout).get('id')


def fetch(e):
    os.makedirs(CFG['downloads'], exist_ok=True)
    dest = os.path.join(CFG['downloads'], e['file'])
    if not (os.path.isfile(dest) and sha256(dest) == e['sha256']):
        log(f"downloading {e['url']}")
        r = subprocess.run(['/usr/bin/curl', '-fL', '--proto', '=https', '--proto-redir', '=https', '--max-time', '3600',
                            '-o', dest + '.part', e['url']], capture_output=True, text=True)
        if r.returncode != 0:
            raise EngineError(f'download failed: {r.stderr.strip()[-200:]}')
        os.replace(dest + '.part', dest)
    got = sha256(dest)
    if got != e['sha256']:
        os.remove(dest)
        raise EngineError('the download doesn\'t match its published checksum; not used')
    log(f"verified {e['file']} sha256 {got}")
    return dest


def unpack(tar, name):
    stage = os.path.join(ENGINES, f'.unpack-{name}')
    if os.path.exists(stage):
        shutil.rmtree(stage)
    os.makedirs(stage)
    r = subprocess.run(['/usr/bin/tar', '-xJf', tar, '-C', stage], capture_output=True, text=True, timeout=1800)
    bundle = os.path.join(stage, 'wswine.bundle')
    if r.returncode != 0 or not os.path.isfile(os.path.join(bundle, 'bin/wine')):
        shutil.rmtree(stage, ignore_errors=True)
        raise EngineError('the engine download didn\'t contain a Wine engine')
    subprocess.run(['/usr/bin/xattr', '-dr', 'com.apple.quarantine', bundle], capture_output=True)
    target = os.path.join(ENGINES, name)
    os.makedirs(target, exist_ok=True)
    os.rename(bundle, os.path.join(target, 'wine'))
    shutil.rmtree(stage, ignore_errors=True)
    return os.path.join(target, 'wine')


def swap_in(name, new_wine):
    w = wrapper()
    old = current_name()
    live = wine_dir()
    park = os.path.join(ENGINES, old)
    os.makedirs(park, exist_ok=True)
    if os.path.exists(os.path.join(park, 'wine')):
        raise EngineError(f'{old} is already kept in the engines folder; remove it first')
    os.rename(live, os.path.join(park, 'wine'))
    try:
        os.rename(new_wine, live)
    except OSError:
        os.rename(os.path.join(park, 'wine'), live)
        raise
    shutil.rmtree(os.path.dirname(new_wine), ignore_errors=True)
    set_plist(w, {'GameLibraryEngine': name})
    log(f'switched engine {old} -> {name}')
    return old


def preflight():
    if wine_running():
        raise EngineError('quit Steam and your games first (Wine is running)')


def cmd_try(name):
    if read_json(TRIAL):
        raise EngineError('a trial is already running; keep it or go back first')
    preflight()
    e = next((x for x in published() if x['name'] == name), None)
    if not e:
        raise EngineError(f'{name} isn\'t a published engine with a checksum')
    if e['name'] == current_name():
        raise EngineError('that engine is already in use')
    free = shutil.disk_usage(ENGINES if os.path.isdir(ENGINES) else CFG['base']).free / 1e9
    if free < ET['minFreeGB']:
        raise EngineError(f'needs about {ET["minFreeGB"]} GB free')
    os.makedirs(ENGINES, exist_ok=True)
    before = version_label(wine_dir())
    snap = take_snapshot(f'Before trying Wine engine {name}')
    tar = None
    new_wine = os.path.join(ENGINES, name, 'wine')
    if os.path.isfile(os.path.join(new_wine, 'bin/wine')):
        log(f'using the kept copy of {name}')
    else:
        tar = fetch(e)
        new_wine = unpack(tar, name)
    after = version_label(new_wine)
    preflight()
    old = swap_in(name, new_wine)
    trial = {'from': old, 'to': name, 'fromVersion': before, 'toVersion': after, 'snapshot': snap,
             'started': time.strftime('%Y-%m-%dT%H:%M:%S')}
    write_json(TRIAL, trial)
    if tar:
        os.remove(tar)
    return trial


def compare():
    t = read_json(TRIAL) or {}
    sess = load_module('sessionctl')
    games = []
    root = os.path.join(CFG['perf'], 'sessions')
    for d in sorted(glob.glob(os.path.join(root, '*'))):
        gid = os.path.basename(d)
        if not GAMECFG.GAME_ID.fullmatch(gid):
            continue
        history = sess.sessions(gid)
        groups = {g['engine']: g for g in sess.by_engine(history)}
        if t:
            caps = {}
            for x in history:
                if not sess.qualifies(x):
                    continue
                a = x.get('applied') or {}
                side = 'before' if a.get('engine') == t['fromVersion'] else 'after' if a.get('engine') == t['toVersion'] else None
                if side:
                    caps.setdefault(a.get('fpsCap') or 0, {'before': [], 'after': []})[side].append(x)
            both = [c for c, v in caps.items() if v['before'] and v['after']]
            if both:
                cap = max(both, key=lambda c: (len(caps[c]['after']), len(caps[c]['before'])))
                pick = caps[cap]
                same_cap = True
            else:
                cap = None
                pick = {'before': [x for v in caps.values() for x in v['before']],
                        'after': [x for v in caps.values() for x in v['after']]}
                same_cap = False
            before = sess.by_engine(pick['before'])
            after = sess.by_engine(pick['after'])
            if before or after:
                games.append({'game': gid, 'cap': cap, 'sameCap': same_cap,
                              'before': before[0] if before else None, 'after': after[0] if after else None})
        elif groups:
            games.append({'game': gid, 'engines': list(groups.values())})
    enough = bool(t) and any(g.get('after') and g['after']['sessions'] >= ET['minSessions'] for g in games)
    return {'trial': t or None, 'games': games, 'minSessions': ET['minSessions'], 'enough': enough}


def cmd_keep():
    t = read_json(TRIAL)
    if not t:
        raise EngineError('no engine trial is running')
    os.remove(TRIAL)
    log(f"kept engine {t['to']} (previous {t['from']} stays in {ENGINES})")
    return {'kept': t['to'], 'previous': t['from']}


def cmd_back(restore_windows):
    t = read_json(TRIAL)
    if not t:
        raise EngineError('no engine trial is running')
    preflight()
    if restore_windows and not t.get('snapshot'):
        raise EngineError('there is no snapshot from before the trial to restore')
    src = os.path.join(ENGINES, t['from'], 'wine')
    if not os.path.isdir(src):
        raise EngineError(f"the previous engine isn't in {ENGINES} any more")
    live = wine_dir()
    park = os.path.join(ENGINES, t['to'])
    os.makedirs(park, exist_ok=True)
    if os.path.exists(os.path.join(park, 'wine')):
        shutil.rmtree(os.path.join(park, 'wine'))
    os.rename(live, os.path.join(park, 'wine'))
    os.rename(src, live)
    os.rmdir(os.path.dirname(src))
    set_plist(wrapper(), {'GameLibraryEngine': t['from']})
    log(f"went back to engine {t['from']} (trial engine {t['to']} kept in {ENGINES})")
    out = {'back': t['from'], 'trialEngine': t['to'], 'restored': None}
    if restore_windows and t.get('snapshot'):
        r = subprocess.run([sys.executable, '-I', os.path.join(HERE, 'snapctl.py'), 'restore', t['snapshot']],
                           capture_output=True, text=True, timeout=3600)
        if r.returncode != 0:
            os.remove(TRIAL)
            raise EngineError(f"engine switched back, but restoring Windows failed: {r.stderr.strip()[-200:]}")
        out['restored'] = t['snapshot']
        log(f"restored Windows snapshot {t['snapshot']}")
    os.remove(TRIAL)
    return out


def trash(path):
    if os.path.exists('/usr/bin/trash'):
        r = subprocess.run(['/usr/bin/trash', path], capture_output=True, text=True)
        if r.returncode == 0:
            return
    dest = os.path.join(os.path.expanduser('~/.Trash'), f'{os.path.basename(path)} {time.strftime("%H.%M.%S")}')
    shutil.move(path, dest)


def cmd_remove(name):
    t = read_json(TRIAL) or {}
    if name in (current_name(), t.get('from'), t.get('to')):
        raise EngineError('that engine is in use or part of a running trial')
    d = os.path.join(ENGINES, name)
    if not os.path.isdir(os.path.join(d, 'wine')):
        raise EngineError('no such kept engine')
    trash(d)
    log(f'moved kept engine {name} to the Trash')
    return {'removed': name}


def main(argv):
    if len(argv) < 2:
        die(USAGE)
    cmd, args = argv[1], argv[2:]
    try:
        if cmd == 'status':
            out = status('--refresh' in args)
        elif cmd == 'try' and len(args) == 1 and NAME_RE.fullmatch(args[0]):
            out = cmd_try(args[0])
        elif cmd == 'upstream':
            have = {e['name']: e['sha256'] for e in pinned()}
            ups = upstream(refresh=True)
            out = {'new': [e for e in ups if e['name'] not in have],
                   'changed': [e for e in ups if e['name'] in have and have[e['name']] != e['sha256']]}
        elif cmd == 'compare':
            out = compare()
        elif cmd == 'keep':
            out = cmd_keep()
        elif cmd == 'back':
            out = cmd_back('--restore-windows' in args)
        elif cmd == 'remove' and len(args) == 1 and NAME_RE.fullmatch(args[0]):
            out = cmd_remove(args[0])
        else:
            die(USAGE)
    except EngineError as e:
        log(f'error: {e}')
        die(str(e), 1)
    print(json.dumps(out))


if __name__ == '__main__':
    main(sys.argv)
