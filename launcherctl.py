#!/usr/bin/python3 -I
USAGE = """\
launcherctl.py create ID [--folder DIR]   make a one-click launcher app for a game (default folder: Desktop); prints its path as JSON
"""
import importlib.util
import json
import os
import plistlib
import re
import shutil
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
    sys.exit(f'launcherctl: {e}')
LIB = CFG['library']
TEMPLATE = 'Play Launcher.app'


def die(msg, code=1):
    print(f'launcherctl: {msg}', file=sys.stderr)
    sys.exit(code)


def app_path():
    if HERE.endswith('.app/Contents/Resources/scripts'):
        return HERE[:-len('/Resources/scripts')].rsplit('/Contents', 1)[0]
    return os.path.join(os.path.expanduser(LIB['folder']), LIB['name'] + '.app')


def template_path():
    return os.path.join(app_path(), 'Contents', 'Helpers', TEMPLATE)


def file_name(name):
    clean = re.sub(r'[/:\x00-\x1f]', '-', name).strip().strip('.') or 'Game'
    return clean + '.app'


def cmd_create(gid, folder):
    if not GAMECFG.GAME_ID.fullmatch(gid):
        die('ID must be a Steam appid or epic-<AppName>', 2)
    tpl = template_path()
    if not os.path.isdir(tpl):
        die(f"the launcher template isn't inside {LIB['name']} ({tpl}); update or rebuild the app")
    name = GAMECFG.game_name(gid) or gid
    folder = os.path.abspath(os.path.expanduser(folder))
    if not os.path.isdir(folder):
        die(f'{folder} is not a folder', 2)
    dest = os.path.join(folder, file_name(name))
    bid = f"{LIB['bundleID']}.launcher.{gid}"
    if os.path.exists(dest):
        try:
            with open(os.path.join(dest, 'Contents', 'Info.plist'), 'rb') as f:
                current = plistlib.load(f).get('CFBundleIdentifier')
        except (OSError, plistlib.InvalidFileException):
            current = None
        if current != bid:
            die(f'{dest} already exists and is not a launcher for this game; move or rename it first')
    tmp = dest + '.partial'
    shutil.rmtree(tmp, ignore_errors=True)
    shutil.copytree(tpl, tmp, symlinks=True)
    plist_path = os.path.join(tmp, 'Contents', 'Info.plist')
    with open(plist_path, 'rb') as f:
        info = plistlib.load(f)
    info.update({'CFBundleName': name, 'CFBundleDisplayName': name, 'CFBundleIdentifier': bid, 'GameAppID': gid,
                 'GameLibraryScripts': HERE})
    with open(plist_path, 'wb') as f:
        plistlib.dump(info, f)
    r = subprocess.run(['/usr/bin/codesign', '--force', '-s', '-', tmp], capture_output=True, text=True)
    if r.returncode != 0:
        shutil.rmtree(tmp, ignore_errors=True)
        die(f'signing the launcher failed: {r.stderr.strip()[:200]}')
    shutil.rmtree(dest, ignore_errors=True)
    os.replace(tmp, dest)
    os.utime(dest)
    print(json.dumps({'path': dest, 'name': name}))


def main(argv):
    if len(argv) >= 3 and argv[1] == 'create':
        folder = argv[argv.index('--folder') + 1] if '--folder' in argv[3:-1] else os.path.join('~', 'Desktop')
        cmd_create(argv[2], folder)
        return 0
    print(USAGE, file=sys.stderr)
    return 2


if __name__ == '__main__':
    sys.exit(main(sys.argv))
