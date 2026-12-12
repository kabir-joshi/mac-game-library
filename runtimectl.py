#!/usr/bin/python3 -I
USAGE = """\
runtimectl.py status GAME                 JSON: DLLs the game needs that Windows lacks, runtimes installed, and the
                                          installers that came with the game
runtimectl.py install GAME RUNTIME_ID     download a runtime from Microsoft, check it, and install it silently
runtimectl.py install GAME --bundled REL  run an installer that came with the game (REL is relative to the game folder)
runtimectl.py first-run GAME              once per install: run the game's own runtime installers that aren't
                                          already satisfied (never fails; prints what it did)
"""
import hashlib
import importlib.util
import json
import os
import re
import subprocess
import sys
import tempfile
import time
import urllib.parse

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
    sys.exit(f'runtimectl: {e}')
SCAN = load_module('gamescan')
PREFIX = os.environ.get('GL_RUNTIME_PREFIX') or CFG['prefix']
WINE = os.path.join(CFG['wrapper'], 'Contents/SharedSupport/wine') if CFG['wrapper'] else ''
LOGFILE = os.path.join(CFG['logs'], 'runtimes.log')
BUNDLED_ARGS = [
    (re.compile(r'vc_?redist|vcredist', re.I), ['/install', '/quiet', '/norestart']),
    (re.compile(r'ueprereq', re.I), ['/quiet', '/norestart']),
    (re.compile(r'dxsetup', re.I), ['/silent']),
    (re.compile(r'physx', re.I), ['/quiet']),
    (re.compile(r'oalinst', re.I), ['/s']),
]
OK_CODES = {0, 1638, 3010}


class RuntimeError_(Exception):
    pass


def die(msg, code=2):
    print(f'runtimectl: {msg}', file=sys.stderr)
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


def game_root(gid):
    prof = read_json(os.path.join(CFG['profiles'], f'{gid}.json'), {}) or {}
    det = prof.get('detected') or {}
    if det.get('root') and os.path.isdir(det['root']):
        return det['root'], det
    try:
        if gid.startswith('epic-'):
            _, root = SCAN.epic_game(gid[5:])
        else:
            _, installdir = SCAN.steam_game(gid)
            root = os.path.join(CFG['steamDir'], 'steamapps', 'common', installdir or '')
    except (OSError, FileNotFoundError):
        root = ''
    if not root or not os.path.isdir(root):
        raise RuntimeError_('the game\'s folder wasn\'t found; is it installed?')
    return root, det


def main_exes(root, det):
    rels = [r for r in det.get('exePaths') or [] if os.path.isfile(os.path.join(root, r))]
    if rels:
        return rels
    exes, _, _ = SCAN.pick_exes(root, list(SCAN.walk(root, 4)))
    return exes


def system_dir(pe64):
    return os.path.join(PREFIX, 'drive_c/windows', 'system32' if pe64 else 'syswow64')


def builtin_dir(pe64):
    return os.path.join(WINE, 'lib/wine', 'x86_64-windows' if pe64 else 'i386-windows')


def is_wine_file(path):
    try:
        with open(path, 'rb') as f:
            head = f.read(4096)
    except OSError:
        return False
    return b'Wine builtin DLL' in head or b'Wine placeholder DLL' in head


def runtime_label(dll):
    for rx, label in SCAN.RUNTIME_DLLS:
        if rx.match(dll):
            return label
    return None


def game_dlls(root):
    return {os.path.basename(rel).lower() for rel, isdir in SCAN.walk(root, 9)
            if not isdir and rel.lower().endswith('.dll')}


def dll_state(dll, shipped, pe64):
    low = dll.lower()
    if low.startswith(('api-ms-', 'ext-ms-')):
        return 'windows'
    if low in shipped:
        return 'game'
    sys_path = os.path.join(system_dir(pe64), low)
    if os.path.isfile(sys_path) and not is_wine_file(sys_path):
        return 'native'
    if os.path.isfile(os.path.join(builtin_dir(pe64), low)) or os.path.isfile(sys_path):
        return 'wine'
    return 'missing'


def runtime_installed(rt):
    d = os.path.join(PREFIX, 'drive_c/windows', rt['dir'])
    return all(os.path.isfile(os.path.join(d, n)) and not is_wine_file(os.path.join(d, n)) for n in rt['dlls'])


def bundled_installers(root):
    out = []
    for rel, isdir in SCAN.walk(root, 6):
        base = os.path.basename(rel)
        if isdir or not base.lower().endswith('.exe'):
            continue
        args = next((a for rx, a in BUNDLED_ARGS if rx.search(base)), None)
        if args is None:
            continue
        label = next((l for rx, l in SCAN.REDIST_NAMES if rx.search(rel.lower())), base)
        out.append({'rel': rel, 'name': base, 'label': label, 'args': args,
                    'sizeMB': round(os.path.getsize(os.path.join(root, rel)) / 1e6, 1)})
    return sorted(out, key=lambda x: x['rel'].lower())


def status(gid):
    root, det = game_root(gid)
    exes, problems, wine_used, unknown = [], [], [], []
    shipped = game_dlls(root)
    for rel in main_exes(root, det):
        pe = SCAN.PE(os.path.join(root, rel))
        if not pe.ok:
            continue
        deps = {}
        for dll in sorted(set(pe.imports), key=str.lower):
            st = dll_state(dll, shipped, pe.pe32plus)
            deps[dll] = st
            label = runtime_label(dll)
            if st == 'missing' and label:
                problems.append({'dll': dll, 'exe': rel, 'runtime': label})
            elif st == 'missing':
                unknown.append({'dll': dll, 'exe': rel})
            elif st == 'wine' and label:
                wine_used.append({'dll': dll, 'exe': rel, 'runtime': label})
        exes.append({'exe': rel, 'arch': '64-bit' if pe.pe32plus else '32-bit', 'imports': deps})
    runtimes = [{'id': rt['id'], 'name': rt['name'], 'installed': runtime_installed(rt)} for rt in CFG['runtimes']]
    return {'game': gid, 'root': root, 'exes': exes, 'missing': problems, 'unknownMissing': unknown,
            'wineBuiltins': wine_used,
            'runtimes': runtimes, 'bundled': bundled_installers(root), 'gameRunning': game_running(),
            'wrapperFound': bool(WINE and os.path.isdir(WINE))}


def game_running():
    r = subprocess.run(['/bin/ps', '-axww', '-o', 'command='], capture_output=True, text=True)
    for line in r.stdout.splitlines():
        low = line.lower()
        if low.startswith('c:\\') and ('steamapps\\common\\' in low or '\\games\\' in low):
            return True
    return False


def wine_env():
    env = dict(os.environ)
    env.update(WINEPREFIX=PREFIX, WINEDEBUG='-all', WINEMSYNC='1', WINEESYNC='1',
               DYLD_FALLBACK_LIBRARY_PATH=os.path.join(CFG['wrapper'], 'Contents/Frameworks'))
    return env


def signer_of(path):
    pe = SCAN.PE(path)
    if not pe.ok or len(pe.dirs) < 5 or not pe.dirs[4][0]:
        return None
    off, size = pe.dirs[4]
    with open(path, 'rb') as f:
        f.seek(off)
        blob = f.read(size)
    if len(blob) < 8:
        return None
    der = blob[8:blob[0] | blob[1] << 8 | blob[2] << 16 | blob[3] << 24]
    r = subprocess.run(['/usr/bin/openssl', 'pkcs7', '-inform', 'DER', '-print_certs', '-noout'],
                       input=der, capture_output=True, timeout=30)
    text = r.stdout.decode('utf-8', 'replace')
    subjects = re.findall(r'subject=.*', text)
    return subjects


def download(rt, work):
    dest = os.path.join(work, os.path.basename(urllib.parse.urlparse(rt['url']).path) or 'setup.exe')
    r = subprocess.run(['/usr/bin/curl', '-fL', '--proto', '=https', '--proto-redir', '=https', '--max-time', '900',
                        '-o', dest, '-w', '%{url_effective}', rt['url']], capture_output=True, text=True)
    if r.returncode != 0:
        raise RuntimeError_(f'download failed: {r.stderr.strip()[-200:]}')
    host = urllib.parse.urlparse(r.stdout.strip()).hostname or ''
    if not any(host == h or host.endswith('.' + h) for h in rt['hosts']):
        raise RuntimeError_(f'the download came from {host}, not Microsoft; not used')
    with open(dest, 'rb') as f:
        if f.read(2) != b'MZ':
            raise RuntimeError_('the download isn\'t a Windows installer')
    subjects = signer_of(dest) or []
    if not any(f'O={rt["signer"]}' in s or f'O = {rt["signer"]}' in s for s in subjects):
        raise RuntimeError_(f'the installer isn\'t signed by {rt["signer"]}; not used')
    sha = hashlib.sha256(open(dest, 'rb').read()).hexdigest()
    log(f'downloaded {rt["id"]} from {host} ({os.path.getsize(dest)} bytes, sha256 {sha}, signed by {rt["signer"]})')
    return dest


def run_installer(exe, args, label):
    if not WINE or not os.path.isfile(os.path.join(WINE, 'bin/wine')):
        raise RuntimeError_('the Wine wrapper wasn\'t found')
    if game_running():
        raise RuntimeError_('quit the game first')
    log(f'running {label}: {os.path.basename(exe)} {" ".join(args)}')
    t0 = time.time()
    try:
        r = subprocess.run([os.path.join(WINE, 'bin/wine'), exe, *args], env=wine_env(), capture_output=True,
                           timeout=1200, cwd=os.path.dirname(exe))
    except subprocess.TimeoutExpired:
        raise RuntimeError_(f'{label} took over 20 minutes and was left running; check {LOGFILE}')
    log(f'{label} finished with code {r.returncode} in {round(time.time() - t0)} s')
    if r.returncode not in OK_CODES:
        raise RuntimeError_(f'{label} failed (code {r.returncode})')
    return r.returncode


def install(gid, what, bundled=False):
    root, _ = game_root(gid)
    if bundled:
        exe = os.path.realpath(os.path.join(root, what))
        if not exe.startswith(os.path.realpath(root) + os.sep) or not os.path.isfile(exe):
            raise RuntimeError_('that installer isn\'t inside the game\'s folder')
        info = next((b for b in bundled_installers(root) if b['rel'] == what), None)
        if not info:
            raise RuntimeError_('that file isn\'t a known runtime installer')
        code = run_installer(exe, info['args'], info['label'])
        return {'installed': info['label'], 'code': code, 'status': status(gid)}
    rt = next((r for r in CFG['runtimes'] if r['id'] == what), None)
    if not rt:
        raise RuntimeError_(f'unknown runtime {what}')
    sysdir = os.path.join(PREFIX, 'drive_c/windows', rt['dir'])
    moved = []
    with tempfile.TemporaryDirectory(dir=CFG['downloads'] if os.path.isdir(CFG['downloads']) else None) as work:
        exe = download(rt, work)
        try:
            for n in rt['dlls']:
                p = os.path.join(sysdir, n)
                if os.path.isfile(p) and is_wine_file(p):
                    os.replace(p, p + '.wine')
                    moved.append(p)
            if moved:
                log(f'{rt["name"]}: moved Wine\'s own copies aside: {", ".join(os.path.basename(p) for p in moved)}')
            code = run_installer(exe, rt['args'], rt['name'])
            if not runtime_installed(rt) and rt.get('repairArgs'):
                log(f'{rt["name"]}: files still missing, running repair')
                code = run_installer(exe, rt['repairArgs'], rt['name'] + ' (repair)')
        finally:
            for p in moved:
                if os.path.isfile(p) and not is_wine_file(p):
                    os.remove(p + '.wine')
                else:
                    os.replace(p + '.wine', p)
    if not runtime_installed(rt):
        raise RuntimeError_(f'{rt["name"]} ran but its files aren\'t in Windows; see {LOGFILE}')
    return {'installed': rt['name'], 'code': code, 'status': status(gid)}


def first_run(gid):
    marker = os.path.join(CFG['logs'], f'.redists-{gid}.json')
    try:
        root, _ = game_root(gid)
    except RuntimeError_:
        return ''
    done = read_json(marker, {}) or {}
    if done.get('root') == root:
        return ''
    vc_ok = all(runtime_installed(rt) for rt in CFG['runtimes'])
    ran, skipped, failed = [], [], []
    for b in bundled_installers(root):
        if re.search(r'vc_?redist|vcredist|ueprereq', b['name'], re.I) and vc_ok:
            skipped.append(b['label'])
            continue
        try:
            run_installer(os.path.join(root, b['rel']), b['args'], b['label'])
            ran.append(b['label'])
        except RuntimeError_ as e:
            failed.append(f"{b['label']} ({e})")
    os.makedirs(CFG['logs'], exist_ok=True)
    with open(marker, 'w', encoding='utf-8') as f:
        json.dump({'root': root, 'at': time.strftime('%Y-%m-%dT%H:%M:%S'), 'ran': ran, 'skipped': skipped,
                   'failed': failed}, f)
    parts = []
    if ran:
        parts.append('first launch, ran ' + ', '.join(ran))
    if skipped:
        parts.append('skipped ' + ', '.join(sorted(set(skipped))) + ' (Visual C++ already installed)')
    if failed:
        parts.append('failed ' + '; '.join(failed))
    msg = '; '.join(parts)
    if msg:
        log(f'{gid}: {msg}')
    return msg


def main(argv):
    if len(argv) < 3 or argv[1] not in ('status', 'install', 'first-run'):
        print(USAGE, file=sys.stderr)
        sys.exit(2)
    gid = argv[2]
    if not GAMECFG.GAME_ID.fullmatch(gid):
        die('GAME must be a Steam appid or epic-<AppName>')
    if argv[1] == 'first-run':
        try:
            msg = first_run(gid)
        except Exception as e:
            msg = f'first-launch check skipped ({type(e).__name__}: {e})'
        if msg:
            print(msg)
        return
    try:
        if argv[1] == 'status':
            out = status(gid)
        elif len(argv) >= 5 and argv[3] == '--bundled':
            out = install(gid, argv[4], bundled=True)
        elif len(argv) == 4:
            out = install(gid, argv[3])
        else:
            die('install needs a RUNTIME_ID or --bundled REL')
    except RuntimeError_ as e:
        log(f'error: {e}')
        die(str(e), 1)
    print(json.dumps(out))


if __name__ == '__main__':
    main(sys.argv)
