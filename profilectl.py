#!/usr/bin/env python3
USAGE = """\
profilectl.py env APPID            D3DMetal env vars (NAME=value; empty value = unset)
profilectl.py layer APPID          "MODE LAYER": wrapper renderer mode and the game's graphics layer
profilectl.py battery-cap [on|off]  JSON: whether the battery frame rate cap is allowed (off by default)
profilectl.py launch-exe APPID     the Shipping .exe to start directly when Skip the Unreal starter is on (exit 3 if not)
profilectl.py reg APPID OUTFILE    write a REGEDIT4 file with the profile's Wine settings
profilectl.py config APPID         apply in-game config edits (game must not be running)
profilectl.py get APPID            the resolved profile as JSON
profilectl.py set APPID k=v ...    change settings (validated) and save the profile
profilectl.py reset APPID          settings := defaults
profilectl.py undo-preview APPID   JSON: what Undo Last Change would put back
profilectl.py undo APPID           put back the settings from before the last change (a snapshot is taken first)
profilectl.py precheck APPID       exit 4 and say why if the game can't run here
profilectl.py status               JSON {appid: verdict} for every game profile
profilectl.py autoprofile APPID    create or refresh a profile from the game's files
profilectl.py check                validate every profile file
"""
import hashlib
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


def shipping_exe(prof):
    paths = [p.replace('\\', '/') for p in (prof.get('detected') or {}).get('exePaths') or []]
    ship = [p for p in paths if re.search(r'/Binaries/Win64/[^/]+-Win64-Shipping\.exe$', p, re.I)]
    if not ship:
        ship = [p for p in paths if re.search(r'/Binaries/Win64/[^/]+\.exe$', p, re.I)]
    return ship[0] if ship else None


def on_battery():
    forced = os.environ.get('GL_POWER')
    if forced:
        return forced == 'battery'
    try:
        out = subprocess.run(['/usr/bin/pmset', '-g', 'ps'], capture_output=True, text=True, timeout=5).stdout
    except (OSError, subprocess.SubprocessError):
        return False
    return "'Battery Power'" in out


def engine_label():
    try:
        with open(os.path.join(CFG['wrapper'], 'Contents/SharedSupport/wine/version'), encoding='utf-8') as f:
            return f.read().strip()
    except (OSError, TypeError):
        return ''


def load_module(name):
    spec = importlib.util.spec_from_file_location(name, os.path.join(HERE, f'{name}.py'))
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


GAMECFG = load_module('gamecfg')
try:
    CFG = GAMECFG.resolve()
except GAMECFG.ConfigError as e:
    sys.exit(f'profilectl: {e}')
PROFILES = CFG['profiles']
STATE = os.path.join(PROFILES, '.state')
BACKUP = CFG['backup']
PREFIX = CFG['prefix']
USERDIR = CFG['userDir']
PLACEHOLDERS = {
    '%APPDATA%': os.path.join(USERDIR, 'AppData/Roaming'),
    '%LOCALAPPDATA%': os.path.join(USERDIR, 'AppData/Local'),
    '%USERPROFILE%': USERDIR,
}
D3DM_VARS = ['D3DM_SUPPORT_DXR', 'D3DM_MAX_FPS', 'D3DM_MTL4', 'D3DM_ENABLE_METALFX']

GAME_ID = re.compile(r'\d+|epic-[A-Za-z0-9_.-]{1,80}')
ENV_NAME = re.compile(r'(D3DM_|MTL_|WINE|MVK_|DXVK_|ROSETTA_)[A-Z0-9_]*')
COSTS = ('cpu', 'gpu', 'both', 'none')

GENERIC_SETTINGS = [
    {'key': 'graphicsLayer', 'label': 'Graphics layer', 'type': 'choice', 'group': 'graphics',
     'options': [['auto', 'Automatic'], ['d3dmetal', 'D3DMetal'], ['dxmt', 'DXMT'], ['dxvk', 'DXVK'],
                 ['wined3d', 'Wine built-in']]},
    {'key': 'fpsCap', 'label': 'Frame rate cap', 'type': 'choice', 'group': 'renderer',
     'options': [[0, 'Off'], [30, '30 fps'], [60, '60 fps (smoothest)'], [90, '90 fps'], [120, '120 fps']],
     'help': '{fpsCapHelp}'},
    {'key': 'dxr', 'label': 'Ray tracing (DXR)', 'type': 'bool', 'group': 'renderer',
     'help': 'Off hides DXR, so Unreal games use faster software lighting.'},
    {'key': 'metalfx', 'label': 'DLSS via MetalFX', 'type': 'bool', 'group': 'renderer',
     'help': 'On lets games that support DLSS use it; D3DMetal runs it on Apple MetalFX. Pick DLSS in the game afterwards.'},
    {'key': 'overlay', 'label': 'Performance overlay', 'type': 'bool', 'group': 'overlay',
     'help': 'Shows fps, frame time, CPU and GPU use, chip and battery temperature and the thermal state over the game. '
             'Turns on and off right away, even while the game runs.'},
    {'key': 'overlaySize', 'label': 'Overlay size', 'type': 'choice', 'group': 'overlay',
     'options': [['small', 'Small'], ['medium', 'Medium'], ['large', 'Large']],
     'help': 'How big the text is.'},
    {'key': 'overlayX', 'label': 'Overlay across', 'type': 'percent', 'group': 'overlayPosition', 'min': 0, 'max': 100},
    {'key': 'overlayY', 'label': 'Overlay down', 'type': 'percent', 'group': 'overlayPosition', 'min': 0, 'max': 100},
    {'key': 'overlayGraphs', 'label': 'Overlay graphs', 'type': 'bool', 'group': 'overlay',
     'help': 'Adds framerate and frametime graphs under the numbers (one point per second).'},
    {'key': 'skipStarter', 'label': 'Skip the Unreal starter', 'type': 'bool', 'group': 'launch',
     'help': 'Starts Binaries/Win64/*-Shipping.exe directly instead of the small starter .exe. Fixes a false '
             '"Visual C++ Runtime required" error some Unreal games show under Wine. Steam launch options are not passed.'},
    {'key': 'sessionHistory', 'label': 'Session history', 'type': 'bool', 'group': 'smart',
     'help': 'Records fps, temperatures and battery use for every play session (Performance History shows them).'},
    {'key': 'thermalGuard', 'label': 'Thermal guard', 'type': 'bool', 'group': 'smart',
     'help': 'If a session runs hot, the next launch lowers the frame rate cap a step; it goes back up once the Mac stays cool. '
             'Needs Session history.'},
    {'key': 'autoTune', 'label': 'Auto-tune frame rate cap', 'type': 'bool', 'group': 'smart',
     'help': 'Your next few sessions each try a different cap; then the one that held steadiest without running hot '
             'is saved and this turns off. Play each at least 10 minutes. Needs Session history.'},
    {'key': 'batteryCap', 'label': 'Frame rate cap on battery', 'type': 'choice', 'group': 'smart',
     'options': [[0, 'Off'], [30, '30 fps'], [60, '60 fps']],
     'help': 'Used instead of the normal cap when the game starts on battery, if it is lower. Only applies when '
             'Battery Frame Rate Cap is turned on in the Library menu (off by default). '
             'It is set at launch, so unplugging mid-game applies from the next launch.'},
    {'key': 'batteryLite', 'label': 'Lighter graphics on battery', 'type': 'bool', 'group': 'smart',
     'help': 'When Battery Mode is on in the Library menu and the game starts on battery, ray tracing and MetalFX are '
             'turned off for that launch. Your saved settings are not changed. It is set at launch, so unplugging '
             'mid-game applies from the next launch.'},
    {'key': 'saveBackups', 'label': 'Back up saves before each launch', 'type': 'choice', 'group': 'smart',
     'options': [[0, 'Off'], [3, 'Keep 3'], [5, 'Keep 5'], [10, 'Keep 10']],
     'help': 'Copies the game\'s save folder before every launch. Unchanged files take no extra space.'},
    {'key': 'metalHud', 'label': 'Metal HUD (fps and GPU time)', 'type': 'bool', 'group': 'renderer',
     'help': "Shows Apple's built-in Metal overlay with frame rate and frame time. Takes effect the next time the "
             "game starts; if Steam is open it restarts first. The overlay may also appear on Steam's own window."},
    {'key': 'autoRescue', 'label': 'Fix hangs automatically', 'type': 'bool', 'group': 'smart',
     'help': 'If the game starts but sits idle with no window, close it, turn off the renderer options most likely '
             'to cause that, and start it again. The change is saved to this profile and a snapshot is taken first, '
             'so Snapshots can undo it.'},
    {'key': 'metal4', 'label': 'Metal version', 'type': 'choice', 'group': 'renderer',
     'options': [['default', 'Automatic'], ['on', 'Metal 4'], ['off', 'Metal 3']],
     'help': 'Automatic lets D3DMetal choose. Change only if a game misbehaves.'},
]


LAYERS = {
    'd3dmetal': ('D3DMetal', 'd3dmetal'),
    'dxmt': ('DXMT', 'dxmt'),
    'dxvk': ('DXVK', 'dxvk'),
    'wined3d': ('Wine built-in', 'd3dmetal'),
}
LAYER_ABOUT = {
    'd3dmetal': "Apple's translation of Direct3D 11 and 12 to Metal. Best for modern games.",
    'dxmt': 'Open-source Direct3D 10 and 11 on Metal. Worth a try if a Direct3D 11 game misbehaves on D3DMetal.',
    'dxvk': 'DXVK 1.10.3 (Direct3D 10 and 11) and D9VK 2.3 (Direct3D 9) on Vulkan via MoltenVK. Often faster than Wine\'s own for Direct3D 9.',
    'wined3d': "Wine's own renderer (OpenGL), for Direct3D 9 and older.",
}


def dx_name(dx):
    return f'Direct3D {dx}' if dx and dx[0].isdigit() and 'DirectDraw' not in dx else (
        'DirectDraw' if dx and 'DirectDraw' in dx else dx)


def renders(mode, dx):
    if not dx or not dx[0].isdigit():
        return None, None
    if dx == '12':
        return ('D3DMetal', None) if mode == 'd3dmetal' else (
            None, 'This game uses Direct3D 12, which only D3DMetal runs here, so it won\'t start.')
    if dx == '11':
        return {'d3dmetal': 'D3DMetal', 'dxvk': 'DXVK', 'dxmt': 'DXMT'}[mode], None
    if dx == '10':
        return ({'dxvk': 'DXVK', 'dxmt': 'DXMT'}[mode], None) if mode != 'd3dmetal' else (
            None, 'Direct3D 10 is untested on this choice; DXMT or DXVK are the safe ones.')
    if dx == '9':
        return ('DXVK' if mode == 'dxvk' else 'Wine built-in'), None
    return 'Wine built-in', None


def auto_layer(dx):
    if dx in ('12', '11'):
        return 'd3dmetal'
    if dx == '10':
        return 'dxmt'
    if dx and dx[0].isdigit():
        return 'wined3d'
    return 'd3dmetal'


def layer_info(prof, settings):
    dx = ((prof.get('detected') or {}).get('directx') or {}).get('primary')
    auto = auto_layer(dx)
    choices = {}
    for choice in ['auto'] + list(LAYERS):
        layer = auto if choice == 'auto' else choice
        name, mode = LAYERS[layer]
        drawn, problem = renders(mode, dx)
        notes = [] if choice == 'auto' else [LAYER_ABOUT[layer]]
        if problem:
            notes.insert(0, problem)
        elif drawn and drawn != name:
            notes.append(f'{name} isn\'t used for {dx_name(dx)} in this wrapper, so this game is drawn by {drawn}.')
        elif not drawn and choice != 'auto':
            notes.append('No Direct3D found in the game\'s executable, so the layer probably doesn\'t matter.')
        if mode != 'd3dmetal':
            notes.append(f'Play restarts Steam on {name} for this game; other games switch it back.')
        choices[choice] = {'layer': layer, 'name': name, 'mode': mode, 'renders': drawn,
                           'ok': problem is None, 'd3dmetalSettings': drawn == 'D3DMetal' or (not dx and mode == 'd3dmetal'),
                           'note': ' '.join(notes)}
    a = choices['auto']
    a['note'] = (f'{dx_name(dx)}, so {LAYERS[auto][0]}. ' if dx and dx[0].isdigit()
                 else 'No Direct3D found in the game\'s executable, so D3DMetal (Steam\'s usual layer). ') + a['note']
    a['note'] = a['note'].strip()
    chosen = settings.get('graphicsLayer', 'auto')
    return {'directx': dx, 'auto': auto, 'setting': chosen, 'current': choices.get(chosen, a), 'choices': choices}


def die(msg):
    print(f'profilectl: {msg}', file=sys.stderr)
    sys.exit(1)


def ts():
    return time.strftime('%Y%m%d-%H%M%S')


def read_json(path):
    with open(path, encoding='utf-8') as f:
        return json.load(f)


def write_json(path, data, backup=True):
    if backup and os.path.exists(path):
        bdir = os.path.join(BACKUP, 'profiles')
        os.makedirs(bdir, exist_ok=True)
        shutil.copy2(path, os.path.join(bdir, f'{os.path.basename(path)}.{ts()}'))
    tmp = path + '.tmp'
    with open(tmp, 'w', encoding='utf-8') as f:
        json.dump(data, f, indent=2)
        f.write('\n')
    os.replace(tmp, path)


def load(appid):
    default = read_json(os.path.join(PROFILES, 'default.json'))
    path = os.path.join(PROFILES, f'{appid}.json')
    prof = read_json(path) if os.path.exists(path) else {'appid': appid}
    defaults = {**default.get('defaults', {}), **prof.get('defaults', {})}
    settings = {**defaults, **prof.get('settings', {})}
    schema = GENERIC_SETTINGS + [{'group': 'game', **g} for g in prof.get('gameSettings', [])]
    costs = {**default.get('costs', {}), **prof.get('costs', {})}
    schema = [{**s, 'cost': s.get('cost', costs.get(s['key']))} for s in schema]
    return prof, path, settings, defaults, schema


def env_for(prof, settings):
    fps = int(settings.get('fpsCap', 0) or 0)
    env = {
        'D3DM_SUPPORT_DXR': '1' if settings.get('dxr') else '0',
        'D3DM_MAX_FPS': str(fps) if fps > 0 else '',
        'D3DM_MTL4': {'on': '1', 'off': '0'}.get(settings.get('metal4', 'default'), ''),
        'D3DM_ENABLE_METALFX': '1' if settings.get('metalfx') else '',
        'MTL_HUD_ENABLED': '1' if settings.get('metalHud') else '',
    }
    for k, v in prof.get('env', {}).items():
        if not ENV_NAME.fullmatch(k):
            raise ValueError(f'env var {k!r} not allowed (only D3DM_/MTL_/WINE/MVK_/DXVK_/ROSETTA_ names)')
        env[k] = str(v).format(**settings)
    return env


def reg_value(v):
    v = str(v)
    if re.fullmatch(r'dword:[0-9a-fA-F]{8}', v):
        return v
    return '"' + v.replace('\\', '\\\\').replace('"', '\\"') + '"'


def dpi_layers(prof):
    det = prof.get('detected') or {}
    names = [os.path.basename(rel).lower() for rel in det.get('exePaths') or []] or [e.lower() for e in prof.get('exes', [])]
    return {n: '~ HIGHDPIAWARE' for n in names if n}


def reg_text(prof):
    wine = prof.get('wine', {})
    blocks = []
    for key, vals in wine.get('global', {}).items():
        blocks.append((key, vals))
    if wine.get('highDpiAware') and (layers := dpi_layers(prof)):
        blocks.append(('HKCU\\Software\\Microsoft\\Windows NT\\CurrentVersion\\AppCompatFlags\\Layers', layers))
    for exe in prof.get('exes', []):
        for sub, vals in wine.get('perExe', {}).items():
            blocks.append((f'HKCU\\Software\\Wine\\AppDefaults\\{exe}\\{sub}', vals))
    if not blocks:
        return None
    out = ['REGEDIT4', '']
    for key, vals in blocks:
        key = re.sub(r'^HKCU\\', 'HKEY_CURRENT_USER\\\\', key)
        out.append(f'[{key}]')
        for name, val in vals.items():
            out.append('"' + name.replace('\\', '\\\\').replace('"', '\\"') + f'"={reg_value(val)}')
        out.append('')
    return '\r\n'.join(out) + '\r\n'


def expand(path):
    for k, v in PLACEHOLDERS.items():
        path = path.replace(k, v)
    return path


def find_value(text, fmt, key):
    if fmt == 'xmltag':
        m = re.search(rf'<{re.escape(key)}>([^<]*)</{re.escape(key)}>', text)
    elif fmt == 'ini':
        m = re.search(rf'(?m)^{re.escape(key)}=(.*?)\r?$', text)
    else:
        die(f'unknown config format {fmt}')
    return m


def replace_value(text, fmt, key, value):
    m = find_value(text, fmt, key)
    if not m:
        return text, False
    return text[:m.start(1)] + value + text[m.end(1):], True


def parse_like(raw, example):
    try:
        if isinstance(example, bool):
            return raw.strip().lower() in ('1', 'true', 'y', 'yes')
        if isinstance(example, int):
            return int(round(float(raw)))
        if isinstance(example, float):
            return float(raw)
    except ValueError:
        return None
    return raw


def apply_config(appid, dry=False):
    prof, path, settings, _, _ = load(appid)
    edits = prof.get('configEdits', [])
    if not edits:
        print('no config edits')
        return
    os.makedirs(STATE, exist_ok=True)
    state_path = os.path.join(STATE, f'{appid}.json')
    state = read_json(state_path) if os.path.exists(state_path) else {'applied': {}}
    applied = state.setdefault('applied', {})

    adopted = {}
    for e in edits:
        fpath = expand(e['file'])
        if not os.path.exists(fpath):
            continue
        text = open(fpath, encoding='utf-8', errors='surrogateescape', newline='').read()
        for key, tmpl in e['set'].items():
            m = re.fullmatch(r'\{(\w+)(?::[^}]*)?\}', tmpl)
            found = find_value(text, e['format'], key)
            if not (m and found):
                continue
            name, cur, last = m.group(1), found.group(1), applied.get(f'{e["file"]}|{key}')
            if last is not None and cur != last and name not in adopted:
                val = parse_like(cur, settings.get(name))
                if val is not None and val != settings.get(name):
                    adopted[name] = val
                    print(f'adopted in-game change: {name} {settings.get(name)} -> {val} (from {key})')
    if adopted and not dry:
        prof.setdefault('settings', {}).update(adopted)
        write_json(path, prof)
        settings.update(adopted)

    for e in edits:
        fpath = expand(e['file'])
        if not os.path.exists(fpath):
            print(f'skip (not created by the game yet): {e["file"]}')
            continue
        raw = open(fpath, encoding='utf-8', errors='surrogateescape', newline='').read()
        text = raw
        for key, tmpl in e['set'].items():
            want = tmpl.format(**settings)
            found = find_value(text, e['format'], key)
            if found and found.group(1) != want and not re.fullmatch(r'\{(\w+)(?::[^}]*)?\}', tmpl):
                why = f': {e["note"]}' if e.get('note') else ''
                print(f'{"would put" if dry else "put"} back {key} {found.group(1)} -> {want}{why}')
            text, ok = replace_value(text, e['format'], key, want)
            if not ok:
                print(f'warning: {key} not found in {os.path.basename(fpath)}')
                continue
            applied[f'{e["file"]}|{key}'] = want
        if text != raw:
            if dry:
                print(f'would change {os.path.basename(fpath)}')
                continue
            bdir = os.path.join(BACKUP, 'profile-edits', appid)
            os.makedirs(bdir, exist_ok=True)
            shutil.copy2(fpath, os.path.join(bdir, f'{os.path.basename(fpath)}.{ts()}'))
            with open(fpath + '.tmp', 'w', encoding='utf-8', errors='surrogateescape', newline='') as f:
                f.write(text)
            os.replace(fpath + '.tmp', fpath)
            print(f'changed {os.path.basename(fpath)} (backup in backup/profile-edits/{appid}/)')
        else:
            print(f'unchanged {os.path.basename(fpath)}')
    if not dry:
        write_json(state_path, state, backup=False)


def validate(schema, key, raw):
    spec = next((s for s in schema if s['key'] == key), None)
    if spec is None:
        die(f'unknown setting {key}')
    t = spec['type']
    if t == 'bool':
        if raw.lower() not in ('true', 'false', '1', '0'):
            die(f'{key}: expected true/false')
        return raw.lower() in ('true', '1')
    if t == 'choice':
        for val, _ in spec['options']:
            if str(val) == raw:
                return val
        die(f'{key}: must be one of {[v for v, _ in spec["options"]]}')
    if t in ('percent', 'int'):
        try:
            v = int(raw)
        except ValueError:
            die(f'{key}: expected a whole number')
        if not spec.get('min', v) <= v <= spec.get('max', v):
            die(f'{key}: out of range {spec.get("min")}..{spec.get("max")}')
        return v
    die(f'{key}: unsupported type {t}')


def gamescan():
    return load_module('gamescan')


UE_BORDERLESS_FIX = 'Borderless fullscreen, so clicks land where you point on a Retina screen'
UE_BORDERLESS_NOTE = 'exclusive Fullscreen loses mouse clicks under Wine on this Mac; Borderless fills the screen the same way'
MODESET_FIX = ('Resolution changes in the game are emulated by Wine (EmulateModeset), so the Mac display mode '
               'stays native and clicks stay aligned')


def add_modeset_fix(prof):
    prof.setdefault('wine', {}).setdefault('perExe', {}).setdefault('X11 Driver', {})['EmulateModeset'] = 'y'
    fixes = prof.setdefault('fixes', [])
    if MODESET_FIX not in fixes:
        fixes.insert(1 if UE_BORDERLESS_FIX in fixes else 0, MODESET_FIX)


def ue_config_edits(facts):
    paths = facts.get('exePaths') or []
    if not (facts.get('engine') or {}).get('name', '').startswith('Unreal Engine') or not paths:
        return []
    proj = re.split(r'[\\/]', paths[-1])[0]
    if proj.lower() == 'engine' or len(re.split(r'[\\/]', paths[-1])) < 2:
        return []
    keys = {'FullscreenMode': '1', 'LastConfirmedFullscreenMode': '1', 'PreferredFullscreenMode': '1'}
    return [{'file': f'%LOCALAPPDATA%/{proj}/Saved/Config/{plat}/GameUserSettings.ini', 'format': 'ini', 'set': dict(keys),
             'note': UE_BORDERLESS_NOTE}
            for plat in ('Windows', 'WindowsNoEditor')]


def cmd_autoprofile(appid):
    path = os.path.join(PROFILES, f'{appid}.json')
    try:
        facts = gamescan().scan_game(appid)
    except FileNotFoundError:
        die(f'{appid} is not installed (no Epic install record), so there are no files to read' if appid.startswith('epic-')
            else f'{appid} is not installed in Steam (no appmanifest), so there are no files to read')
    if os.path.exists(path):
        prof = read_json(path)
        old = {k: v for k, v in (prof.get('detected') or {}).items() if k not in ('scannedAt', 'seconds')}
        new = {k: v for k, v in facts.items() if k not in ('scannedAt', 'seconds')}
        if old == new:
            print(json.dumps({'appid': appid, 'created': False, 'updated': False}))
            return
        prof['detected'] = facts
        if prof.get('auto') and not prof.get('configEdits') and (edits := ue_config_edits(facts)):
            prof['configEdits'] = edits
            if UE_BORDERLESS_FIX not in prof.setdefault('fixes', []):
                prof['fixes'].insert(0, UE_BORDERLESS_FIX)
            add_modeset_fix(prof)
        write_json(path, prof)
        print(json.dumps({'appid': appid, 'created': False, 'updated': True}))
        return
    if not facts['exes']:
        die(f'no game executable found for {appid} in {facts["root"]}')
    prof = {
        'schema': 1,
        'appid': appid,
        'name': facts.get('name') or appid,
        'auto': True,
        'exes': facts['exes'],
        'defaults': {},
        'settings': {},
        'wine': {'perExe': {'Mac Driver': {'LeftCommandIsCtrl': 'n', 'RightCommandIsCtrl': 'n'}}},
        'fixes': ["\u2318Q quits the game (Command isn't treated as Ctrl)"],
        'notes': [f'Created automatically on {time.strftime("%Y-%m-%d")} from the game files (gamescan.py); '
                  'settings start at the defaults in default.json.'],
        'detected': facts,
    }
    if edits := ue_config_edits(facts):
        prof['configEdits'] = edits
        prof['fixes'].insert(0, UE_BORDERLESS_FIX)
        add_modeset_fix(prof)
    if appid.startswith('epic-'):
        prof['wine']['global'] = {'HKCU\\Software\\Wine\\DllOverrides': {'*EOSOVH-Win64-Shipping': '', '*EOSOVH-Win32-Shipping': ''}}
        prof['fixes'].append('Epic overlay (EOS Overlay) is off: its hook DLL is disabled in Wine. Under Wine + D3DMetal '
                             'its renderer crashes, and it can swallow mouse clicks.')
    os.makedirs(PROFILES, exist_ok=True)
    write_json(path, prof)
    print(json.dumps({'appid': appid, 'created': True, 'exes': facts['exes'],
                      'directx': facts['directx']['primary'], 'engine': facts['engine']['name']}))


def snapctl():
    return load_module('snapctl')


def show(spec, v):
    if spec['type'] == 'bool':
        return 'On' if v else 'Off'
    for val, label in spec.get('options', []):
        if val == v:
            return label
    return f'{v}%' if spec['type'] == 'percent' else str(v)


def snapshot_before(prof, appid, schema, old, new):
    changes = [(s, old.get(s['key']), new[s['key']]) for s in schema
               if s['key'] in new and old.get(s['key']) != new[s['key']]]
    if not changes:
        return
    name = prof.get('name') or appid
    if len(changes) <= 2:
        what = ', '.join(f"{s['label']} {show(s, a)} → {show(s, b)}" for s, a, b in changes)
        reason = f'Before changing {name}: {what}'
    else:
        reason = f'Before changing {len(changes)} {name} settings'
    try:
        snapctl().take('auto', reason, if_changed=True)
    except Exception as e:
        die(f"couldn't take a snapshot first ({e}), so nothing was changed")


def cmd_set(appid, pairs):
    prof, path, settings, _, schema = load(appid)
    new = {}
    for p in pairs:
        if '=' not in p:
            die(f'expected key=value, got {p}')
        k, v = p.split('=', 1)
        new[k] = validate(schema, k, v)
    snapshot_before(prof, appid, schema, settings, new)
    prof.setdefault('appid', appid)
    prof.setdefault('settings', {}).update(new)
    write_json(path, prof)
    print(json.dumps(new))


def previous_settings(appid, path, settings, defaults):
    bdir = os.path.join(BACKUP, 'profiles')
    if not os.path.isdir(bdir):
        return None
    pat = re.compile(re.escape(f'{appid}.json') + r'\.(\d{8})-(\d{6})')
    for name in sorted(os.listdir(bdir), reverse=True):
        m = pat.fullmatch(name)
        if not m:
            continue
        old = {**defaults, **read_json(os.path.join(bdir, name)).get('settings', {})}
        if any(old.get(k) != v for k, v in settings.items() if k in old):
            return f'{m.group(1)[:4]}-{m.group(1)[4:6]}-{m.group(1)[6:]} {m.group(2)[:2]}:{m.group(2)[2:4]}', old
    return None


def undo_changes(settings, old, schema):
    out = []
    for s in schema:
        k = s['key']
        if k in old and old[k] != settings.get(k):
            out.append({'key': k, 'label': s['label'], 'from': show(s, settings.get(k)), 'to': show(s, old[k]),
                        'value': old[k]})
    return out


def cmd_undo_preview(appid):
    prof, path, settings, defaults, schema = load(appid)
    prev = previous_settings(appid, path, settings, defaults) if os.path.exists(path) else None
    if not prev:
        print(json.dumps({'available': False, 'changes': []}))
        return
    changes = undo_changes(settings, prev[1], schema)
    print(json.dumps({'available': bool(changes), 'when': prev[0],
                      'changes': [{k: c[k] for k in ('label', 'from', 'to')} for c in changes]}))


def cmd_undo(appid):
    prof, path, settings, defaults, schema = load(appid)
    prev = previous_settings(appid, path, settings, defaults) if os.path.exists(path) else None
    changes = undo_changes(settings, prev[1], schema) if prev else []
    if not changes:
        die('there is no earlier version of these settings to go back to')
    new = {c['key']: c['value'] for c in changes}
    snapshot_before(prof, appid, schema, settings, new)
    prof.setdefault('settings', {}).update(new)
    prof.setdefault('notes', []).append(
        f"{time.strftime('%F')}: undo: put back " + ', '.join(f"{c['label']} {c['to']}" for c in changes) + '.')
    write_json(path, prof)
    print(json.dumps([{k: c[k] for k in ('label', 'from', 'to')} for c in changes]))


def cmd_reset(appid):
    prof, path, settings, defaults, schema = load(appid)
    snapshot_before(prof, appid, schema, settings, defaults)
    prof['settings'] = dict(defaults)
    write_json(path, prof)
    print(json.dumps(prof['settings']))


def screen_help(schema):
    if not any('{' in (s.get('help') or '') for s in schema):
        return schema
    scr = GAMECFG.screen()
    hz = scr['hz'] if scr else 0
    if hz >= 90 and hz % 60 == 0:
        n = {2: 'two', 3: 'three', 4: 'four'}.get(hz // 60, str(hz // 60))
        fps = (f'60 shows each frame for exactly {n} refreshes of the {hz} Hz screen, so motion is even; '
               'higher caps feel quicker but stutter whenever the game can\'t hold them.')
    elif hz == 60:
        fps = '60 matches the 60 Hz screen, so higher caps are never shown; 30 saves power and heat.'
    else:
        fps = ('A cap that divides the screen\'s refresh rate evenly keeps motion even; higher caps feel quicker '
               'but stutter whenever the game can\'t hold them.')
    subs = [('{fpsCapHelp}', fps)]
    if scr:
        subs += [('{screenWidth}', str(scr['width'])), ('{screenHeight}', str(scr['height'])), ('{screenHz}', str(hz))]
    else:
        subs += [('{screenWidth} × {screenHeight}', 'full-resolution'), ('{screenWidth}', 'full'),
                 ('{screenHeight}', 'full'), ('{screenHz} Hz', 'native refresh rate'), ('{screenHz}', 'native')]

    def fill(t):
        for a, b in subs:
            t = t.replace(a, b)
        return t
    return [{**s, 'help': fill(s['help'])} if s.get('help') else s for s in schema]


def cmd_get(appid):
    prof, path, settings, defaults, schema = load(appid)
    schema = screen_help(schema)
    print(json.dumps({
        'appid': appid, 'name': prof.get('name'), 'hasProfile': os.path.exists(path),
        'settings': settings, 'defaults': defaults, 'schema': schema,
        'env': env_for(prof, settings), 'notes': prof.get('notes', []), 'fixes': prof.get('fixes', []),
        'bottleneck': prof.get('bottleneck'),
        'auto': prof.get('auto', False), 'detected': prof.get('detected'),
        'graphics': layer_info(prof, settings),
        'verdict': game_verdict(prof),
    }, indent=2))


def game_verdict(prof):
    det = prof.get('detected')
    if not det:
        return {'runs': True, 'blocked': [], 'warnings': [], 'unknown': True}
    return gamescan().verdict(det)


def cmd_precheck(appid):
    prof, *_ = load(appid)
    v = game_verdict(prof)
    name = prof.get('name') or appid
    if not v['runs']:
        print(f"{name} won't run on Mac: " + ' '.join(b['reason'] for b in v['blocked'])
              + ' Not launched; nothing was worked around.')
        sys.exit(4)
    for w in v['warnings']:
        print(f'warning: {w["reason"]}')
    if v.get('unknown'):
        print('no scan facts for this game yet; not checked')


def cmd_status():
    out = {}
    for f in sorted(os.listdir(PROFILES)):
        if f.endswith('.json') and GAME_ID.fullmatch(f[:-5]):
            try:
                out[f[:-5]] = game_verdict(read_json(os.path.join(PROFILES, f)))
            except Exception as e:
                out[f[:-5]] = {'runs': True, 'blocked': [], 'warnings': [], 'error': str(e)}
    print(json.dumps(out))


def cmd_check():
    ok = True
    for f in sorted(os.listdir(PROFILES)):
        if not f.endswith('.json'):
            continue
        try:
            d = read_json(os.path.join(PROFILES, f))
            appid = f[:-5]
            if appid != 'default':
                prof, _, settings, _, schema = load(appid)
                for spec in schema:
                    if spec['key'] not in settings:
                        raise ValueError(f'setting {spec["key"]} has no value/default')
                    if spec.get('cost') not in COSTS + (None,):
                        raise ValueError(f'setting {spec["key"]}: cost must be one of {COSTS}')
                b = prof.get('bottleneck')
                if b is not None and b.get('resource') not in ('cpu', 'gpu'):
                    raise ValueError('bottleneck.resource must be cpu or gpu')
                for e in prof.get('configEdits', []):
                    for tmpl in e['set'].values():
                        tmpl.format(**settings)
                reg_text(prof)
                env_for(prof, settings)
                layer_info(prof, settings)
                game_verdict(prof)
            print(f'ok   {f}')
        except Exception as ex:
            ok = False
            print(f'FAIL {f}: {ex}')
    sys.exit(0 if ok else 1)


def battery_cap_enabled():
    return bool((CFG.get('battery') or {}).get('capEnabled'))


def cmd_battery_cap(arg):
    global CFG
    if arg not in (None, 'on', 'off'):
        die('battery-cap takes on or off')
    if arg:
        import contextlib
        import io
        with contextlib.redirect_stdout(io.StringIO()):
            GAMECFG.cmd_set('battery.capEnabled', 'true' if arg == 'on' else 'false')
        CFG = GAMECFG.resolve()
    print(json.dumps({'enabled': battery_cap_enabled()}))


def main(argv):
    if len(argv) < 2:
        die(USAGE)
    cmd = argv[1]
    if cmd == 'battery-cap':
        return cmd_battery_cap(argv[2] if len(argv) > 2 else None)
    if cmd == 'check':
        return cmd_check()
    if cmd == 'status':
        return cmd_status()
    if len(argv) < 3:
        die('missing APPID')
    appid = argv[2]
    if not (appid == 'default' or GAME_ID.fullmatch(appid)):
        die('APPID must be a Steam appid or epic-<AppName>')
    if cmd == 'env':
        prof, path, settings, _, schema = load(appid)
        if appid != 'default':
            try:
                p = load_module('sessionctl').plan(appid, settings)
            except Exception as e:
                p = {'fpsCap': int(settings.get('fpsCap') or 0), 'source': 'user',
                     'reason': f'smart features skipped ({type(e).__name__}: {e})'}
            if p.get('finishTune'):
                prof.setdefault('appid', appid)
                prof.setdefault('settings', {}).update(fpsCap=p['finishTune'], autoTune=False)
                write_json(path, prof)
                settings = {**settings, 'fpsCap': p['finishTune'], 'autoTune': False}
            bcap = int(settings.get('batteryCap') or 0) if battery_cap_enabled() else 0
            if bcap and on_battery() and (not p['fpsCap'] or bcap < p['fpsCap']):
                p = {**p, 'fpsCap': bcap, 'source': 'battery',
                     'reason': f'on battery: frame rate capped at {bcap} fps' + (f" ({p['reason']})" if p['reason'] else '')}
            if battery_cap_enabled() and on_battery() and settings.get('batteryLite', True) \
                    and (settings.get('dxr') or settings.get('metalfx')):
                settings = {**settings, 'dxr': False, 'metalfx': False}
                p = {**p, 'reason': (p['reason'] + '; ' if p['reason'] else '') + 'on battery: ray tracing and MetalFX off'}
            if p['reason']:
                print(f"# {p['reason']}")
            user_cap = int(settings.get('fpsCap') or 0)
            settings = {**settings, 'fpsCap': p['fpsCap']}
            applied = {'fpsCap': p['fpsCap'], 'userCap': user_cap, 'source': p['source'], 'reason': p['reason'],
                       'metalfx': bool(settings.get('metalfx')), 'dxr': bool(settings.get('dxr')),
                       'graphicsLayer': layer_info(prof, settings)['current']['layer'], 'engine': engine_label(),
                       'onBattery': on_battery(), 'at': ts()}
            os.makedirs(CFG['logs'], exist_ok=True)
            with open(os.path.join(CFG['logs'], f'.applied-{appid}.json'), 'w', encoding='utf-8') as f:
                json.dump(applied, f)
        for k, v in env_for(prof, settings).items():
            print(f'{k}={v}')
    elif cmd == 'launch-exe':
        prof, _, settings, _, _ = load(appid)
        rel = shipping_exe(prof) if settings.get('skipStarter') else None
        if not rel:
            sys.exit(3)
        print(rel)
    elif cmd == 'layer':
        prof, _, settings, _, _ = load(appid)
        cur = layer_info(prof, settings)['current']
        print(f"{cur['mode']} {cur['layer']}")
    elif cmd == 'reg':
        prof, *_ = load(appid)
        text = reg_text(prof)
        if text is None:
            sys.exit(3)
        with open(argv[3], 'w', encoding='utf-8', newline='') as f:
            f.write(text)
        print(hashlib.sha256(text.encode()).hexdigest()[:12])
    elif cmd == 'config':
        apply_config(appid, dry='--dry-run' in argv)
    elif cmd == 'get':
        cmd_get(appid)
    elif cmd == 'set':
        cmd_set(appid, argv[3:])
    elif cmd == 'undo-preview':
        cmd_undo_preview(appid)
    elif cmd == 'undo':
        cmd_undo(appid)
    elif cmd == 'reset':
        cmd_reset(appid)
    elif cmd == 'autoprofile':
        cmd_autoprofile(appid)
    elif cmd == 'precheck':
        cmd_precheck(appid)
    else:
        die(f'unknown command {cmd}')


if __name__ == '__main__':
    main(sys.argv)
