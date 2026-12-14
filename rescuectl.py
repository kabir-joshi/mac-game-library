#!/usr/bin/python3 -I
USAGE = """\
rescuectl.py watch ID FRAGMENT [--hang S] [--cpu S]   exit 0 fine or off, 10 hung, 11 game gone (steam.sh calls this)
rescuectl.py step ID [--try N]                        apply the next rescue step to the profile; exit 0 applied, 3 none left, 4 try limit
rescuectl.py kill FRAGMENT                            stop the game's processes
rescuectl.py info ID                                  JSON: whether rescue is on for this game and its limits
"""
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
SKIP = ('rescuectl', 'steam.sh', 'perfrec', 'python', 'PerfOverlay', 'zsh', 'grep')
CLOCK = re.compile(r'^(?:(\d+)-)?(?:(\d+):)?(\d+):(\d+(?:\.\d+)?)$')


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
    sys.exit(f'rescuectl: {e}')
RESCUE = CFG['rescue']


def ts():
    return time.strftime('%F %T')


def say(msg):
    print(f'{ts()} rescue: {msg}', flush=True)


def cpu_seconds(text):
    m = CLOCK.match(text.strip())
    if not m:
        return 0.0
    d, h, mi, s = m.groups()
    return int(d or 0) * 86400 + int(h or 0) * 3600 + int(mi) * 60 + float(s)


def norm(text):
    return text.replace('/', '\\').lower()


def game_procs(fragment):
    want = norm(fragment)
    out = subprocess.run(['/bin/ps', '-axww', '-o', 'pid=,time=,command='], capture_output=True, text=True).stdout
    found = []
    me = os.getpid()
    for line in out.splitlines():
        parts = line.strip().split(None, 2)
        if len(parts) < 3 or not parts[0].isdigit() or int(parts[0]) == me:
            continue
        cmd = parts[2]
        if any(w in cmd for w in SKIP) or want not in norm(cmd):
            continue
        found.append((int(parts[0]), cpu_seconds(parts[1])))
    ours = WINPROC.in_wine([p for p, _ in found], CFG['wrapper'])
    return [(p, c) for p, c in found if p in ours]


def profile_on(appid):
    PC = load_module('profilectl')
    _, _, settings, _, _ = PC.load(appid)
    return bool(settings.get('autoRescue', True))


def enabled(appid):
    if not RESCUE.get('enabled', True):
        return False
    try:
        return profile_on(appid)
    except SystemExit:
        return False


def cmd_info(appid):
    print(json.dumps({'enabled': enabled(appid), 'maxTries': RESCUE['maxTries'],
                      'hangSeconds': RESCUE['hangSeconds']}))


def flag(argv, name, default):
    if name in argv:
        return float(argv[argv.index(name) + 1])
    return float(default)


def cmd_watch(appid, fragment, argv):
    if not enabled(appid):
        return 0
    hang = flag(argv, '--hang', RESCUE['hangSeconds'])
    cpu_max = flag(argv, '--cpu', RESCUE['cpuSecondsMax'])
    healthy = float(RESCUE['healthyCpuSeconds'])
    limit = float(RESCUE['watchSeconds'])
    first = None
    base = 0.0
    samples = []
    missing = time.time()
    while True:
        now = time.time()
        procs = game_procs(fragment)
        if not procs:
            if first is not None or now - missing > 30:
                return 11
            time.sleep(2)
            continue
        total = sum(c for _, c in procs)
        if first is None:
            first, base = now, total
            say(f'watching the game for hangs (idle for {int(hang)} s counts as hung)')
        used = total - base
        samples.append((now, total))
        samples = [s for s in samples if now - s[0] <= hang + 10]
        if used >= healthy:
            say(f'the game is using the CPU ({used:.0f} s so far): healthy')
            return 0
        elapsed = now - first
        if elapsed >= hang:
            old = [s for s in samples if now - s[0] >= hang]
            ref = old[-1][1] if old else samples[0][1]
            if total - ref < cpu_max:
                say(f'no CPU use for {int(hang)} s ({total - ref:.1f} s of CPU): the game is hung')
                return 10
        if elapsed >= limit:
            say(f'still alive after {int(limit)} s, stopped watching')
            return 0
        time.sleep(3)


def cmd_kill(fragment):
    procs = game_procs(fragment)
    for pid, _ in procs:
        try:
            os.kill(pid, signal.SIGTERM)
        except OSError:
            pass
    deadline = time.time() + 8
    while time.time() < deadline and game_procs(fragment):
        time.sleep(1)
    for pid, _ in game_procs(fragment):
        try:
            os.kill(pid, signal.SIGKILL)
        except OSError:
            pass
    say(f'closed {len(procs)} game process(es)')
    return 0


def current(settings, key):
    v = settings.get(key)
    if isinstance(v, bool):
        return 'true' if v else 'false'
    return str(v)


def cmd_step(appid, argv):
    tries = int(flag(argv, '--try', 1))
    if tries > int(RESCUE['maxTries']):
        say(f"already tried {int(RESCUE['maxTries'])} times for this launch")
        return 4
    PC = load_module('profilectl')
    prof, path, settings, _, schema = PC.load(appid)
    for step in RESCUE['ladder']:
        want = step['set']
        change = {k: PC.validate(schema, k, v) for k, v in want.items() if current(settings, k) != v}
        if not change:
            continue
        PC.snapshot_before(prof, appid, schema, settings, change)
        prof.setdefault('settings', {}).update(change)
        prof.setdefault('notes', []).append(
            f"{time.strftime('%F')}: auto-rescue: the game hung with no CPU use, so it was closed and "
            f"started again with {step['label']}. Snapshots can undo this.")
        PC.write_json(path, prof)
        subprocess.run(['/usr/bin/python3', '-I', os.path.join(HERE, 'libraryctl.py'), 'count', appid, 'rescues'],
                       capture_output=True)
        say(f"changed this game's profile: {step['label']}; starting it again")
        return 0
    say('nothing left to try: every rescue setting is already in place')
    return 3


def main(argv):
    if len(argv) < 2 or argv[1] in ('help', '-h', '--help'):
        print(USAGE)
        return 0
    cmd = argv[1]
    if cmd == 'watch' and len(argv) >= 4:
        return cmd_watch(argv[2], argv[3], argv[4:])
    if cmd == 'step' and len(argv) >= 3:
        return cmd_step(argv[2], argv[3:])
    if cmd == 'kill' and len(argv) == 3:
        return cmd_kill(argv[2])
    if cmd == 'info' and len(argv) == 3:
        cmd_info(argv[2])
        return 0
    print(USAGE, file=sys.stderr)
    return 2


if __name__ == '__main__':
    sys.exit(main(sys.argv))
