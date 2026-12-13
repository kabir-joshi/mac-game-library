#!/usr/bin/python3 -I
USAGE = """\
diskctl.py usage     JSON: how much disk space each game and each Game Library folder uses
"""
import concurrent.futures
import importlib.util
import json
import os
import re
import subprocess
import sys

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
    sys.exit(f'diskctl: {e}')


def du(path):
    if not os.path.isdir(path):
        return 0
    r = subprocess.run(['/usr/bin/du', '-sk', path], capture_output=True, text=True)
    first = r.stdout.split(None, 1)[0] if r.stdout else '0'
    return int(first) * 1024 if first.isdigit() else 0


def manifest_names(steam_dir):
    out = {}
    folder = os.path.join(steam_dir, 'steamapps')
    for name in os.listdir(folder) if os.path.isdir(folder) else []:
        if not (name.startswith('appmanifest_') and name.endswith('.acf')):
            continue
        try:
            text = open(os.path.join(folder, name), encoding='utf-8', errors='replace').read()
        except OSError:
            continue
        d = re.search(r'"installdir"\s+"(.*?)"', text)
        n = re.search(r'"name"\s+"(.*?)"', text)
        if d and n:
            out[d.group(1)] = n.group(1)
    return out


def game_folders():
    found = []
    common = os.path.join(CFG['steamDir'], 'steamapps', 'common')
    names = manifest_names(CFG['steamDir'])
    for d in sorted(os.listdir(common)) if os.path.isdir(common) else []:
        if os.path.isdir(os.path.join(common, d)):
            found.append((names.get(d, d), os.path.join(common, d), 'Steam'))
    epic = CFG['epicGames']
    for d in sorted(os.listdir(epic)) if os.path.isdir(epic) else []:
        if os.path.isdir(os.path.join(epic, d)):
            found.append((d, os.path.join(epic, d), 'Epic'))
    return found


def inside(path, root):
    return os.path.realpath(path).startswith(os.path.realpath(root) + os.sep)


def cmd_usage():
    games = game_folders()
    folders = [
        ('snapshots', 'Wine snapshots', CFG['snapshots'], 'Copy-on-write copies taken before changes. They share disk space with your live files, so deleting one frees only what changed. Delete old ones in Library → Snapshots.'),
        ('saves', 'Save backups', CFG['saves'], 'Copies of your game saves; unchanged files are shared between backups.'),
        ('perf', 'Performance recordings', CFG['perf'], 'Play sessions and recordings.'),
        ('cache', 'Cache', CFG['cache'], 'Downloaded lists; safe to delete, they are fetched again.'),
        ('downloads', 'Downloads', CFG['downloads'], 'Installers Game Library downloaded.'),
        ('engines', 'Wine engines', CFG['engines'], 'Engines kept for engine trials.'),
        ('epic', 'Epic Games data', CFG['epic'], 'Epic login helper data and play times.'),
        ('backup', 'Settings backups', CFG['backup'], 'Copies of files before they were changed.'),
        ('logs', 'Logs', CFG['logs'], 'Launcher log and run records.'),
    ]
    jobs = {}
    with concurrent.futures.ThreadPoolExecutor(max_workers=6) as pool:
        for i, (_, path, _) in enumerate(games):
            jobs[('game', i)] = pool.submit(du, path)
        for key, _, path, _ in folders:
            jobs[('folder', key)] = pool.submit(du, path)
        jobs['prefix'] = pool.submit(du, CFG['prefix'])
        jobs['wrapper'] = pool.submit(du, CFG['wrapper'])
    size = {k: v.result() for k, v in jobs.items()}
    items = []
    in_prefix = 0
    for i, (name, path, store) in enumerate(games):
        b = size[('game', i)]
        if inside(path, CFG['prefix']):
            in_prefix += b
        items.append({'id': f'game:{path}', 'group': 'Games', 'label': name, 'detail': store, 'path': path, 'bytes': b})
    prefix_other = max(size['prefix'] - in_prefix, 0)
    wrapper_other = max(size['wrapper'] - size['prefix'], 0)
    items.append({'id': 'prefix', 'group': 'Game Library', 'label': 'Windows (Wine prefix), without games',
                  'detail': 'Windows files, Steam and game settings.', 'path': CFG['prefix'], 'bytes': prefix_other})
    items.append({'id': 'wrapper', 'group': 'Game Library', 'label': 'Wine and D3DMetal',
                  'detail': 'The engine that runs Windows games.', 'path': CFG['wrapper'], 'bytes': wrapper_other})
    for key, label, path, detail in folders:
        items.append({'id': key, 'group': 'Game Library', 'label': label, 'detail': detail, 'path': path,
                      'bytes': size[('folder', key)], 'shared': key == 'snapshots'})
    total = sum(i['bytes'] for i in items if not i.get('shared'))
    st = os.statvfs(CFG['base'])
    print(json.dumps({'items': items, 'total': total, 'free': st.f_bavail * st.f_frsize,
                      'note': 'Snapshots are left out of the total and shown as an upper limit: they share disk space with your live files, and save backups share unchanged files too.'}))


def main(argv):
    if len(argv) == 2 and argv[1] == 'usage':
        cmd_usage()
        return 0
    print(USAGE, file=sys.stderr)
    return 2


if __name__ == '__main__':
    sys.exit(main(sys.argv))
