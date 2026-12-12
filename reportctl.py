#!/usr/bin/python3 -I
USAGE = """\
reportctl.py make [--game ID] [--app-version V]   write a problem report with personal details removed; prints its path
"""
import glob
import importlib.util
import json
import os
import platform
import re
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
    CFG = None
    CFG_ERROR = str(e)
SECRET_LINE = re.compile(r'(?i)(token|authorization|password|passwd|secret|cookie|session[_-]?id|auth[_-]?code|refresh_)')


def run(args):
    try:
        return subprocess.run(args, capture_output=True, text=True, timeout=20).stdout.strip()
    except Exception:
        return ''


def tail(path, n):
    try:
        with open(path, 'rb') as f:
            data = f.read()[-400000:]
        return '\n'.join(data.decode('utf-8', 'replace').splitlines()[-n:])
    except OSError:
        return '(none)'


def personal_terms():
    home = os.path.expanduser('~')
    terms = [(home, '~'), ('/Users/' + os.path.basename(home), os.path.join('/Users', 'user'))]
    user = os.path.basename(home)
    full = run(['/usr/bin/id', '-F'])
    host = run(['/usr/sbin/scutil', '--get', 'ComputerName'])
    local = run(['/usr/sbin/scutil', '--get', 'LocalHostName'])
    for t, r in ((full, '[name]'), (host, '[mac]'), (local, '[mac]'), (platform.node(), '[mac]'), (user, 'user')):
        if t and len(t) >= 3:
            terms.append((t, r))
            for part in t.split():
                if len(part) >= 4:
                    terms.append((part, r))
    if CFG:
        lib = os.path.join(CFG['epic'], 'library.json')
        try:
            acct = json.load(open(lib, encoding='utf-8')).get('account')
            if acct:
                terms.append((acct, '[epic account]'))
        except (OSError, ValueError):
            pass
        steam = CFG['steamDir']
        for f in glob.glob(os.path.join(steam, 'config', 'loginusers.vdf')) if steam else []:
            try:
                text = open(f, encoding='utf-8', errors='replace').read()
                for k in ('AccountName', 'PersonaName'):
                    for m in re.finditer(rf'"{k}"\s+"([^"]+)"', text):
                        terms.append((m.group(1), '[steam account]'))
            except OSError:
                pass
    terms.sort(key=lambda t: -len(t[0]))
    return terms


def scrub(text, terms):
    lines = [ln for ln in text.splitlines() if not SECRET_LINE.search(ln)]
    text = '\n'.join(lines)
    for t, r in terms:
        text = re.sub(re.escape(t), r, text, flags=re.I)
    text = re.sub(r'[\w.+-]+@[\w-]+\.[\w.-]+', '[email]', text)
    text = re.sub(r'7656119\d{10}', '[steamid]', text)
    text = re.sub(r'(userdata[/\\])\d+', r'\1[id]', text)
    text = re.sub(r'\b(?:\d{1,3}\.){3}\d{1,3}\b', '[ip]', text)
    return text


def make(game, app_version):
    out = []
    out.append(f"# {CFG['library']['name'] if CFG else 'Game Library'} problem report")
    out.append(f"Made {time.strftime('%Y-%m-%d %H:%M %Z')}")
    out.append('')
    out.append('## System')
    out.append(f"- App version: {app_version or 'unknown'}")
    out.append(f"- macOS {platform.mac_ver()[0]} ({platform.machine()})")
    out.append(f"- Chip: {run(['/usr/sbin/sysctl', '-n', 'machdep.cpu.brand_string'])}")
    mem = run(['/usr/sbin/sysctl', '-n', 'hw.memsize'])
    out.append(f"- Memory: {int(mem) // 1073741824} GB" if mem.isdigit() else '- Memory: ?')
    if not CFG:
        out.append(f'- Config error: {CFG_ERROR}')
        return '\n'.join(out)
    w = CFG['wrapper']
    if w:
        plist = os.path.join(w, 'Contents', 'Info.plist')
        out.append(f"- Wrapper: {os.path.basename(w)} {run(['/usr/bin/plutil', '-extract', 'CFBundleShortVersionString', 'raw', '-o', '-', plist])}")
        out.append(f"- D3DMetal: {run(['/usr/bin/plutil', '-extract', 'D3DMETAL', 'raw', '-o', '-', plist]) or '?'}")
        eng = glob.glob(os.path.join(w, 'Contents', 'SharedSupport', 'wine', 'bin', 'wine*'))
        out.append(f"- Wine files: {'yes' if eng else 'missing'}")
    out.append(f"- Config problems: {'; '.join(CFG['problems']) or 'none'}")
    status = run(['/usr/bin/python3', '-I', os.path.join(HERE, 'profilectl.py'), 'status'])
    try:
        verdicts = json.loads(status)
    except ValueError:
        verdicts = {}
    out.append('')
    out.append('## Games with profiles')
    for gid, v in sorted(verdicts.items()):
        out.append(f"- {gid} {GAMECFG.game_name(gid) or ''}: {'blocked' if v.get('blocked') else 'ok'}")
    if game:
        prof = os.path.join(CFG['profiles'], f'{game}.json')
        try:
            p = json.load(open(prof, encoding='utf-8'))
            out.append('')
            out.append(f'## Settings for {game}')
            out.append('```')
            out.append(json.dumps(p.get('settings', {}), indent=1))
            det = p.get('detected') or {}
            out.append(json.dumps({k: det.get(k) for k in ('engine', 'directx', 'arch', 'antiCheat', 'drm')}, indent=1)[:3000])
            out.append('```')
        except (OSError, ValueError):
            pass
        sess = sorted(glob.glob(os.path.join(CFG['perf'], 'sessions', game, '2*.json')))[-3:]
        if sess:
            out.append('')
            out.append('## Last sessions')
            for s in sess:
                try:
                    d = json.load(open(s, encoding='utf-8'))
                    out.append(f"- {d.get('start')}: {d.get('seconds', 0) // 60} min, fps avg {d['fps'].get('avg')}, "
                               f"5% low {d['fps'].get('p5')}, chip max {d['chip'].get('max')} °C, "
                               f"thermal worst {d['thermal'].get('worst')}")
                except (OSError, ValueError, KeyError):
                    pass
    for name, n in (('launcher.log', 150), ('setup.log', 40), ('perfrec.log', 30)):
        out.append('')
        out.append(f'## {name} (last {n} lines)')
        out.append('```')
        out.append(tail(os.path.join(CFG['logs'], name), n))
        out.append('```')
    return '\n'.join(out)


def main(argv):
    if len(argv) < 2 or argv[1] != 'make':
        print(USAGE, file=sys.stderr)
        sys.exit(2)
    game = argv[argv.index('--game') + 1] if '--game' in argv[2:-1] else ''
    if game and not GAMECFG.GAME_ID.fullmatch(game):
        game = ''
    ver = argv[argv.index('--app-version') + 1] if '--app-version' in argv[2:-1] else ''
    text = scrub(make(game, ver), personal_terms())
    logs = CFG['logs'] if CFG else os.path.expanduser('~')
    os.makedirs(logs, exist_ok=True)
    path = os.path.join(logs, f"report-{time.strftime('%Y%m%d-%H%M%S')}.txt")
    with open(path, 'w', encoding='utf-8') as f:
        f.write(text + '\n')
    print(path)


if __name__ == '__main__':
    main(sys.argv)
