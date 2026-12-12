#!/usr/bin/python3 -I
USAGE = """\
gamescan.py scan APPID            JSON facts for a Steam game in the Wine Steam library
gamescan.py scan-dir DIR [NAME]   same for any folder (non-Steam games)
"""
import importlib.util
import json
import mmap
import os
import re
import struct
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
    sys.exit(f'gamescan: {e}')
STEAM = CFG['steamDir']
SCANNER_VERSION = 2

SKIP_EXE = re.compile(
    r'(launcher|crash|report|unins|setup|install|redist|vcredist|vc_redist|dxsetup|dotnet|ndp\d|'
    r'prereq|easyanticheat|start_protected_game|eac_|beservice|battleye|_be\.exe$|eaanticheat|'
    r'cefprocess|cefsharp|helper|webhelper|updater|update\.exe|patcher|steamerrorreporter|'
    r'unitycrashhandler|crs-handler|errorreport|bugreport|benchmark|dedicated|server|editor|'
    r'touchup|activation|uplay|origin|ubisoftconnect|gamelaunchhelper)', re.I)
SKIP_DIR = re.compile(r'^(_commonredist|redist|redistributables?|__installer|directx|dotnet|vcredist|'
                      r'support|installers?|prereq\w*|easyanticheat|battleye|eaanticheat|thirdparty|'
                      r'commonredist|_redist|tools|editor|sdk)$', re.I)

DX_DLLS = {'d3d12.dll': '12', 'd3d11.dll': '11', 'd3d10_1.dll': '10', 'd3d10.dll': '10', 'd3d9.dll': '9',
           'd3d8.dll': '8', 'ddraw.dll': '7 (DirectDraw)', 'opengl32.dll': 'OpenGL', 'vulkan-1.dll': 'Vulkan'}
RUNTIME_DLLS = [
    (re.compile(r'^(msvcp140|vcruntime140|vcruntime140_1|concrt140|msvcp140_\d)\.dll$', re.I), 'Visual C++ 2015-2022'),
    (re.compile(r'^(msvcp120|msvcr120)\.dll$', re.I), 'Visual C++ 2013'),
    (re.compile(r'^(msvcp110|msvcr110)\.dll$', re.I), 'Visual C++ 2012'),
    (re.compile(r'^(msvcp100|msvcr100)\.dll$', re.I), 'Visual C++ 2010'),
    (re.compile(r'^(msvcp90|msvcr90)\.dll$', re.I), 'Visual C++ 2008'),
    (re.compile(r'^(msvcp80|msvcr80)\.dll$', re.I), 'Visual C++ 2005'),
    (re.compile(r'^mscoree\.dll$', re.I), '.NET Framework'),
    (re.compile(r'^(d3dx9_\d+|d3dx10_\d+|d3dx11_\d+|d3dcompiler_4[0-3]|xinput1_[123]|xaudio2_[0-7]|x3daudio1_\d|xactengine\d_\d)\.dll$', re.I),
     'DirectX June 2010 runtime (D3DX/XInput/XAudio)'),
    (re.compile(r'^physx\w*\.dll$', re.I), 'PhysX'),
    (re.compile(r'^xnafx40_redist|microsoft\.xna', re.I), 'XNA Framework 4.0'),
]
REDIST_NAMES = [
    (re.compile(r'vc_?redist|vcredist|msvc', re.I), 'Visual C++ redistributable'),
    (re.compile(r'dxsetup|directx|dxwebsetup', re.I), 'DirectX June 2010 runtime'),
    (re.compile(r'dotnet|ndp\d|netfx', re.I), '.NET Framework installer'),
    (re.compile(r'xna', re.I), 'XNA Framework'),
    (re.compile(r'physx', re.I), 'PhysX'),
    (re.compile(r'ueprereq', re.I), 'Unreal prerequisites (VC++ runtime)'),
    (re.compile(r'oalinst|openal', re.I), 'OpenAL'),
]
ANTI_CHEAT = [
    ('EA Javelin anti-cheat', re.compile(r'^(eaanticheat(\.gameservicelauncher)?(\.exe)?|eaac\w*\.sys)$', re.I), True,
     'EA Javelin runs as a Windows kernel driver, which Wine can\'t load.'),
    ('Easy Anti-Cheat', re.compile(r'^(easyanticheat(_eos)?(_setup)?(\.exe|\.sys)?|start_protected_game\.exe|easyanticheat_x64\.dll)$', re.I), True,
     'Easy Anti-Cheat needs its Windows kernel driver, or a Linux-only runtime from Proton; Wine on macOS has neither.'),
    ('BattlEye', re.compile(r'^(battleye|beservice(_x64)?\.exe|bedaisy\.sys|beclient(_x64)?\.dll)$', re.I), True,
     'BattlEye needs its Windows kernel driver, or a Linux-only runtime from Proton; Wine on macOS has neither.'),
    ('Riot Vanguard', re.compile(r'^(vgc\.exe|vgk\.sys|vanguard)$', re.I), True,
     'Vanguard is a Windows kernel driver that has to start with Windows.'),
    ('nProtect GameGuard', re.compile(r'^(gameguard|gamemon(64)?\.des|npgamemon\.exe)$', re.I), True,
     'GameGuard runs as a Windows kernel driver, which Wine can\'t load.'),
    ('XIGNCODE3', re.compile(r'^(xigncode|x3\.xem|xhunter1\.sys)$', re.I), True,
     'XIGNCODE3 runs as a Windows kernel driver, which Wine can\'t load.'),
    ('PunkBuster', re.compile(r'^(pnkbstr[ab]\.exe|pbsvc\.exe)$', re.I), False,
     'PunkBuster is an ordinary Windows service: the game may run, but servers that require it can kick you.'),
    ('Denuvo Anti-Cheat', re.compile(r'^(denuvo-anti-cheat\w*|denuvo-anticheat\w*)$', re.I), True,
     'Denuvo Anti-Cheat runs as a Windows kernel driver, which Wine can\'t load.'),
    ('Ricochet', re.compile(r'^(randgrid\.sys|ricochet\w*\.sys)$', re.I), True,
     'Ricochet runs as a Windows kernel driver, which Wine can\'t load.'),
    ('ACE (Anti-Cheat Expert)', re.compile(r'^(ace-base\w*\.sys|sguard64\.exe|anticheatexpert)$', re.I), True,
     'ACE runs as a Windows kernel driver, which Wine can\'t load.'),
    ('mhyprot', re.compile(r'^mhyprot\d*\.sys$', re.I), True,
     'mhyprot is a Windows kernel driver, which Wine can\'t load.'),
    ('FACEIT', re.compile(r'^faceit(service)?\.(exe|sys)$', re.I), True,
     'FACEIT anti-cheat runs as a Windows kernel driver, which Wine can\'t load.'),
]
DRM = [
    ('Denuvo Anti-Tamper', 'may refuse to start after hardware or system changes; usually runs under Wine',
     re.compile(r'denuvo', re.I), [b'.arch', b'.denuvo'], False),
    ('SecuROM', 'uses a kernel driver on older releases; those do not run under Wine', re.compile(r'^(securom\w*|paul\.dll)$', re.I), [b'.securom'], False),
    ('StarForce', 'kernel driver; does not run under Wine', re.compile(r'^(protect\.dll|protect\.exe|sfdrv\d*\.sys)$', re.I), [], True),
    ('SafeDisc', 'kernel driver; does not run under Wine', re.compile(r'^(clcd\d*\.dll|secdrv\.sys|00000001\.tmp)$', re.I), [b'stxt774', b'stxt371'], True),
]


class PE:

    def __init__(self, path):
        self.path = path
        self.ok = False
        self.imports, self.exports, self.sections = [], [], []
        try:
            self._parse()
            self.ok = True
        except (OSError, struct.error, ValueError, IndexError):
            pass

    def _parse(self):
        with open(self.path, 'rb') as f:
            head = f.read(0x40)
            if head[:2] != b'MZ':
                raise ValueError('not MZ')
            pe_off = struct.unpack_from('<I', head, 0x3c)[0]
            f.seek(pe_off)
            hdr = f.read(24)
            if hdr[:4] != b'PE\0\0':
                raise ValueError('not PE')
            self.machine, nsec = struct.unpack_from('<HH', hdr, 4)
            opt_size = struct.unpack_from('<H', hdr, 20)[0]
            opt = f.read(opt_size)
            magic = struct.unpack_from('<H', opt, 0)[0]
            self.pe32plus = magic == 0x20b
            self.subsystem = struct.unpack_from('<H', opt, 68)[0]
            dd = 112 if self.pe32plus else 96
            nrva = struct.unpack_from('<I', opt, dd - 4)[0]
            self.dirs = [struct.unpack_from('<II', opt, dd + 8 * i) for i in range(min(nrva, 16))]
            for _ in range(nsec):
                s = f.read(40)
                name = s[:8].rstrip(b'\0')
                vsize, va, rawsize, rawptr = struct.unpack_from('<IIII', s, 8)
                self.sections.append((name, va, max(vsize, rawsize), rawptr))
            self.f = f
            self.imports = self._imports() + self._delay_imports()
            self.exports = self._exports()
            self.dotnet = len(self.dirs) > 14 and self.dirs[14][0] != 0
        self.f = None

    def _off(self, rva):
        for _, va, size, ptr in self.sections:
            if va <= rva < va + size:
                return rva - va + ptr
        raise ValueError('rva outside sections')

    def _cstr(self, rva, limit=256):
        self.f.seek(self._off(rva))
        return self.f.read(limit).split(b'\0', 1)[0].decode('latin-1')

    def _imports(self):
        if len(self.dirs) < 2 or not self.dirs[1][0]:
            return []
        out, off = [], self._off(self.dirs[1][0])
        for i in range(4096):
            self.f.seek(off + 20 * i)
            d = self.f.read(20)
            if len(d) < 20 or d == b'\0' * 20:
                break
            name_rva = struct.unpack_from('<I', d, 12)[0]
            if name_rva:
                out.append(self._cstr(name_rva).lower())
        return out

    def _delay_imports(self):
        if len(self.dirs) < 14 or not self.dirs[13][0]:
            return []
        out, off = [], self._off(self.dirs[13][0])
        for i in range(4096):
            self.f.seek(off + 32 * i)
            d = self.f.read(32)
            if len(d) < 32 or d == b'\0' * 32:
                break
            attrs, name_rva = struct.unpack_from('<II', d, 0)
            if name_rva and attrs & 1:
                out.append(self._cstr(name_rva).lower())
        return out

    def _exports(self):
        if not self.dirs or not self.dirs[0][0]:
            return []
        self.f.seek(self._off(self.dirs[0][0]))
        d = self.f.read(40)
        n_names, names_rva = struct.unpack_from('<I', d, 24)[0], struct.unpack_from('<I', d, 32)[0]
        if not n_names or n_names > 100000:
            return []
        self.f.seek(self._off(names_rva))
        rvas = struct.unpack('<%dI' % n_names, self.f.read(4 * n_names))
        return [self._cstr(r, 128) for r in rvas[:2000]]

    @property
    def arch(self):
        return {0x14c: '32-bit', 0x8664: '64-bit', 0xaa64: 'ARM64'}.get(self.machine, f'machine 0x{self.machine:x}')

    @property
    def gui(self):
        return self.subsystem == 2


def file_contains(path, needles, limit=600_000_000):
    try:
        size = os.path.getsize(path)
        if not size or size > limit:
            return [False] * len(needles)
        with open(path, 'rb') as f, mmap.mmap(f.fileno(), 0, access=mmap.ACCESS_READ) as m:
            return [m.find(n) >= 0 for n in needles]
    except (OSError, ValueError):
        return [False] * len(needles)


def find_in_file(path, pattern, limit=600_000_000):
    try:
        size = os.path.getsize(path)
        if not size or size > limit:
            return None
        with open(path, 'rb') as f, mmap.mmap(f.fileno(), 0, access=mmap.ACCESS_READ) as m:
            r = pattern.search(m)
            return r.group(1) if r else None
    except (OSError, ValueError):
        return None


def walk(root, max_depth=7):
    root = root.rstrip('/')
    for dp, dn, fn in os.walk(root):
        rel = os.path.relpath(dp, root)
        depth = 0 if rel == '.' else rel.count(os.sep) + 1
        if depth >= max_depth:
            dn[:] = []
        dn[:] = [d for d in dn if not os.path.islink(os.path.join(dp, d))]
        for d in dn:
            yield (os.path.normpath(os.path.join(rel, d)), True)
        for n in fn:
            yield (os.path.normpath(os.path.join(rel, n)), False)


def in_skip_dir(rel):
    return any(SKIP_DIR.match(p) for p in rel.split(os.sep)[:-1])


UE_ASCII = re.compile(rb'\+\+UE[45]\+Release-(\d\.\d+)')
UE_UTF16 = re.compile(rb'\+\x00\+\x00U\x00E\x00[45]\x00\+\x00R\x00e\x00l\x00e\x00a\x00s\x00e\x00-\x00(\d\x00\.\x00\d\x00(?:\d\x00)?)')


def ue_version(path):
    v = find_in_file(path, UE_ASCII)
    if v:
        return v.decode()
    v = find_in_file(path, UE_UTF16)
    if v:
        return v.decode('utf-16-le')
    ue5, ue4 = file_contains(path, ['UE5-'.encode('utf-16-le') , 'UE4-Release'.encode('utf-16-le')])
    return '5.x' if ue5 else '4.x' if ue4 else None


UE_GAME_EXE = re.compile(r'^(?!engine[\\/])[^\\/]+[\\/]binaries[\\/]win(64|32)[\\/][^\\/]+\.exe$', re.I)


def detect_engine(root, entries, main_rel):
    names = {e[0].lower() for e in entries}
    files = [e[0] for e in entries if not e[1]]
    top = {r.split(os.sep)[0].lower() for r, _ in entries}
    if 'engine' in top and any(re.search(r'-win(64|32)-shipping\.exe$', f, re.I) or UE_GAME_EXE.match(f) for f in files):
        ver = ue_version(os.path.join(root, main_rel)) if main_rel else None
        major = ver.split('.')[0] if ver else None
        return {'name': f'Unreal Engine {major}' if major else 'Unreal Engine', 'version': ver}
    if any(f.lower().endswith('unityplayer.dll') for f in files) or any(n.endswith('_data') for n in top):
        ver = None
        for f in files:
            if f.lower().endswith(('globalgamemanagers', 'data.unity3d', 'maindata')) and f.count(os.sep) <= 2:
                ver = find_in_file(os.path.join(root, f), re.compile(rb'((?:20\d\d|[3-6])\.\d+\.\d+[abfp]\d+)'), limit=50_000_000)
                if ver:
                    ver = ver.decode()
                    break
        return {'name': 'Unity', 'version': ver,
                'scripting': 'IL2CPP' if any(f.lower().endswith('gameassembly.dll') for f in files) else 'Mono'}
    if any(f.lower().endswith('.pck') for f in files) or (main_rel and file_contains(os.path.join(root, main_rel), [b'GDPC'])[0]
                                                          and file_contains(os.path.join(root, main_rel), [b'Godot Engine'])[0]):
        return {'name': 'Godot', 'version': None}
    if 'bin' in top and any(n in names for n in ('bin/engine.dll', 'bin/x64/engine.dll')):
        return {'name': 'Source', 'version': None}
    if any(os.path.basename(f).lower() == 'data.win' for f in files):
        return {'name': 'GameMaker', 'version': None}
    if 'renpy' in top:
        return {'name': "Ren'Py", 'version': None}
    if any(f.lower().endswith(('.rgss3a', '.rgss2a', '.rgssad')) for f in files) or 'www' in top and any(
            os.path.basename(f).lower() == 'nw.exe' for f in files):
        return {'name': 'RPG Maker', 'version': None}
    low = [os.path.basename(f).lower() for f in files]
    if 'fna.dll' in low:
        return {'name': 'FNA', 'version': None}
    if 'monogame.framework.dll' in low:
        return {'name': 'MonoGame', 'version': None}
    if any(x.startswith('microsoft.xna.framework') for x in low):
        return {'name': 'XNA', 'version': None}
    return {'name': 'Other / unknown', 'version': None}


def pick_exes(root, entries):
    cands, skipped = [], []
    for rel, isdir in entries:
        if isdir or not rel.lower().endswith('.exe'):
            continue
        base = os.path.basename(rel)
        if SKIP_EXE.search(base) or in_skip_dir(rel) or any(rx.match(base) for _, rx, _, _ in ANTI_CHEAT):
            skipped.append(rel)
            continue
        pe = PE(os.path.join(root, rel))
        if not pe.ok:
            skipped.append(rel)
            continue
        size = os.path.getsize(os.path.join(root, rel))
        cands.append({'rel': rel, 'pe': pe, 'size': size})
    if not cands:
        return [], [], skipped
    ship = [c for c in cands if re.search(r'-win(64|32)-shipping\.exe$', c['rel'], re.I)]
    if not ship and any(r.split(os.sep)[0].lower() == 'engine' for r, d in entries if d):
        ship = [c for c in cands if UE_GAME_EXE.match(c['rel'])]
    if ship:
        main = max(ship, key=lambda c: c['size'])
        proj = main['rel'].split(os.sep)[0].lower()
        boot = [c for c in cands if os.sep not in c['rel'] and os.path.splitext(c['rel'])[0].lower() == proj]
        return [c['rel'] for c in boot] + [main['rel']], cands, skipped
    unity = [c for c in cands if os.path.isdir(os.path.join(root, os.path.splitext(c['rel'])[0] + '_Data'))]
    if unity:
        return [max(unity, key=lambda c: c['size'])['rel']], cands, skipped
    gui = [c for c in cands if c['pe'].gui] or cands
    best = max(gui, key=lambda c: (-c['rel'].count(os.sep), c['size']))
    return [best['rel']], cands, skipped


def scan_dir(root, name=None):
    t0 = time.time()
    root = os.path.realpath(root)
    entries = list(walk(root))
    main, cands, skipped = pick_exes(root, entries)
    main_pe = [PE(os.path.join(root, r)) for r in main]
    real = main_pe[-1] if main_pe else None
    main_dir = os.path.dirname(main[-1]) if main else ''

    mods = list(main_pe)
    for extra in ('UnityPlayer.dll', 'GameAssembly.dll', 'engine.dll', 'shaderapidx9.dll'):
        p = os.path.join(root, main_dir, extra)
        if os.path.exists(p):
            mods.append(PE(p))
    imports = sorted({i for m in mods if m.ok for i in m.imports})
    dx_found = sorted({DX_DLLS[i] for i in imports if i in DX_DLLS}, key=lambda v: (not v[0].isdigit(), -int(v.split()[0]) if v[0].isdigit() else 0))
    agility = any(m.ok and any(e.startswith('D3D12SDK') for e in m.exports) for m in main_pe) or \
        os.path.exists(os.path.join(root, main_dir, 'D3D12', 'D3D12Core.dll'))

    engine = detect_engine(root, entries, main[-1] if main else None)
    if '12' in dx_found or agility:
        primary = '12'
    elif engine['name'].startswith('Unreal Engine 5') and '11' in dx_found:
        primary = '12' if agility else '11'
    else:
        primary = next((v for v in dx_found if v[0].isdigit()), None) or (dx_found[0] if dx_found else None)

    needs = []
    for i in imports:
        for rx, label in RUNTIME_DLLS:
            if rx.match(i) and label not in needs:
                needs.append(label)
    if real and real.ok and real.dotnet and '.NET Framework' not in needs:
        needs.append('.NET Framework')

    bundled, app_local = [], []
    for rel, isdir in entries:
        base = os.path.basename(rel)
        low = rel.lower()
        if not isdir and base.lower().endswith(('.exe', '.msi', '.cab')) and (in_skip_dir(rel) or SKIP_EXE.search(base)):
            for rx, label in REDIST_NAMES:
                if rx.search(low) and label not in bundled:
                    bundled.append(label)
        if not isdir and os.path.dirname(rel) == main_dir:
            for rx, label in RUNTIME_DLLS:
                if rx.match(base) and label not in app_local:
                    app_local.append(label)

    anti, drm = [], []
    for rel, isdir in entries:
        base = os.path.basename(rel)
        for label, rx, _, _ in ANTI_CHEAT:
            if rx.match(base) and not any(a['name'] == label for a in anti):
                anti.append({'name': label, 'evidence': rel})
        for label, why, rx, _, _ in DRM:
            if rx.match(base) and not any(d['name'] == label for d in drm):
                drm.append({'name': label, 'note': why, 'evidence': rel})
    if real and real.ok:
        secs = [s[0] for s in real.sections]
        for label, why, _, sec_names, _ in DRM:
            if any(s in secs for s in sec_names) and not any(d['name'] == label for d in drm):
                drm.append({'name': label, 'note': why, 'evidence': f'{main[-1]} section {[s.decode() for s in secs if s in sec_names][0]}'})
        if not any(d['name'] == 'Denuvo Anti-Tamper' for d in drm) and file_contains(os.path.join(root, main[-1]), [b'denuvo'])[0]:
            drm.append({'name': 'Denuvo Anti-Tamper', 'note': DRM[0][1], 'evidence': f'{main[-1]} mentions Denuvo'})
    if any(i == 'steam_api64.dll' or i == 'steam_api.dll' for i in imports) or any(
            os.path.basename(r).lower() in ('steam_api64.dll', 'steam_api.dll') for r, d in entries if not d):
        drm.append({'name': 'Steamworks', 'note': 'needs Steam running (it is, through Game Library)', 'evidence': 'steam_api DLL'})

    return {
        'scanner': SCANNER_VERSION,
        'scannedAt': time.strftime('%Y-%m-%d %H:%M'),
        'name': name,
        'root': root,
        'exes': list(dict.fromkeys(os.path.basename(r) for r in main)),
        'exePaths': main,
        'arch': real.arch if real and real.ok else None,
        'directx': {'primary': primary, 'found': dx_found, 'agilitySdk': agility},
        'engine': engine,
        'needs': needs,
        'bundledRedists': bundled,
        'appLocalRuntimes': app_local,
        'otherExes': [c['rel'] for c in cands if c['rel'] not in main][:12],
        'skippedExes': skipped[:20],
        'antiCheat': anti,
        'drm': drm,
        'files': sum(1 for _, d in entries if not d),
        'seconds': round(time.time() - t0, 2),
    }


def verdict(detected):
    ac = {label: (blocks, why) for label, _, blocks, why in ANTI_CHEAT}
    drm = {label: (blocks, why) for label, why, _, _, blocks in DRM}
    blocked, warnings = [], []
    for a in (detected or {}).get('antiCheat') or []:
        blocks, why = ac.get(a.get('name'), (False, 'Unknown anti-cheat; it may not run under Wine.'))
        (blocked if blocks else warnings).append({'name': a.get('name'), 'reason': why, 'evidence': a.get('evidence')})
    for d in (detected or {}).get('drm') or []:
        if d.get('name') in drm:
            blocks, why = drm[d['name']]
            if blocks:
                blocked.append({'name': d['name'], 'reason': f"{d['name']}: {why}.", 'evidence': d.get('evidence')})
            elif d['name'] != 'Steamworks':
                warnings.append({'name': d['name'], 'reason': f"{d['name']} {why}.", 'evidence': d.get('evidence')})
    return {'runs': not blocked, 'blocked': blocked, 'warnings': warnings}


def steam_game(appid):
    acf = os.path.join(STEAM, 'steamapps', f'appmanifest_{appid}.acf')
    s = open(acf, encoding='utf-8', errors='replace').read()
    get = lambda k: (re.search(rf'"{k}"\s+"([^"]*)"', s, re.I) or [None, None])[1]
    return get('name'), get('installdir')


def scan_steam(appid):
    name, installdir = steam_game(appid)
    if not installdir:
        raise SystemExit(f'gamescan: no installdir for {appid}')
    d = scan_dir(os.path.join(STEAM, 'steamapps', 'common', installdir), name)
    d['appid'], d['installdir'] = appid, installdir
    return d


EPIC_CFG = os.path.join(CFG['epic'], 'legendary')


def epic_game(app):
    with open(os.path.join(EPIC_CFG, 'installed.json'), encoding='utf-8') as f:
        inst = json.load(f).get(app)
    if not inst or not inst.get('install_path'):
        raise FileNotFoundError(app)
    return inst.get('title') or app, inst['install_path']


def scan_epic(app):
    name, path = epic_game(app)
    d = scan_dir(path, name)
    d['appid'], d['installdir'], d['installPath'] = f'epic-{app}', os.path.basename(path.rstrip('/')), path
    return d


def scan_game(gid):
    return scan_epic(gid[5:]) if gid.startswith('epic-') else scan_steam(gid)


def main(argv):
    if len(argv) >= 3 and argv[1] == 'scan':
        print(json.dumps(scan_game(argv[2]), indent=1))
        return 0
    if len(argv) >= 3 and argv[1] == 'scan-dir':
        print(json.dumps(scan_dir(argv[2], argv[3] if len(argv) > 3 else None), indent=1))
        return 0
    print(USAGE)
    return 2


if __name__ == '__main__':
    sys.exit(main(sys.argv))
