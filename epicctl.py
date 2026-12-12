#!/usr/bin/env python3
USAGE = """\
epicctl.py status                 {"signedIn", "account", "tool"} (local files only, instant)
epicctl.py login                  reads the authorizationCode (or the whole JSON Epic shows) on stdin
epicctl.py logout
epicctl.py library [--cached]     owned Windows games + art + install state (online unless --cached)
epicctl.py install APP            download/install or update (one at a time; others wait, "queued")
epicctl.py cancel APP             stop an install (Legendary resumes it next time); a queued one is dropped
epicctl.py uninstall APP          remove from Legendary, game folder to the Trash
epicctl.py info APP               installed game: paths, exe, process match (no secrets)
epicctl.py launch-bat APP OUT [--override-exe REL]  write a .bat (mode 600) that starts the game with its Epic login
epicctl.py played APP SECONDS     add a finished session to epic/playtime.json
"""
import fcntl
import importlib.util
import json
import os
import re
import signal
import subprocess
import sys
import time

sys.dont_write_bytecode = True

HERE = os.path.dirname(os.path.realpath(__file__))
_spec = importlib.util.spec_from_file_location('gamecfg', os.path.join(HERE, 'gamecfg.py'))
GAMECFG = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(GAMECFG)
try:
    PATHS = GAMECFG.resolve()
except GAMECFG.ConfigError as e:
    sys.exit(f'epicctl: {e}')
WRAPPER = PATHS['wrapper']
PREFIX = PATHS['prefix']
GAMES_DIR = PATHS['epicGames']
LEGENDARY = os.path.join(PATHS['tools'], 'legendary')
EPIC = PATHS['epic']
CFG = os.path.join(EPIC, 'legendary')
ART = os.path.join(EPIC, 'art')
PROGRESS = os.path.join(EPIC, 'progress')
LIBRARY = os.path.join(EPIC, 'library.json')
PLAYTIME = os.path.join(EPIC, 'playtime.json')
LOG = os.path.join(PATHS['logs'], 'epic.log')
PROFILECTL = os.path.join(HERE, 'profilectl.py')

APP_RE = re.compile(r'[A-Za-z0-9_.-]{1,80}')


def die(msg, code=1):
    print(msg, file=sys.stderr)
    sys.exit(code)


def log(msg):
    os.makedirs(os.path.dirname(LOG), exist_ok=True)
    with open(LOG, 'a', encoding='utf-8') as f:
        f.write(f"{time.strftime('%Y-%m-%d %H:%M:%S')} {msg}\n")


def read_json(path, default=None):
    try:
        with open(path, encoding='utf-8') as f:
            return json.load(f)
    except (OSError, ValueError):
        return default


def write_json(path, data):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    tmp = path + '.tmp'
    with open(tmp, 'w', encoding='utf-8') as f:
        json.dump(data, f, indent=1)
    os.replace(tmp, path)


def check_app(app):
    if not APP_RE.fullmatch(app or ''):
        die(f'bad Epic app name: {app!r}')
    return app


def lgd_env(extra=None):
    os.makedirs(CFG, mode=0o700, exist_ok=True)
    os.chmod(CFG, 0o700)
    env = dict(os.environ)
    env['LEGENDARY_CONFIG_PATH'] = CFG
    env['BROWSER'] = '/usr/bin/true'
    if not (env.get('LC_ALL') or env.get('LANG')):
        env['LANG'] = mac_locale()
    env.pop('PYTHONPATH', None)
    if extra:
        env.update(extra)
    return env


def mac_locale():
    try:
        loc = subprocess.run(['/usr/bin/defaults', 'read', '-g', 'AppleLocale'], capture_output=True, text=True,
                             timeout=5).stdout.strip().split('@')[0]
    except (OSError, subprocess.SubprocessError):
        loc = ''
    return f'{loc}.UTF-8' if re.fullmatch(r'[a-z]{2,3}_[A-Z]{2}', loc) else 'en_US.UTF-8'


def legendary(args, stdin=None, timeout=300):
    if not os.path.exists(LEGENDARY):
        r = subprocess.run(['/usr/bin/python3', '-I', os.path.join(HERE, 'wrapperctl.py'), 'legendary'],
                           capture_output=True, text=True)
        if r.returncode != 0 or not os.path.exists(LEGENDARY):
            die(f'Legendary is not installed and couldn\'t be downloaded: {(r.stderr or r.stdout).strip()[-300:]}')
    os.makedirs(CFG, exist_ok=True)
    p = subprocess.run([LEGENDARY] + args, input=stdin, capture_output=True, text=True,
                       env=lgd_env(), cwd=CFG, timeout=timeout)
    return p.returncode, p.stdout, p.stderr


ACTIVE = ('starting', 'downloading', 'verifying')
SLOT = os.path.join(EPIC, 'progress', '.install-slot')


def install_slot(app):
    os.makedirs(os.path.dirname(SLOT), exist_ok=True)
    f = open(SLOT, 'a')
    try:
        fcntl.flock(f, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        f.close()
        return None
    for name in os.listdir(os.path.dirname(SLOT)):
        if name.endswith('.json') and name[:-5] != app:
            st = read_json(os.path.join(os.path.dirname(SLOT), name), {}) or {}
            if st.get('state') in ACTIVE and st.get('pid') and _alive(st['pid']):
                f.close()
                return None
    return f


def lgd_error(lines, rc):
    msgs = [m.group(1).strip() for ln in lines if (m := re.search(r'\] (?:CRITICAL|ERROR): (.+)', ln))]
    if not msgs:
        return f'Legendary stopped with exit code {rc}'
    msg = msgs[-1]
    if 'installed data lock' in msg:
        return 'another Epic download or uninstall was running (Legendary changes one game at a time); try again'
    return msg


def tool_version():
    target = os.path.realpath(LEGENDARY)
    m = re.search(r'legendary-([\d.]+)', target)
    return m.group(1) if m else None


def account():
    u = read_json(os.path.join(CFG, 'user.json')) or {}
    return u.get('displayName')


def installed():
    return read_json(os.path.join(CFG, 'installed.json'), {}) or {}


def win_path(p):
    p = os.path.realpath(p)
    for base in (os.path.realpath(os.path.join(PREFIX, 'drive_c')),
                 os.path.realpath(os.path.join(WRAPPER, 'Contents', 'drive_c'))):
        if p == base or p.startswith(base + '/'):
            return 'C:' + (p[len(base):] or '/').replace('/', '\\')
    return 'Z:' + p.replace('/', '\\')


def match_fragment(install_path):
    return win_path(install_path).lower().rstrip('\\') + '\\'


def cmd_status():
    print(json.dumps({'tool': tool_version(), 'signedIn': account() is not None, 'account': account()}))


def cmd_login():
    raw = sys.stdin.read().strip()
    code = raw
    if raw.startswith('{'):
        try:
            code = json.loads(raw).get('authorizationCode') or ''
        except ValueError:
            code = ''
    code = code.strip().strip('"')
    if not re.fullmatch(r'[0-9a-fA-F]{20,64}', code):
        print(json.dumps({'ok': False, 'error': "That doesn't look like the authorizationCode. Copy the value "
                                                "after \"authorizationCode\" (letters and digits only)."}))
        return
    rc, out, err = legendary(['auth', '--disable-webview'], stdin=code + '\n', timeout=120)
    name = account()
    ok = rc == 0 and name is not None and 'Login attempt failed' not in err
    log(f'login: {"ok, signed in as " + name if ok else "failed (exit " + str(rc) + ")"}')
    if ok:
        print(json.dumps({'ok': True, 'account': name}))
    else:
        last = [ln for ln in (err or '').splitlines() if 'ERROR' in ln or 'CRITICAL' in ln]
        print(json.dumps({'ok': False, 'error': (last[-1].split(': ', 1)[-1] if last else 'Epic refused the code. '
                          'Codes work once and expire after a few minutes: open the sign-in page again.')}))


def cmd_logout():
    rc, _, err = legendary(['auth', '--delete'], timeout=60)
    log(f'logout: exit {rc}')
    print(json.dumps({'ok': rc == 0 and account() is None}))


def pick_image(meta, kinds):
    imgs = {i.get('type'): i.get('url') for i in (meta or {}).get('keyImages', []) if i.get('url')}
    for k in kinds:
        if imgs.get(k):
            return imgs[k]
    return None


def fetch_art(app, kind, url, w, h):
    if not url:
        return None
    path = os.path.join(ART, f'{app}_{kind}.jpg')
    if os.path.exists(path) and os.path.getsize(path) > 1000:
        return path
    os.makedirs(ART, exist_ok=True)
    tmp = path + '.part'
    for u in (f'{url}?w={w}&h={h}&resize=1&quality=high', url):
        r = subprocess.run(['/usr/bin/curl', '-sfL', '--max-time', '30', '-o', tmp, u])
        if r.returncode == 0 and os.path.exists(tmp) and os.path.getsize(tmp) > 1000:
            os.replace(tmp, path)
            return path
    if os.path.exists(tmp):
        os.remove(tmp)
    return None


def game_entry(app, title, meta, inst, store=None):
    meta = meta or {}
    e = {
        'id': f'epic-{app}', 'app': app, 'title': title,
        'developer': meta.get('developer'),
        'installed': inst is not None,
        'installPath': inst.get('install_path') if inst else None,
        'installSize': inst.get('install_size', 0) if inst else 0,
        'version': inst.get('version') if inst else None,
        'needsVerification': bool(inst and inst.get('needs_verification')),
        'thirdPartyStore': store,
        'cover': fetch_art(app, 'cover', pick_image(meta, ['DieselGameBoxTall', 'OfferImageTall']), 600, 900),
        'hero': fetch_art(app, 'hero', pick_image(meta, ['DieselGameBox', 'OfferImageWide', 'DieselStoreFrontWide']),
                          1920, 1080),
        'logo': fetch_art(app, 'logo', pick_image(meta, ['DieselGameBoxLogo']), 800, 400),
    }
    if inst:
        e['match'] = match_fragment(inst['install_path'])
    return e


def cmd_library(cached):
    if cached:
        lib = read_json(LIBRARY, {'games': []})
        inst = installed()
        for g in lib.get('games', []):
            i = inst.get(g['app'])
            g['installed'] = i is not None
            g['installPath'] = i.get('install_path') if i else None
            g['installSize'] = i.get('install_size', 0) if i else 0
            if i:
                g['match'] = match_fragment(i['install_path'])
        print(json.dumps(lib))
        return
    if account() is None:
        die('not signed in to Epic')
    rc, out, err = legendary(['list', '--json', '--platform', 'Windows'], timeout=300)
    if rc != 0:
        tail = [ln for ln in err.splitlines() if 'ERROR' in ln or 'CRITICAL' in ln]
        die(f'legendary list failed (exit {rc}): {tail[-1] if tail else err.strip()[-300:]}')
    try:
        items = json.loads(out)
    except ValueError:
        die('legendary list returned no JSON')
    inst = installed()
    games = []
    for it in items:
        app = it.get('app_name')
        if not app or not APP_RE.fullmatch(app):
            continue
        meta = it.get('metadata') or {}
        attrs = meta.get('customAttributes') or {}
        store = (attrs.get('ThirdPartyManagedApp') or {}).get('value')
        games.append(game_entry(app, it.get('app_title') or app, meta, inst.get(app), store))
    lib = {'updated': time.strftime('%Y-%m-%dT%H:%M:%S'), 'account': account(), 'games': games}
    write_json(LIBRARY, lib)
    log(f'library: {len(games)} games, {sum(g["installed"] for g in games)} installed')
    print(json.dumps(lib))


def progress_path(app):
    return os.path.join(PROGRESS, f'{app}.json')


def cmd_install(app):
    check_app(app)
    if account() is None:
        die('not signed in to Epic')
    os.makedirs(PROGRESS, exist_ok=True)
    lock = os.path.join(PROGRESS, f'{app}.lock')
    try:
        os.mkdir(lock)
    except FileExistsError:
        prev = read_json(progress_path(app), {})
        pid = prev.get('pid')
        if pid and _alive(pid):
            die(f'{app} is already being installed (pid {pid})')
        os.rmdir(lock)
        os.mkdir(lock)
    os.makedirs(GAMES_DIR, exist_ok=True)
    prev = read_json(progress_path(app), {}) or {}
    state = {'app': app, 'state': 'starting', 'percent': prev.get('percent', 0.0) if prev.get('state') == 'paused' else 0.0,
             'etaSec': None, 'downloadedMiB': 0.0, 'totalMiB': prev.get('totalMiB'), 'speedMiB': None, 'error': None,
             'pid': os.getpid(), 'started': time.strftime('%Y-%m-%dT%H:%M:%S'), 'warnings': []}
    proc = []

    def on_term(*_):
        state['cancelled'] = True
        for p_ in proc:
            try:
                p_.send_signal(signal.SIGINT)
            except OSError:
                pass
    signal.signal(signal.SIGTERM, on_term)

    slot = install_slot(app)
    if slot is None:
        state['state'] = 'queued'
        write_json(progress_path(app), state)
        log(f'{app}: queued; another game is downloading (Legendary installs one at a time)')
        while slot is None and not state.get('cancelled'):
            time.sleep(2)
            slot = install_slot(app)
        if slot is None:
            if prev.get('state') == 'paused':
                write_json(progress_path(app), prev)
            else:
                try:
                    os.remove(progress_path(app))
                except OSError:
                    pass
            os.rmdir(lock)
            log(f'{app}: taken out of the queue')
            return
    state['state'] = 'starting'
    write_json(progress_path(app), state)
    update = app in installed()
    log(f'{"update" if update else "install"} {app}: to {GAMES_DIR}')
    args = [LEGENDARY, 'install', app, '--base-path', GAMES_DIR, '--platform', 'Windows', '-y', '--skip-sdl']
    p = subprocess.Popen(args, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                         text=True, env=lgd_env(), cwd=CFG, bufsize=1)
    proc.append(p)
    if state.get('cancelled'):
        on_term()
    state.update(lgdPid=p.pid)
    write_json(progress_path(app), state)

    last_write = 0.0
    tail = []
    re_size = re.compile(r'Download size: ([\d.]+) (MiB|GiB)')
    re_prog = re.compile(r'= Progress: ([\d.]+)% .*ETA: (\d+):(\d+):(\d+)')
    re_dl = re.compile(r'- Downloaded: ([\d.]+) MiB')
    re_speed = re.compile(r'\+ Download\s+- ([\d.]+) MiB/s')
    re_warn = re.compile(r'\] WARNING: (.+)')
    for line in p.stdout:
        line = line.rstrip('\n')
        tail = (tail + [line])[-40:]
        if m := re_warn.search(line):
            w = m.group(1).strip()
            if not w.startswith('Getting locale failed') and w not in state['warnings']:
                state['warnings'].append(w)
                log(f'{app}: Legendary says: {w}')
        if m := re_size.search(line):
            v = float(m.group(1))
            state['totalMiB'] = v * 1024 if m.group(2) == 'GiB' else v
        elif m := re_prog.search(line):
            state['state'] = 'downloading'
            state['percent'] = float(m.group(1))
            state['etaSec'] = int(m.group(2)) * 3600 + int(m.group(3)) * 60 + int(m.group(4))
        elif m := re_dl.search(line):
            state['downloadedMiB'] = float(m.group(1))
        elif m := re_speed.search(line):
            state['speedMiB'] = float(m.group(1))
        elif line.startswith('Verification progress') or 'Verifying "' in line or 'switching to repair mode' in line:
            state['state'] = 'verifying'
        if time.time() - last_write > 1:
            write_json(progress_path(app), state)
            last_write = time.time()
    rc = p.wait()
    with open(LOG, 'a', encoding='utf-8') as f:
        f.write(''.join(f'    | {ln}\n' for ln in tail[-15:]))
    done = rc == 0 and app in installed() and not installed()[app].get('needs_verification')
    if done:
        state.update(state='installed', percent=100.0, etaSec=0)
        log(f'{app}: installed at {installed()[app]["install_path"]}')
        r = subprocess.run(['/usr/bin/python3', '-I', PROFILECTL, 'autoprofile', f'epic-{app}'],
                           capture_output=True, text=True)
        log(f'{app}: profile: {(r.stdout or r.stderr).strip()[:300]}')
    elif state.get('cancelled'):
        state.update(state='paused')
        log(f'{app}: stopped by you; Legendary resumes it next time')
    else:
        state.update(state='failed', error=lgd_error(tail, rc))
        log(f'{app}: install failed: {state["error"]}')
    write_json(progress_path(app), state)
    slot.close()
    os.rmdir(lock)


def _alive(pid):
    try:
        os.kill(int(pid), 0)
        return True
    except (OSError, ValueError):
        return False


def cmd_cancel(app):
    check_app(app)
    st = read_json(progress_path(app), {})
    pid = st.get('pid')
    if not pid or not _alive(pid):
        print(json.dumps({'ok': False, 'error': 'not installing'}))
        return
    st['cancelled'] = True
    write_json(progress_path(app), st)
    os.kill(int(pid), signal.SIGTERM)
    print(json.dumps({'ok': True}))


def cmd_uninstall(app):
    check_app(app)
    inst = installed().get(app)
    if not inst:
        die(f'{app} is not installed')
    path = os.path.realpath(inst['install_path'])
    slot = install_slot(app)
    if slot is None:
        die('a game is downloading right now, and Legendary changes one game at a time: pause it or let it finish, '
            'then uninstall')
    rc, so, err = legendary(['uninstall', app, '-y', '--keep-files'], timeout=120)
    slot.close()
    if rc != 0 or app in installed():
        die(f'uninstall failed: {lgd_error((so + err).splitlines(), rc)}')
    trashed = False
    if path.startswith(os.path.realpath(GAMES_DIR) + '/') and os.path.isdir(path):
        trashed = subprocess.run(['/usr/bin/trash', path]).returncode == 0
    try:
        os.remove(progress_path(app))
    except OSError:
        pass
    log(f'uninstall {app}: {"folder moved to the Trash" if trashed else "folder left at " + path}')
    print(json.dumps({'ok': True, 'trashed': trashed, 'path': path}))


def cmd_info(app):
    check_app(app)
    inst = installed().get(app)
    if not inst:
        die(f'epic-{app} is not installed', 2)
    path = inst['install_path']
    exe = (inst.get('executable') or '').replace('\\', '/').lstrip('/')
    print(json.dumps({
        'id': f'epic-{app}', 'app': app, 'title': inst.get('title') or app,
        'installPath': path, 'winPath': win_path(path),
        'folder': os.path.basename(path.rstrip('/')), 'exe': exe,
        'match': match_fragment(path), 'needsVerification': bool(inst.get('needs_verification')),
    }))


def bat_arg(a):
    a = a.replace('%', '%%')
    if re.search(r'[\s&|<>^()]', a) and not (a.startswith('"') and a.endswith('"')):
        if '=' in a and not a.startswith('-'):
            return f'"{a}"'
        if '=' in a:
            k, v = a.split('=', 1)
            return f'{k}="{v}"'
        return f'"{a}"'
    return a


def cmd_launch_bat(app, out, override=None):
    check_app(app)
    if app not in installed():
        die(f'epic-{app} is not installed', 2)
    extra = []
    if override:
        if override.startswith('/') or '..' in override.replace('\\', '/').split('/'):
            die('--override-exe must be a path inside the game folder', 2)
        extra = ['--override-exe', override]
    rc, so, err = legendary(['launch', app, '--json', '--no-wine'] + extra, timeout=120)
    if rc != 0 or not so.strip().startswith('{'):
        reason = lgd_error(err.splitlines(), rc)
        if 'out of date' in reason.lower() or 'update' in reason.lower():
            reason = 'an update is available; install it from Epic Games… first'
        log(f'launch {app}: refused: {reason}')
        die(reason, 3)
    params = json.loads(so)
    gdir = params.get('game_directory') or installed()[app]['install_path']
    exe = os.path.join(gdir, params.get('game_executable', ''))
    wdir = params.get('working_directory') or os.path.dirname(exe)
    args = []
    for a in (params.get('game_parameters') or []) + (params.get('egl_parameters') or []) + \
            (params.get('user_parameters') or []):
        if m := re.match(r'^(-[^=]+=)(/.+)$', a):
            a = m.group(1) + win_path(m.group(2))
        args.append(bat_arg(a))
    lines = ['@echo off', f'cd /d "{win_path(wdir)}"',
             f'start "" "{win_path(exe)}" ' + ' '.join(args)]
    fd = os.open(out, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, 'w', encoding='utf-8', newline='') as f:
        f.write('\r\n'.join(lines) + '\r\n')
    log(f'launch {app}: {win_path(exe)} ({len(args)} arguments; login arguments not logged)')
    print(json.dumps({'exe': win_path(exe), 'dir': win_path(wdir), 'match': match_fragment(gdir)}))


def cmd_played(app, seconds):
    check_app(app)
    pt = read_json(PLAYTIME, {}) or {}
    e = pt.get(app) or {'seconds': 0}
    e['seconds'] = int(e.get('seconds', 0)) + max(0, int(float(seconds)))
    e['lastPlayed'] = int(time.time())
    pt[app] = e
    write_json(PLAYTIME, pt)
    print(json.dumps(e))


def main(argv):
    if len(argv) < 2:
        die(USAGE)
    cmd, rest = argv[1], argv[2:]
    if cmd == 'status':
        cmd_status()
    elif cmd == 'login':
        cmd_login()
    elif cmd == 'logout':
        cmd_logout()
    elif cmd == 'library':
        cmd_library('--cached' in rest)
    elif cmd in ('install', 'cancel', 'uninstall', 'info') and len(rest) == 1:
        {'install': cmd_install, 'cancel': cmd_cancel, 'uninstall': cmd_uninstall, 'info': cmd_info}[cmd](rest[0])
    elif cmd == 'launch-bat' and len(rest) == 2:
        cmd_launch_bat(rest[0], rest[1])
    elif cmd == 'launch-bat' and len(rest) == 4 and rest[2] == '--override-exe':
        cmd_launch_bat(rest[0], rest[1], rest[3])
    elif cmd == 'played' and len(rest) == 2:
        cmd_played(rest[0], rest[1])
    else:
        die(USAGE)


if __name__ == '__main__':
    main(sys.argv)
