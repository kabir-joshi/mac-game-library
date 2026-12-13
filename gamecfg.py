#!/usr/bin/env python3
USAGE = """\
gamecfg.py path             the config file's path
gamecfg.py show             resolved values, readable
gamecfg.py json             resolved values as JSON
gamecfg.py shell            resolved values as zsh assignments: eval "$(gamecfg.py shell)"
gamecfg.py get KEY          one resolved value (dotted keys, e.g. library.bundleID)
gamecfg.py set KEY VALUE    store a value in the config file (VALUE is JSON, else a string)
gamecfg.py launchers        Desktop launchers: game, name, bundleID, icon, folder (tab-separated)
gamecfg.py game-name ID     a game's name (Steam manifest, or the Epic library)
gamecfg.py screen           the main screen: pixel width, height, refresh rate (Hz)
"""
import copy
import ctypes
import ctypes.util
import json
import os
import plistlib
import re
import shlex
import shutil
import sys
import tempfile

sys.dont_write_bytecode = True

HERE = os.path.dirname(os.path.realpath(__file__))
BUNDLED = re.search(r'\.app/Contents/Resources/scripts$', HERE) is not None
BUNDLED_BASE = '~/Games/Game Library'

DEFAULTS = {
    'version': 1,
    'base': '',
    'wrapper': '',
    'prefix': '',
    'steamDir': '',
    'windowsUser': '',
    'epicGames': 'Games',
    'dirs': {'logs': 'logs', 'backup': 'backup', 'perf': 'perf', 'snapshots': 'snapshots',
             'profiles': 'profiles', 'epic': 'epic', 'tools': 'tools', 'downloads': 'downloads',
             'cache': 'cache', 'saves': 'saves', 'engines': 'engines'},
    'defaultGame': '',
    'hiddenAppIDs': [],
    'library': {'name': 'Game Library', 'bundleID': 'local.gamelibrary', 'folder': '~/Applications'},
    'launchers': [],
    'wine': {
        'wrapperName': 'Windows Games.app',
        'templateRepo': 'Sikarugir-App/Template',
        'templateTag': 'v1.0',
        'templatePrefix': 'Template-',
        'engineURL': 'https://github.com/Sikarugir-App/Engines/releases/download/v1.0/WS12WineSikarugir10.0_6.tar.xz',
        'engineSHA256': '9da7ee0cbf386522f3a9906943726d9c3c125dbbd9ab120e3cde80e88d6091b2',
        'steamSetupURL': 'https://cdn.akamai.steamstatic.com/client/installer/SteamSetup.exe',
    },
    'project': {
        'repo': 'kabir-joshi/mac-game-library',
        'branch': 'main',
        'dmgPrefix': 'Game-Library-',
    },
    'compat': {
        'antiCheatURL': 'https://raw.githubusercontent.com/AreWeAntiCheatYet/AreWeAntiCheatYet/HEAD/games.json',
        'antiCheatInfo': 'https://areweanticheatyet.com',
        'harmlessAntiCheats': ['VAC'],
        'cacheHours': 24,
    },
    'steamStore': {
        'searchURL': 'https://store.steampowered.com/api/storesearch/',
        'detailsURL': 'https://store.steampowered.com/api/appdetails',
        'country': 'US',
    },
    'smart': {
        'hotChipC': 95,
        'hotMinutes': 5,
        'coolMarginC': 8,
        'minSessionMinutes': 10,
        'capSteps': [30, 60, 90, 120],
        'tuneHoldShare': 0.9,
        'saveSkip': ['Logs', 'Log', 'Cache', 'Caches', 'Temp', 'CrashReport', 'CrashReports', 'Crashes',
                     'Intermediate', 'ShaderCache', 'webcache', 'GPUCache', '*.log', '*.upipelinecache', '*.tmp'],
        'saveMaxMB': 4096,
    },
    'battery': {
        'capEnabled': False,
    },
    'runs': {
        'quickExitSeconds': 60,
        'worksMinutes': 3,
    },
    'icloud': {
        'enabled': False,
        'folder': '~/Library/Mobile Documents/com~apple~CloudDocs/Game Library Saves',
    },
    'rescue': {
        'enabled': True,
        'hangSeconds': 90,
        'cpuSecondsMax': 1.0,
        'healthyCpuSeconds': 30,
        'watchSeconds': 300,
        'maxTries': 2,
        'ladder': [
            {'label': 'ray tracing and MetalFX off', 'set': {'dxr': 'false', 'metalfx': 'false'}},
            {'label': 'Metal 3 instead of automatic', 'set': {'metal4': 'off'}},
        ],
    },
    'engineTrial': {
        'repo': 'Sikarugir-App/Engines',
        'prefix': 'WS12WineSikarugir',
        'minFreeGB': 3,
        'minSessions': 2,
    },
    'runtimes': [
        {'id': 'vcrun-x64', 'name': 'Visual C++ 2015-2022 (64-bit)', 'url': 'https://aka.ms/vs/17/release/vc_redist.x64.exe',
         'args': ['/install', '/quiet', '/norestart'], 'repairArgs': ['/repair', '/quiet', '/norestart'], 'dir': 'system32', 'dlls': ['msvcp140.dll', 'vcruntime140.dll', 'vcruntime140_1.dll'],
         'signer': 'Microsoft Corporation', 'hosts': ['aka.ms', 'download.visualstudio.microsoft.com', 'download.microsoft.com']},
        {'id': 'vcrun-x86', 'name': 'Visual C++ 2015-2022 (32-bit)', 'url': 'https://aka.ms/vs/17/release/vc_redist.x86.exe',
         'args': ['/install', '/quiet', '/norestart'], 'repairArgs': ['/repair', '/quiet', '/norestart'], 'dir': 'syswow64', 'dlls': ['msvcp140.dll', 'vcruntime140.dll'],
         'signer': 'Microsoft Corporation', 'hosts': ['aka.ms', 'download.visualstudio.microsoft.com', 'download.microsoft.com']},
    ],
    'legendary': {
        'version': '0.21.1',
        'url': 'https://github.com/legendary-gl/legendary/releases/download/0.21.1/legendary_macOS_arm64',
        'sha256': 'd87978321dba9cb731fab40c72f0a30bed55baca8b5341ab21024c5733cd837e',
    },
}
GAME_ID = re.compile(r'\d+|epic-[A-Za-z0-9_.-]{1,80}')


class ConfigError(Exception):
    pass


def config_path():
    if os.environ.get('GAMELIBRARY_CONFIG'):
        return os.path.expanduser(os.environ['GAMELIBRARY_CONFIG'])
    xdg = os.environ.get('XDG_CONFIG_HOME') or os.path.expanduser('~/.config')
    return os.path.join(xdg, 'gamelibrary', 'config.json')


def tilde(p):
    home = os.path.expanduser('~')
    return '~' + p[len(home):] if p == home or p.startswith(home + '/') else p


def merged(user):
    out = copy.deepcopy(DEFAULTS)
    for k, v in user.items():
        if isinstance(v, dict) and isinstance(out.get(k), dict):
            out[k].update(v)
        else:
            out[k] = v
    return out


def write_config(path, cfg):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    fd, tmp = tempfile.mkstemp(dir=os.path.dirname(path), prefix='.config.', suffix='.tmp')
    with os.fdopen(fd, 'w', encoding='utf-8') as f:
        json.dump(cfg, f, indent=2, ensure_ascii=False)
        f.write('\n')
    os.replace(tmp, path)


def read_config():
    path = config_path()
    if not os.path.exists(path):
        cfg = {'version': 1, 'base': BUNDLED_BASE if BUNDLED else tilde(HERE)}
        base = os.path.expanduser(cfg['base'])
        os.makedirs(base, exist_ok=True)
        found = discover(base, dict(DEFAULTS))
        for k in ('wrapper', 'prefix', 'steamDir', 'windowsUser'):
            if found.get(k + 'Rel'):
                cfg[k] = found[k + 'Rel']
        write_config(path, cfg)
    try:
        with open(path, encoding='utf-8') as f:
            user = json.load(f)
    except (OSError, ValueError) as e:
        raise ConfigError(f'{path}: {e}')
    if not isinstance(user, dict):
        raise ConfigError(f'{path}: not a JSON object')
    return merged(user)


def under(root, p):
    p = os.path.expanduser(p or '')
    return os.path.normpath(p if os.path.isabs(p) else os.path.join(root, p))


def discover(base, cfg):
    out, problems = {}, []
    if cfg.get('wrapper'):
        w = under(base, cfg['wrapper'])
    else:
        cands = sorted(n for n in os.listdir(base) if n.endswith('.app')
                       and os.path.isdir(os.path.join(base, n, 'Contents/SharedSupport/prefix'))) \
            if os.path.isdir(base) else []
        if len(cands) != 1:
            problems.append(f'wrapper: {"no" if not cands else "more than one"} .app with a Wine prefix in {base}'
                            + (f' ({", ".join(cands)})' if cands else '') + '; set "wrapper" in the config')
        w = os.path.join(base, cands[0]) if cands else ''
        out['wrapperRel'] = cands[0] if len(cands) == 1 else ''
    out['wrapper'] = w
    prefix = under(w, cfg.get('prefix') or 'Contents/SharedSupport/prefix') if w else ''
    out['prefixRel'] = cfg.get('prefix') or 'Contents/SharedSupport/prefix'
    out['prefix'] = prefix
    drive = os.path.join(prefix, 'drive_c') if prefix else ''
    out['driveC'] = drive
    if w and not os.path.isdir(prefix):
        problems.append(f'prefix: {prefix} not found')
    exe = ''
    try:
        with open(os.path.join(w, 'Contents/Info.plist'), 'rb') as f:
            exe = plistlib.load(f).get('CFBundleExecutable', '')
    except (OSError, ValueError, plistlib.InvalidFileException):
        pass
    out['wrapperExe'] = os.path.realpath(os.path.join(w, 'Contents/MacOS', exe)) if w and exe else ''
    if w and not out['wrapperExe']:
        problems.append(f'wrapper: no CFBundleExecutable in {w}/Contents/Info.plist')
    if cfg.get('steamDir'):
        steam = under(drive, cfg['steamDir'])
        out['steamDirRel'] = cfg['steamDir']
    else:
        steam = ''
        for rel in ('Program Files (x86)/Steam', 'Program Files/Steam'):
            if drive and os.path.isfile(os.path.join(drive, rel, 'steam.exe')):
                steam, out['steamDirRel'] = os.path.join(drive, rel), rel
                break
    out['steamDir'] = steam
    rel = os.path.relpath(steam, drive) if steam and drive and steam.startswith(drive + '/') else ''
    out['steamExeWin'] = ('C:\\' + rel.replace('/', '\\') + '\\steam.exe') if rel else ''
    users = os.path.join(drive, 'users') if drive else ''
    user = cfg.get('windowsUser') or ''
    if not user and users and os.path.isdir(users):
        real = sorted(n for n in os.listdir(users) if n != 'Public' and not n.startswith('.')
                      and os.path.isdir(os.path.join(users, n)) and not os.path.islink(os.path.join(users, n)))
        if len(real) == 1:
            user = real[0]
        else:
            problems.append(f'windowsUser: {"no" if not real else "more than one"} user folder in {users}'
                            + (f' ({", ".join(real)})' if real else '') + '; set "windowsUser" in the config')
    out['windowsUserRel'] = user
    out['windowsUser'] = user
    out['userDir'] = os.path.join(users, user) if users and user else ''
    out['problems'] = problems
    return out


def seed_profiles(dst):
    src = os.path.join(HERE, 'profiles')
    if not os.path.isdir(src) or os.path.realpath(src) == os.path.realpath(dst):
        return
    os.makedirs(dst, exist_ok=True)
    for name in os.listdir(src):
        if not name.endswith('.json'):
            continue
        s, d = os.path.join(src, name), os.path.join(dst, name)
        if os.path.exists(d) and name != 'default.json':
            continue
        try:
            if os.path.exists(d):
                with open(s, 'rb') as a, open(d, 'rb') as b:
                    if a.read() == b.read():
                        continue
            shutil.copyfile(s, d + '.tmp')
            os.replace(d + '.tmp', d)
        except OSError:
            pass


def resolve():
    cfg = read_config()
    base = os.path.normpath(os.path.expanduser(cfg.get('base') or (BUNDLED_BASE if BUNDLED else HERE)))
    found = discover(base, cfg)
    dirs = {k: under(base, v) for k, v in cfg['dirs'].items()}
    seed_profiles(dirs['profiles'])
    hidden = [str(x) for x in cfg.get('hiddenAppIDs') or []]
    default_game = str(cfg.get('defaultGame') or '')
    problems = list(found['problems'])
    if default_game and not GAME_ID.fullmatch(default_game):
        problems.append(f'defaultGame: {default_game!r} is not a Steam appid or epic-<AppName>')
        default_game = ''
    launchers = []
    for i, l in enumerate(cfg.get('launchers') or []):
        if not isinstance(l, dict) or not GAME_ID.fullmatch(str(l.get('game', ''))):
            problems.append(f'launchers[{i}]: needs "game" (a Steam appid or epic-<AppName>)')
            continue
        g = str(l['game'])
        launchers.append({'game': g, 'name': l.get('name') or game_name(g, found, dirs) or g,
                          'icon': under(base, l['icon']) if l.get('icon') else '',
                          'bundleID': l.get('bundleID') or f'{cfg["library"]["bundleID"]}.launcher.{g}',
                          'folder': os.path.expanduser(l.get('folder') or '~/Desktop')})
    lib = cfg['library']
    return {
        'config': config_path(),
        'scripts': HERE,
        'base': base,
        'wrapper': found['wrapper'],
        'wrapperExe': found['wrapperExe'],
        'prefix': found['prefix'],
        'driveC': found['driveC'],
        'steamDir': found['steamDir'],
        'steamExeWin': found['steamExeWin'],
        'windowsUser': found['windowsUser'],
        'userDir': found['userDir'],
        'epicGames': under(found['driveC'], cfg.get('epicGames') or 'Games') if found['driveC'] else '',
        **dirs,
        'steamSh': os.path.join(HERE, 'steam.sh'),
        'defaultGame': default_game,
        'hiddenAppIDs': hidden,
        'library': {'name': lib.get('name') or 'Game Library', 'bundleID': lib.get('bundleID') or 'local.gamelibrary',
                    'folder': os.path.expanduser(lib.get('folder') or '~/Applications')},
        'launchers': launchers,
        'bundled': BUNDLED,
        'wine': cfg['wine'],
        'legendary': cfg['legendary'],
        'project': cfg['project'],
        'compat': cfg['compat'],
        'steamStore': cfg['steamStore'],
        'smart': cfg['smart'],
        'battery': cfg['battery'],
        'runs': cfg['runs'],
        'rescue': cfg['rescue'],
        'icloud': cfg['icloud'],
        'engineTrial': cfg['engineTrial'],
        'runtimes': cfg['runtimes'],
        'problems': problems,
    }


def game_name(game, found=None, dirs=None):
    if found is None or dirs is None:
        r = resolve()
        found, dirs = r, r
    if game.startswith('epic-'):
        try:
            with open(os.path.join(dirs['epic'], 'library.json'), encoding='utf-8') as f:
                lib = json.load(f)
            for g in lib.get('games', lib) if isinstance(lib, dict) else lib:
                if isinstance(g, dict) and g.get('app') == game[5:]:
                    return g.get('title', '')
        except (OSError, ValueError, AttributeError):
            pass
        return ''
    try:
        with open(os.path.join(found['steamDir'], 'steamapps', f'appmanifest_{game}.acf'), encoding='utf-8',
                  errors='replace') as f:
            m = re.search(r'^\s*"name"\s+"(.*)"\s*$', f.read(), re.M)
        return m.group(1) if m else ''
    except OSError:
        return ''


def screen():
    try:
        cg = ctypes.cdll.LoadLibrary(ctypes.util.find_library('CoreGraphics'))
        cg.CGMainDisplayID.restype = ctypes.c_uint32
        cg.CGDisplayCopyDisplayMode.restype = ctypes.c_void_p
        cg.CGDisplayCopyDisplayMode.argtypes = [ctypes.c_uint32]
        for fn in ('CGDisplayModeGetPixelWidth', 'CGDisplayModeGetPixelHeight'):
            getattr(cg, fn).restype = ctypes.c_size_t
            getattr(cg, fn).argtypes = [ctypes.c_void_p]
        cg.CGDisplayModeGetRefreshRate.restype = ctypes.c_double
        cg.CGDisplayModeGetRefreshRate.argtypes = [ctypes.c_void_p]
        cg.CGDisplayModeRelease.argtypes = [ctypes.c_void_p]
        mode = cg.CGDisplayCopyDisplayMode(cg.CGMainDisplayID())
        if not mode:
            return None
        try:
            return {'width': int(cg.CGDisplayModeGetPixelWidth(mode)), 'height': int(cg.CGDisplayModeGetPixelHeight(mode)),
                    'hz': int(round(cg.CGDisplayModeGetRefreshRate(mode)))}
        finally:
            cg.CGDisplayModeRelease(mode)
    except (OSError, AttributeError, TypeError):
        return None


def shell_lines(r):
    def name(k):
        return 'CFG_' + re.sub(r'(?<=[a-z0-9])([A-Z])', r'_\1', k).upper()
    lines = []
    for k, v in r.items():
        if k == 'library':
            for kk, vv in v.items():
                lines.append(f'{name("library_" + kk)}={shlex.quote(vv)}')
        elif k == 'launchers' or isinstance(v, dict):
            continue
        elif isinstance(v, list):
            lines.append(f'{name(k)}=(' + ' '.join(shlex.quote(str(x)) for x in v) + ')')
        else:
            lines.append(f'{name(k)}={shlex.quote(str(v))}')
    return lines


def lookup(r, key):
    v = r
    for part in key.split('.'):
        if isinstance(v, dict) and part in v:
            v = v[part]
        elif isinstance(v, list) and part.isdigit() and int(part) < len(v):
            v = v[int(part)]
        else:
            raise ConfigError(f'no such key: {key}')
    return v


def cmd_set(key, value):
    try:
        val = json.loads(value)
    except ValueError:
        val = value
    path = config_path()
    read_config()
    with open(path, encoding='utf-8') as f:
        cfg = json.load(f)
    parts = key.split('.')
    d = cfg
    for p in parts[:-1]:
        d = d.setdefault(p, {})
        if not isinstance(d, dict):
            raise ConfigError(f'{key}: {p} is not an object')
    d[parts[-1]] = val
    write_config(path, cfg)
    print(f'{key} = {json.dumps(val, ensure_ascii=False)}')


def main(argv):
    cmd = argv[1] if len(argv) > 1 else 'show'
    try:
        if cmd == 'path':
            print(config_path())
            return 0
        if cmd == 'set' and len(argv) == 4:
            cmd_set(argv[2], argv[3])
            return 0
        if cmd == 'screen':
            s = screen()
            if not s:
                print('screen: not available', file=sys.stderr)
                return 1
            print(s['width'], s['height'], s['hz'])
            return 0
        r = resolve()
        if cmd == 'json':
            print(json.dumps(r, ensure_ascii=False))
        elif cmd == 'shell':
            print('\n'.join(shell_lines(r)))
        elif cmd == 'get' and len(argv) == 3:
            v = lookup(r, argv[2])
            print(json.dumps(v, ensure_ascii=False) if isinstance(v, (dict, list)) else v)
        elif cmd == 'launchers':
            for l in r['launchers']:
                print('\t'.join([l['game'], l['name'], l['bundleID'], l['icon'], l['folder']]))
        elif cmd == 'game-name' and len(argv) == 3:
            n = game_name(argv[2])
            if not n:
                return 1
            print(n)
        elif cmd == 'show':
            for k, v in r.items():
                if k == 'launchers':
                    for l in v:
                        print(f'launcher      {l["game"]}: {l["name"]} -> {tilde(l["folder"])} ({l["bundleID"]})')
                elif k == 'problems':
                    for p in v:
                        print(f'PROBLEM       {p}')
                elif isinstance(v, dict):
                    print(f'{k:<13} ' + ', '.join(f'{kk}={tilde(vv) if isinstance(vv, str) else vv}' for kk, vv in v.items()))
                else:
                    print(f'{k:<13} {tilde(v) if isinstance(v, str) else v}')
            s = screen()
            if s:
                print(f'{"screen":<13} {s["width"]} x {s["height"]} @ {s["hz"]} Hz (discovered)')
        else:
            print(USAGE, file=sys.stderr)
            return 2
        return 0
    except ConfigError as e:
        print(f'gamecfg: {e}', file=sys.stderr)
        return 2


if __name__ == '__main__':
    sys.exit(main(sys.argv))
