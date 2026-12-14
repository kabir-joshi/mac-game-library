import os
import subprocess


def wine_dir(wrapper):
    return os.path.join(wrapper, 'Contents', 'SharedSupport', 'wine') + os.sep


def in_wine(pids, wrapper):
    pids = sorted({int(p) for p in pids})
    if not pids or not wrapper:
        return set()
    r = subprocess.run(['/usr/sbin/lsof', '-a', '-p', ','.join(map(str, pids)), '-d', 'txt', '-Fpn'],
                       capture_output=True, text=True)
    return parse_lsof(r.stdout, wine_dir(wrapper))


def parse_lsof(text, prefix):
    found, pid = set(), None
    for line in text.splitlines():
        if line.startswith('p') and line[1:].isdigit():
            pid = int(line[1:])
        elif line.startswith('n') and pid is not None and line[1:].startswith(prefix):
            found.add(pid)
    return found


def wrapper_running(wrapper):
    if not wrapper:
        return False
    return subprocess.run(['/usr/bin/pgrep', '-f', wrapper + '/Contents/'],
                          stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL).returncode == 0
