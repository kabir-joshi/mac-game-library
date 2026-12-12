#!/usr/bin/python3 -I
USAGE = """\
perfrec.py record APPID INSTALLDIR      sample a running game until it exits, then finalize
perfrec.py finalize SESSIONDIR          (re)build frames.csv + summary.json from Metal's trace
perfrec.py resummarize SESSIONDIR|APPID recompute summary.json from the saved frames.csv + samples.csv
perfrec.py list APPID                   JSON list of sessions, newest first
perfrec.py show SESSIONDIR              JSON with meta, summary and the per-second series
perfrec.py status                       JSON: is a recording running, and where
"""
import csv
import datetime as dt
import glob
import importlib.util
import json
import math
import re
import os
import shutil
import signal
import subprocess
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
    sys.exit(f'perfrec: {e}')
PERF = CFG['perf']
ACTIVE = os.path.join(PERF, '.recording.json')
MPT = '/usr/bin/metalperftrace'
THERMAL_NAMES = ['Nominal', 'Moderate', 'Heavy', 'Trapping', 'Sleeping']
VERSION = 1
SUMMARY_VERSION = 2
ON_SCREEN_SHARE = 0.95


def now_local():
    return dt.datetime.now().astimezone()


def iso(t):
    return t.isoformat(timespec='seconds')


def run(args, timeout=30):
    try:
        return subprocess.run(args, capture_output=True, text=True, timeout=timeout)
    except Exception as e:
        return subprocess.CompletedProcess(args, 1, '', str(e))


def write_json(path, data):
    tmp = path + '.tmp'
    with open(tmp, 'w') as f:
        json.dump(data, f, indent=1)
    os.replace(tmp, path)


def read_json(path, default=None):
    try:
        with open(path) as f:
            return json.load(f)
    except Exception:
        return default


def cputime_seconds(s):
    days = 0
    if '-' in s:
        d, s = s.split('-', 1)
        days = int(d)
    parts = [float(p) for p in s.split(':')]
    secs = 0.0
    for p in parts:
        secs = secs * 60 + p
    return days * 86400 + secs


WIN_CMD = re.compile(r'[A-Za-z]:[\\/]')


def game_processes(installdir):
    out = run(['/bin/ps', '-axww', '-o', 'pid=,cputime=,command=']).stdout
    if ':\\' in installdir:
        frag = installdir.lower()
        hit = lambda cmd: frag in cmd.lower().replace('/', '\\')
    else:
        needles = (f'steamapps\\common\\{installdir}\\', f'steamapps/common/{installdir}/')
        hit = lambda cmd: any(n in cmd for n in needles)
    procs, me = {}, str(os.getpid())
    for line in out.splitlines():
        parts = line.split(None, 2)
        if len(parts) == 3 and parts[0] != me and WIN_CMD.match(parts[2]) and hit(parts[2]):
            try:
                procs[int(parts[0])] = cputime_seconds(parts[1])
            except ValueError:
                pass
    return procs


def gpu_util():
    out = run(['/usr/sbin/ioreg', '-r', '-d', '1', '-w', '0', '-c', 'IOAccelerator']).stdout
    key = '"Device Utilization %"='
    i = out.find(key)
    if i < 0:
        return None
    j = i + len(key)
    k = j
    while k < len(out) and out[k].isdigit():
        k += 1
    return int(out[j:k]) if k > j else None


def thermal_level():
    out = run(['/usr/bin/notifyutil', '-g', 'com.apple.system.thermalpressurelevel']).stdout.split()
    try:
        return int(out[-1])
    except (IndexError, ValueError):
        return None


def cmd_record(appid, installdir):
    os.makedirs(os.path.join(PERF, appid), exist_ok=True)
    active = read_json(ACTIVE)
    if active:
        try:
            os.kill(active['pid'], 0)
            print(f"already recording (pid {active['pid']})", file=sys.stderr)
            return 1
        except (OSError, KeyError, TypeError):
            pass
    start = now_local()
    sdir = os.path.join(PERF, appid, start.strftime('%Y%m%d-%H%M%S'))
    os.makedirs(sdir)
    env = {v: run(['/bin/launchctl', 'getenv', v]).stdout.strip()
           for v in ('D3DM_MAX_FPS', 'D3DM_SUPPORT_DXR', 'D3DM_MTL4', 'D3DM_ENABLE_METALFX')}
    meta = {'version': VERSION, 'appid': appid, 'installdir': installdir, 'start': iso(start),
            'startEpoch': start.timestamp(), 'end': None, 'env': env, 'pids': [], 'status': 'recording'}
    write_json(os.path.join(sdir, 'meta.json'), meta)
    write_json(ACTIVE, {'pid': os.getpid(), 'appid': appid, 'session': sdir, 'start': iso(start)})

    stop = {'flag': False}
    signal.signal(signal.SIGTERM, lambda *_: stop.update(flag=True))
    signal.signal(signal.SIGINT, lambda *_: stop.update(flag=True))

    seen, last_cpu = set(), {}
    gone_for, t_last = 0, time.time()
    f = open(os.path.join(sdir, 'samples.csv'), 'w', newline='')
    w = csv.writer(f)
    w.writerow(['t', 'cpu', 'gpu', 'thermal', 'procs'])
    try:
        while not stop['flag']:
            time.sleep(max(0.0, 1.0 - (time.time() - t_last)))
            t = time.time()
            procs = game_processes(installdir)
            seen |= procs.keys()
            cpu = sum(max(0.0, c - last_cpu[p]) for p, c in procs.items() if p in last_cpu)
            cpu_pct = round(100.0 * cpu / max(0.001, t - t_last), 1) if last_cpu else ''
            last_cpu, t_last = procs, t
            th = thermal_level()
            w.writerow([round(t - start.timestamp(), 2), cpu_pct, gpu_util() if procs else '',
                        '' if th is None else th, len(procs)])
            f.flush()
            if procs:
                gone_for = 0
            else:
                gone_for += 1
                if (seen and gone_for >= 8) or (not seen and gone_for >= 180):
                    break
    finally:
        f.close()
        end = now_local()
        meta.update(end=iso(end), endEpoch=end.timestamp(), pids=sorted(seen),
                    status='finalizing' if seen else 'no-game')
        write_json(os.path.join(sdir, 'meta.json'), meta)
        try:
            os.remove(ACTIVE)
        except OSError:
            pass
    if seen:
        return cmd_finalize(sdir)
    return 1


def _stats(d, key):
    s = (d or {}).get(key) or {}
    return s if s.get('Count') else None


def _epoch(isodate):
    return dt.datetime.fromisoformat(isodate.replace('Z', '+00:00')).timestamp()


def estimate_p99(entries):
    rows = [e for e in entries if e['n'] > 0 and e['avg'] > 0]
    if not rows:
        return None
    total = sum(e['n'] for e in rows)

    def frac_above(x):
        s = 0.0
        for e in rows:
            if x >= e['max']:
                continue
            if x < e['min']:
                s += e['n']
                continue
            sd = max(e['sd'], 1e-6)
            s += e['n'] * 0.5 * math.erfc((x - e['avg']) / (sd * math.sqrt(2)))
        return s / total

    lo, hi = 0.0, max(e['max'] for e in rows)
    for _ in range(60):
        mid = (lo + hi) / 2
        if frac_above(mid) > 0.01:
            lo = mid
        else:
            hi = mid
    return hi


def cmd_finalize(sdir):
    meta = read_json(os.path.join(sdir, 'meta.json'))
    if not meta or not meta.get('end'):
        print('session not finished', file=sys.stderr)
        return 1
    pids = set(meta.get('pids', []))
    tdir = os.path.join(sdir, 'trace')
    shutil.rmtree(tdir, ignore_errors=True)
    s = dt.datetime.fromtimestamp(meta['startEpoch'] - 5)
    e = dt.datetime.fromtimestamp(min(time.time(), meta['endEpoch'] + 2))
    r = run([MPT, 'collect', '--start', s.strftime('%Y-%m-%dT%H:%M:%S'),
             '--end', e.strftime('%Y-%m-%dT%H:%M:%S'), '--prefix', 'session', tdir], timeout=300)
    traces = sorted(glob.glob(os.path.join(tdir, '*.atrc')))
    layers = []
    for tr in traces:
        o = run([MPT, 'overview', '--json-include-timeline', tr], timeout=600)
        try:
            doc = json.loads(o.stdout)
        except ValueError:
            continue
        for proc in doc if isinstance(doc, list) else [doc]:
            if not isinstance(proc, dict) or proc.get('PID') not in pids:
                continue
            for layer in proc.get('Layers', []):
                layers.append((proc.get('PID'), layer))
    shutil.rmtree(tdir, ignore_errors=True)

    series = []
    for pid, layer in layers:
        for ent in layer.get('Stats Timeline', []):
            dur = ent.get('Total Duration (sec)') or 0
            pres = (ent.get('Presented Frame Stats') or {})
            skip = (ent.get('Skipped Frame Stats') or {})
            n_pres = pres.get('Frame Count') or 0
            n_skip = skip.get('Frame Count') or 0
            if dur < 0.5 or n_pres + n_skip == 0:
                continue
            fog = _stats(ent, 'Frame-On-Glass Interval Stats')
            gpu = _stats(pres, 'On-GPU Walltime Stats')
            series.append({
                't': round(_epoch(ent['Start Date']) - meta['startEpoch'], 2), 'dur': dur, 'pid': pid,
                'frames': n_pres, 'rendered': n_pres + n_skip,
                'fps': 1000.0 / fog['Average (ms)'] if fog and fog['Average (ms)'] > 0 else 0.0,
                'rendered_fps': (n_pres + n_skip) / dur,
                'ft_avg': fog['Average (ms)'] if fog else None, 'ft_min': fog['Min (ms)'] if fog else None,
                'ft_max': fog['Max (ms)'] if fog else None, 'ft_sd': fog['StdDev (ms)'] if fog else None,
                'ft_n': fog['Count'] if fog else 0,
                'gpu_ms': gpu['Average (ms)'] if gpu else None,
            })
    series.sort(key=lambda x: x['t'])
    with open(os.path.join(sdir, 'frames.csv'), 'w', newline='') as f:
        w = csv.writer(f)
        cols = ['t', 'dur', 'pid', 'frames', 'rendered', 'fps', 'rendered_fps', 'ft_avg', 'ft_min', 'ft_max', 'ft_sd', 'ft_n', 'gpu_ms']
        w.writerow(cols)
        for x in series:
            w.writerow(['' if x[c] is None else (round(x[c], 3) if isinstance(x[c], float) else x[c]) for c in cols])

    samples = read_samples(sdir)
    summary = summarize(series, samples, meta)
    summary['collect'] = (r.stdout + r.stderr).strip()[-300:] if not series else 'ok'
    write_json(os.path.join(sdir, 'summary.json'), summary)
    meta['status'] = 'done' if series else 'no-frames'
    write_json(os.path.join(sdir, 'meta.json'), meta)
    print(json.dumps(summary))
    return 0


def load_series(sdir):
    series = []
    try:
        with open(os.path.join(sdir, 'frames.csv'), newline='') as f:
            for r in csv.DictReader(f):
                x = {k: (float(v) if v not in ('', None) else None) for k, v in r.items()}
                for k in ('frames', 'rendered', 'ft_n', 'pid'):
                    x[k] = int(x[k] or 0)
                series.append(x)
    except OSError:
        pass
    return series


def screen_class(x):
    if not x['frames']:
        return 'off'
    if x['ft_n'] and x['frames'] >= ON_SCREEN_SHARE * x['rendered']:
        return 'on'
    return 'transition'


def pooled_sd(rows):
    n = sum(r['n'] for r in rows)
    if not n:
        return None
    mu = sum(r['n'] * r['avg'] for r in rows) / n
    return math.sqrt(sum(r['n'] * (r['sd'] ** 2 + (r['avg'] - mu) ** 2) for r in rows) / n)


def read_samples(sdir):
    rows = []
    try:
        with open(os.path.join(sdir, 'samples.csv'), newline='') as f:
            for r in csv.DictReader(f):
                rows.append({k: (float(v) if v not in ('', None) else None) for k, v in r.items()})
    except OSError:
        pass
    return rows


def summarize(series, samples, meta):
    for x in series:
        x['screen'] = screen_class(x)
    on = [x for x in series if x['screen'] == 'on']
    frames = sum(x['ft_n'] for x in on)
    glass_ms = sum(x['ft_avg'] * x['ft_n'] for x in on)
    ft = [{'n': x['ft_n'], 'avg': x['ft_avg'] or 0, 'sd': x['ft_sd'] or 0,
           'min': x['ft_min'] or 0, 'max': x['ft_max'] or 0} for x in on]
    p99 = estimate_p99(ft)
    sd = pooled_sd(ft)

    spans = [(x['t'], x['t'] + x['dur'], x['screen']) for x in series]

    def cls(t):
        mid = t - 0.5
        for a, b, c in spans:
            if a <= mid < b:
                return c
        return 'loading'

    for smp in samples:
        smp['screen'] = cls(smp['t']) if smp.get('procs') else None

    def avg(key, screen):
        v = [s[key] for s in samples if s.get(key) is not None and s.get('screen') == screen]
        return round(sum(v) / len(v), 1) if v else None

    def secs(screen):
        return round(sum(x['dur'] for x in series if x['screen'] == screen))

    off = [x for x in series if x['screen'] == 'off']
    off_dur = sum(x['dur'] for x in off)
    th = [int(s['thermal']) for s in samples if s.get('thermal') is not None]
    return {
        'summaryVersion': SUMMARY_VERSION,
        'duration': round(meta['endEpoch'] - meta['startEpoch']),
        'onScreenRule': f'a second counts as on screen when at least {int(ON_SCREEN_SHARE * 100)}% of the frames '
                        'rendered in it were shown; partly shown seconds are left out of both groups',
        'onScreenSeconds': secs('on'),
        'frames': frames,
        'avgFps': round(1000.0 * frames / glass_ms, 1) if glass_ms else None,
        'onePercentLowFps': round(1000.0 / p99, 1) if p99 else None,
        'p99FrameTimeMs': round(p99, 2) if p99 else None,
        'avgFrameTimeMs': round(glass_ms / frames, 2) if frames else None,
        'frameTimeStdDevMs': round(sd, 2) if sd is not None else None,
        'avgCpu': avg('cpu', 'on'), 'avgGpu': avg('gpu', 'on'),
        'offScreenSeconds': round(off_dur),
        'offScreen': {
            'seconds': round(off_dur),
            'renderedFps': round(sum(x['rendered'] for x in off) / off_dur, 1) if off_dur else None,
            'avgCpu': avg('cpu', 'off'), 'avgGpu': avg('gpu', 'off'),
        },
        'transitionSeconds': secs('transition'),
        'loadingSeconds': sum(1 for s in samples if s.get('screen') == 'loading'),
        'lowsMethod': 'estimated from per-second on-glass frame-interval stats (mean, stddev, min, max) of every frame shown in on-screen seconds',
        'maxThermal': max(th) if th else None,
        'maxThermalName': THERMAL_NAMES[max(th)] if th and max(th) < len(THERMAL_NAMES) else None,
        'secondsAboveNominal': sum(1 for x in th if x > 0),
        'fpsCap': meta.get('env', {}).get('D3DM_MAX_FPS') or None,
    }


def cmd_resummarize(target):
    if os.path.isfile(os.path.join(target, 'meta.json')):
        dirs = [target]
    else:
        dirs = sorted(glob.glob(os.path.join(PERF, target, '*')))
    done = 0
    for sdir in dirs:
        meta = read_json(os.path.join(sdir, 'meta.json'))
        series = load_series(sdir)
        if not meta or not meta.get('endEpoch') or not series:
            print(f'skip {os.path.basename(sdir)} (unfinished or no frame data)')
            continue
        spath = os.path.join(sdir, 'summary.json')
        old = read_json(spath, {}) or {}
        if os.path.exists(spath):
            bdir = os.path.join(CFG['backup'], 'perf', meta['appid'])
            os.makedirs(bdir, exist_ok=True)
            shutil.copy2(spath, os.path.join(bdir, f'{os.path.basename(sdir)}.summary.json.{time.strftime("%Y%m%d-%H%M%S")}'))
        new = summarize(series, read_samples(sdir), meta)
        new['collect'] = old.get('collect', 'ok')
        write_json(spath, new)
        done += 1
        print(json.dumps({'session': os.path.basename(sdir), 'before': {k: old.get(k) for k in (
            'avgFps', 'onePercentLowFps', 'p99FrameTimeMs', 'avgCpu', 'avgGpu', 'onScreenSeconds', 'offScreenSeconds')},
            'after': new}))
    return 0 if done else 1


def cmd_list(appid):
    out = []
    for sdir in sorted(glob.glob(os.path.join(PERF, appid, '*')), reverse=True):
        meta = read_json(os.path.join(sdir, 'meta.json'))
        if not meta:
            continue
        out.append({'dir': sdir, 'meta': meta, 'summary': read_json(os.path.join(sdir, 'summary.json'))})
    print(json.dumps(out))
    return 0


def cmd_show(sdir):
    series = load_series(sdir)
    for x in series:
        x['screen'] = screen_class(x)
    print(json.dumps({'dir': sdir, 'meta': read_json(os.path.join(sdir, 'meta.json')),
                      'summary': read_json(os.path.join(sdir, 'summary.json')),
                      'frames': series, 'samples': read_samples(sdir)}))
    return 0


def cmd_status():
    a = read_json(ACTIVE)
    if a:
        try:
            os.kill(a['pid'], 0)
        except (OSError, KeyError, TypeError):
            a = None
    print(json.dumps({'recording': bool(a), **(a or {})}))
    return 0


def main(argv):
    if len(argv) < 2:
        print(USAGE)
        return 2
    cmd, args = argv[1], argv[2:]
    if cmd == 'record' and len(args) == 2:
        return cmd_record(*args)
    if cmd == 'finalize' and len(args) == 1:
        return cmd_finalize(args[0])
    if cmd == 'resummarize' and len(args) == 1:
        return cmd_resummarize(args[0])
    if cmd == 'list' and len(args) == 1:
        return cmd_list(args[0])
    if cmd == 'show' and len(args) == 1:
        return cmd_show(args[0])
    if cmd == 'status':
        return cmd_status()
    print(USAGE)
    return 2


if __name__ == '__main__':
    sys.exit(main(sys.argv))
