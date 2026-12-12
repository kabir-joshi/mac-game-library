#!/usr/bin/env python3
USAGE = """\
wrapperctl.py status         what is set up: developer tools, Wine wrapper, Steam, Legendary, setup progress (JSON)
wrapperctl.py setup [--no-steam]
                             download and build the Wine wrapper (Sikarugir template with D3DMetal + Wine engine),
                             create Windows inside it, install Steam silently, download Legendary.
                             Progress goes to <logs>/setup.json
wrapperctl.py legendary      download Legendary only (checksum checked)
"""
import hashlib
import importlib.util
import json
import os
import plistlib
import re
import shutil
import signal
import subprocess
import sys
import time

sys.dont_write_bytecode = True
HERE = os.path.dirname(os.path.realpath(__file__))
spec = importlib.util.spec_from_file_location('gamecfg', os.path.join(HERE, 'gamecfg.py'))
GAMECFG = importlib.util.module_from_spec(spec)
spec.loader.exec_module(GAMECFG)

STEPS = ['Checking your Mac', 'Downloading the Wine template', 'Downloading the Wine engine', 'Putting the wrapper together',
         'Creating Windows', 'Downloading Steam', 'Installing Steam', 'Downloading Legendary', 'Finishing']
NEED_FREE = 3 * 1024 ** 3


class SetupError(Exception):
    pass


def paths():
    try:
        return GAMECFG.resolve()
    except GAMECFG.ConfigError as e:
        sys.exit(f'wrapperctl: {e}')


def progress_file(p):
    return os.path.join(p['logs'], 'setup.json')


def read_progress(p):
    try:
        with open(progress_file(p), encoding='utf-8') as f:
            return json.load(f)
    except (OSError, ValueError):
        return None


def alive(pid):
    try:
        os.kill(int(pid), 0)
        return True
    except (OSError, ValueError, TypeError):
        return False


class Progress:
    def __init__(self, p, steps):
        self.path = progress_file(p)
        os.makedirs(os.path.dirname(self.path), exist_ok=True)
        self.state = {'state': 'running', 'pid': os.getpid(), 'steps': steps, 'step': 0, 'fraction': None,
                      'detail': '', 'error': None, 'started': time.time(), 'updated': time.time()}
        self.write()

    def write(self):
        self.state['updated'] = time.time()
        tmp = self.path + '.tmp'
        with open(tmp, 'w', encoding='utf-8') as f:
            json.dump(self.state, f)
        os.replace(tmp, self.path)

    def step(self, name, detail=''):
        self.state['step'] = self.state['steps'].index(name)
        self.state['fraction'] = None
        self.state['detail'] = detail
        self.write()
        log(f'{name}{": " + detail if detail else ""}')

    def frac(self, x, detail=None):
        self.state['fraction'] = max(0.0, min(1.0, x))
        if detail is not None:
            self.state['detail'] = detail
        self.write()

    def finish(self, error=None):
        self.state['state'] = 'failed' if error else 'done'
        self.state['error'] = error
        self.state['fraction'] = None
        self.write()


LOGFILE = None


def log(msg):
    line = time.strftime('%Y-%m-%d %H:%M:%S') + ' setup: ' + msg
    print(line, flush=True)
    if LOGFILE:
        with open(LOGFILE, 'a', encoding='utf-8') as f:
            f.write(line + '\n')


def clt_installed():
    r = subprocess.run(['/usr/bin/xcode-select', '-p'], capture_output=True, text=True)
    return r.returncode == 0 and os.path.isdir(r.stdout.strip())


def curl_json(url):
    r = subprocess.run(['/usr/bin/curl', '-fsSL', '--proto', '=https', '-H', 'Accept: application/vnd.github+json', url],
                       capture_output=True, text=True, timeout=60)
    if r.returncode != 0:
        raise SetupError(f'couldn\'t reach {url.split("/")[2]} (curl exit {r.returncode}); check your internet connection')
    try:
        return json.loads(r.stdout)
    except ValueError:
        raise SetupError(f'unexpected answer from {url}')


def sha256(path):
    h = hashlib.sha256()
    with open(path, 'rb') as f:
        for chunk in iter(lambda: f.read(1 << 20), b''):
            h.update(chunk)
    return h.hexdigest()


def download(url, dest, prog, size=None, sha=None, label=''):
    part = dest + '.part'
    if os.path.exists(dest) and sha and sha256(dest) == sha:
        log(f'{os.path.basename(dest)} already downloaded and checked')
        return dest
    for f in (dest, part):
        if os.path.exists(f):
            os.remove(f)
    proc = subprocess.Popen(['/usr/bin/curl', '-fL', '--proto', '=https', '--retry', '3', '-s', '-o', part, url])
    while proc.poll() is None:
        if size and os.path.exists(part):
            got = os.path.getsize(part)
            prog.frac(got / size, f'{label}{got / 1048576:.0f} of {size / 1048576:.0f} MB')
        time.sleep(0.5)
    if proc.returncode != 0:
        raise SetupError(f'download failed (curl exit {proc.returncode}): {url}')
    if sha:
        got = sha256(part)
        if got != sha:
            os.replace(part, dest + '.bad')
            raise SetupError(f'{os.path.basename(dest)} has the wrong checksum ({got[:16]}…, expected {sha[:16]}…); '
                             f'not used, kept as {os.path.basename(dest)}.bad')
    os.replace(part, dest)
    return dest


def version_key(name):
    return [int(x) for x in re.findall(r'\d+', name)]


def template_asset(w):
    rel = curl_json(f'https://api.github.com/repos/{w["templateRepo"]}/releases/tags/{w["templateTag"]}')
    assets = [a for a in rel.get('assets', []) if a.get('name', '').startswith(w['templatePrefix'])
              and a['name'].endswith('.tar.xz')]
    if not assets:
        raise SetupError(f'no template found in {w["templateRepo"]} {w["templateTag"]}')
    a = max(assets, key=lambda a: version_key(a['name']))
    digest = a.get('digest') or ''
    if not digest.startswith('sha256:'):
        raise SetupError(f'{a["name"]} has no published checksum, so it isn\'t used')
    return a['browser_download_url'], a['name'], a.get('size'), digest[7:]


def run(cmd, timeout, env=None, cwd=None):
    r = subprocess.run(cmd, capture_output=True, text=True, timeout=timeout, env=env, cwd=cwd)
    if LOGFILE:
        with open(LOGFILE, 'a', encoding='utf-8') as f:
            f.write(r.stdout + r.stderr)
    return r


def wine_env(app):
    env = dict(os.environ)
    env['WINEPREFIX'] = os.path.join(app, 'Contents/SharedSupport/prefix')
    env['DYLD_FALLBACK_LIBRARY_PATH'] = os.path.join(app, 'Contents/Frameworks')
    return env


def stop_wine(app):
    ws = os.path.join(app, 'Contents/SharedSupport/wine/bin/wineserver')
    if os.path.exists(ws):
        run([ws, '-k'], 60, env=wine_env(app))
    time.sleep(2)
    r = subprocess.run(['/bin/ps', '-axww', '-o', 'pid=,command='], capture_output=True, text=True)
    for line in r.stdout.splitlines():
        pid, _, cmd = line.strip().partition(' ')
        if app + '/' in cmd and pid.isdigit() and int(pid) != os.getpid():
            try:
                os.kill(int(pid), signal.SIGTERM)
            except OSError:
                pass


def winpath(p):
    return 'Z:' + os.path.abspath(p).replace('/', '\\')


def set_plist(app, values):
    pl = os.path.join(app, 'Contents/Info.plist')
    with open(pl, 'rb') as f:
        d = plistlib.load(f)
    d.update(values)
    with open(pl + '.tmp', 'wb') as f:
        plistlib.dump(d, f)
    os.replace(pl + '.tmp', pl)


def fetch_legendary(p, prog=None):
    lg = p['legendary']
    folder = os.path.join(p['tools'], f'legendary-{lg["version"]}')
    exe = os.path.join(folder, 'legendary')
    link = os.path.join(p['tools'], 'legendary')
    if os.path.exists(exe) and sha256(exe) == lg['sha256']:
        log(f'Legendary {lg["version"]} already in place')
    else:
        os.makedirs(folder, exist_ok=True)
        if prog is None:
            prog = Progress(p, ['Downloading Legendary'])
        download(lg['url'], exe, prog, size=None, sha=lg['sha256'])
        os.chmod(exe, 0o755)
    if os.path.islink(link) or os.path.exists(link):
        os.remove(link)
    os.symlink(os.path.relpath(exe, p['tools']), link)
    return exe


def setup(with_steam):
    global LOGFILE
    p = paths()
    old = read_progress(p)
    if old and old.get('state') == 'running' and alive(old.get('pid')) and old.get('pid') != os.getpid():
        sys.exit('wrapperctl: setup is already running')
    os.makedirs(p['logs'], exist_ok=True)
    LOGFILE = os.path.join(p['logs'], 'setup.log')
    steps = [s for s in STEPS if with_steam or 'Steam' not in s]
    prog = Progress(p, steps)
    w = p['wine']
    work = os.path.join(p['downloads'], 'wine-setup')
    try:
        prog.step('Checking your Mac')
        if os.uname().machine != 'arm64':
            raise SetupError('needs an Apple Silicon Mac')
        if p['wrapper'] and os.path.isdir(os.path.join(p['wrapper'], 'Contents/SharedSupport/prefix/drive_c')):
            raise SetupError(f'a Wine wrapper is already set up: {GAMECFG.tilde(p["wrapper"])}')
        dest = os.path.join(p['base'], w['wrapperName'])
        if os.path.exists(dest):
            raise SetupError(f'{GAMECFG.tilde(dest)} already exists; move it away or set "wrapper" in the config')
        os.makedirs(p['base'], exist_ok=True)
        if shutil.disk_usage(p['base']).free < NEED_FREE:
            raise SetupError('needs about 3 GB of free disk space')
        os.makedirs(work, exist_ok=True)

        prog.step('Downloading the Wine template', 'Sikarugir template with Apple D3DMetal')
        url, name, size, sha = template_asset(w)
        tpl = download(url, os.path.join(work, name), prog, size, sha)

        prog.step('Downloading the Wine engine', os.path.basename(w['engineURL']))
        eng_size = None
        h = subprocess.run(['/usr/bin/curl', '-fsSLI', '--proto', '=https', w['engineURL']], capture_output=True,
                           text=True, timeout=60)
        m = re.findall(r'(?im)^content-length:\s*(\d+)', h.stdout)
        if m:
            eng_size = int(m[-1])
        eng = download(w['engineURL'], os.path.join(work, os.path.basename(w['engineURL'])), prog, eng_size,
                       w['engineSHA256'])

        prog.step('Putting the wrapper together')
        build = os.path.join(work, 'build')
        if os.path.exists(build):
            shutil.rmtree(build)
        os.makedirs(build)
        for tar in (tpl, eng):
            r = run(['/usr/bin/tar', '-xJf', tar, '-C', build], 900)
            if r.returncode != 0:
                raise SetupError(f'couldn\'t unpack {os.path.basename(tar)}')
        apps = [n for n in os.listdir(build) if n.endswith('.app')]
        if len(apps) != 1 or not os.path.isdir(os.path.join(build, 'wswine.bundle')):
            raise SetupError('the downloads didn\'t contain the expected wrapper and engine')
        app = os.path.join(build, w['wrapperName'])
        os.rename(os.path.join(build, apps[0]), app)
        wine_dir = os.path.join(app, 'Contents/SharedSupport/wine')
        if os.path.exists(wine_dir):
            shutil.rmtree(wine_dir)
        os.rename(os.path.join(build, 'wswine.bundle'), wine_dir)
        set_plist(app, {'CFBundleIdentifier': p['library']['bundleID'] + '.wine',
                        'CFBundleName': os.path.splitext(w['wrapperName'])[0],
                        'D3DMETAL': 1, 'DXVK': 0, 'Skip Gecko': 1, 'Skip Mono': 1, 'WINEESYNC': 1, 'WINEMSYNC': 1,
                        'GameLibraryWrapper': True})
        run(['/usr/bin/xattr', '-dr', 'com.apple.quarantine', app], 120)

        prog.step('Creating Windows', 'takes a minute or two')
        r = run([os.path.join(app, 'Contents/MacOS/launcher'), 'WSS-wineprefixcreate'], 900, cwd=build)
        prefix = os.path.join(app, 'Contents/SharedSupport/prefix')
        users = os.path.join(prefix, 'drive_c/users')
        real = [n for n in os.listdir(users) if n != 'Public' and not os.path.islink(os.path.join(users, n))] \
            if os.path.isdir(users) else []
        if not os.path.exists(os.path.join(prefix, 'system.reg')) or not real:
            raise SetupError('Windows wasn\'t created inside the wrapper (see setup.log)')
        stop_wine(app)

        if with_steam:
            prog.step('Downloading Steam', 'from Valve')
            setup_exe = download(w['steamSetupURL'], os.path.join(work, 'SteamSetup.exe'), prog)
            with open(setup_exe, 'rb') as f:
                if f.read(2) != b'MZ' or os.path.getsize(setup_exe) < 500_000:
                    raise SetupError('the Steam download isn\'t a Windows installer')
            prog.step('Installing Steam', 'silently, no window')
            done = os.path.join(work, 'steam.done')
            if os.path.exists(done):
                os.remove(done)
            bat = os.path.join(work, 'steam.bat')
            with open(bat, 'w', newline='') as f:
                f.write(f'@echo off\r\nstart "" /wait "{winpath(setup_exe)}" /S\r\n>"{winpath(done)}" echo %ERRORLEVEL%\r\n')
            proc = subprocess.Popen([os.path.join(app, 'Contents/MacOS/launcher'), bat], cwd=build,
                                    stdout=open(LOGFILE, 'a'), stderr=subprocess.STDOUT)
            for _ in range(400):
                if os.path.exists(done) and os.path.getsize(done) > 0:
                    break
                time.sleep(1.5)
            steam = os.path.join(prefix, 'drive_c/Program Files (x86)/Steam/steam.exe')
            if not os.path.exists(steam):
                steam_alt = os.path.join(os.path.dirname(steam), 'Steam.exe')
                steam = steam_alt if os.path.exists(steam_alt) else steam
            stop_wine(app)
            try:
                proc.wait(30)
            except subprocess.TimeoutExpired:
                proc.terminate()
            if not os.path.exists(steam):
                raise SetupError('Steam didn\'t install (see setup.log)')
            set_plist(app, {'Program Name and Path': '/Program Files (x86)/Steam/' + os.path.basename(steam)})

        prog.step('Downloading Legendary', 'Epic Games support')
        fetch_legendary(p, prog)

        prog.step('Finishing')
        os.rename(app, dest)
        cfgp = GAMECFG.config_path()
        with open(cfgp, encoding='utf-8') as f:
            cfg = json.load(f)
        cfg['wrapper'] = w['wrapperName']
        for k in ('prefix', 'steamDir', 'windowsUser'):
            cfg.pop(k, None)
        GAMECFG.write_config(cfgp, cfg)
        shutil.rmtree(build, ignore_errors=True)
        log(f'done: {GAMECFG.tilde(dest)}')
        prog.finish()
        return 0
    except (SetupError, OSError, subprocess.SubprocessError) as e:
        log(f'FAILED: {e}')
        prog.finish(str(e))
        return 1


def status():
    p = paths()
    prefix_ok = bool(p['wrapper']) and os.path.isdir(os.path.join(p['wrapper'], 'Contents/SharedSupport/prefix/drive_c'))
    lg = os.path.join(p['tools'], 'legendary')
    prog = read_progress(p)
    if prog and prog.get('state') == 'running' and not alive(prog.get('pid')):
        prog['state'] = 'failed'
        prog['error'] = prog.get('error') or 'setup stopped unexpectedly; run it again'
    print(json.dumps({'developerTools': clt_installed(), 'wrapper': p['wrapper'], 'windows': prefix_ok,
                      'steam': bool(p['steamDir']), 'legendary': os.path.exists(lg), 'base': p['base'],
                      'setup': prog}))
    return 0


def main(argv):
    cmd = argv[1] if len(argv) > 1 else ''
    if cmd == 'status':
        return status()
    if cmd == 'setup':
        return setup('--no-steam' not in argv[2:])
    if cmd == 'legendary':
        p = paths()
        try:
            prog = Progress(p, ['Downloading Legendary'])
            prog.step('Downloading Legendary')
            print(fetch_legendary(p, prog))
            prog.finish()
            return 0
        except (SetupError, OSError) as e:
            sys.exit(f'wrapperctl: {e}')
    print(USAGE, file=sys.stderr)
    return 2


if __name__ == '__main__':
    sys.exit(main(sys.argv))
