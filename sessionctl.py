#!/usr/bin/python3 -I
USAGE = """\
sessionctl.py list APPID        JSON: play sessions (newest first), thermal guard and auto-tune state
sessionctl.py plan APPID        JSON: the frame rate cap the next launch uses, and why
sessionctl.py delete APPID ID   delete one session record
"""
import glob
import importlib.util
import json
import os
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
    sys.exit(f'sessionctl: {e}')
SMART = CFG['smart']
SESSIONS = os.path.join(CFG['perf'], 'sessions')


def die(msg, code=2):
    print(f'sessionctl: {msg}', file=sys.stderr)
    sys.exit(code)


def read_json(path, default=None):
    try:
        with open(path, encoding='utf-8') as f:
            return json.load(f)
    except (OSError, ValueError):
        return default


def write_json(path, data):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    tmp = path + '.tmp'
    with open(tmp, 'w', encoding='utf-8') as f:
        json.dump(data, f, indent=2)
        f.write('\n')
    os.replace(tmp, path)


def game_dir(appid):
    return os.path.join(SESSIONS, appid)


def sessions(appid):
    out = []
    for p in sorted(glob.glob(os.path.join(game_dir(appid), '*.json')), reverse=True):
        if os.path.basename(p) == 'tune.json':
            continue
        s = read_json(p)
        if isinstance(s, dict) and s.get('start'):
            s['id'] = os.path.basename(p)[:-5]
            out.append(s)
    return out


def qualifies(s):
    return s.get('seconds', 0) >= SMART['minSessionMinutes'] * 60 and (s.get('fps') or {}).get('samples', 0) >= 60


def hot(s):
    chip = s.get('chip') or {}
    th = s.get('thermal') or {}
    return chip.get('hotSeconds', 0) >= SMART['hotMinutes'] * 60 or th.get('seriousSeconds', 0) >= 60


def cool(s):
    chip = s.get('chip') or {}
    peak = chip.get('max')
    return peak is not None and peak < SMART['hotChipC'] - SMART['coolMarginC'] and not hot(s)


def refresh_rate():
    scr = GAMECFG.screen()
    return int(round(scr['hz'])) if scr and scr.get('hz') else 0


def steps(hz):
    all_steps = sorted(int(c) for c in SMART['capSteps'])
    if hz:
        even = [c for c in all_steps if c <= hz and hz % c == 0]
        if even:
            return even
    return all_steps


def user_limit(settings, ladder):
    cap = int(settings.get('fpsCap') or 0)
    return cap if cap > 0 else ladder[-1]


def guard_cap(settings, history, ladder):
    if not settings.get('thermalGuard', True):
        return None
    last = next((s for s in history if qualifies(s)), None)
    if not last:
        return None
    limit = user_limit(settings, ladder)
    applied = last.get('applied') or {}
    prev = int(applied.get('fpsCap') or 0) or limit
    hot_min = round((last.get('chip') or {}).get('hotSeconds', 0) / 60)
    if hot(last):
        avg = (last.get('fps') or {}).get('avg') or prev
        held = next((c for c in ladder if c >= avg), ladder[-1])
        base = min(prev, held)
        lower = [c for c in ladder if c < base]
        cap = lower[-1] if lower else ladder[0]
        if cap >= limit:
            return None
        return cap, f'last session ran hot ({hot_min} min at {SMART["hotChipC"]} °C or more), so the cap drops to {cap} fps'
    if applied.get('source') != 'guard':
        return None
    if cool(last):
        higher = [c for c in ladder if prev < c <= limit]
        if not higher or higher[0] >= limit:
            return None
        return higher[0], f'cooler last time, so the cap goes back up to {higher[0]} fps'
    return min(prev, limit), f'still warm last time, so the cap stays at {min(prev, limit)} fps'


def tune_state(appid, settings, history, ladder):
    path = os.path.join(game_dir(appid), 'tune.json')
    state = read_json(path, {}) or {}
    if not settings.get('autoTune'):
        return state, None
    limit = user_limit({'fpsCap': 0}, ladder)
    candidates = [c for c in ladder if c >= min(60, limit)]
    if len(candidates) < 2:
        candidates = ladder[-2:]
    if not state.get('active'):
        state = {'active': True, 'candidates': candidates, 'startedAfter': history[0]['id'] if history else '',
                 'results': {}}
        write_json(path, state)
    results = {}
    for s in history:
        if state.get('startedAfter') and s['id'] <= state['startedAfter']:
            break
        a = s.get('applied') or {}
        if a.get('source') == 'tune' and qualifies(s) and str(a.get('fpsCap')) not in results:
            results[str(a.get('fpsCap'))] = s
    state['results'] = {k: {'session': v['id'], 'avg': v['fps'].get('avg'), 'p5': v['fps'].get('p5'),
                            'hot': hot(v)} for k, v in results.items()}
    left = [c for c in state['candidates'] if str(c) not in results]
    if left:
        write_json(path, state)
        n = len(state['candidates']) - len(left) + 1
        return state, (left[0], f'auto-tune trial {n} of {len(state["candidates"])}: {left[0]} fps '
                                f'(play at least {SMART["minSessionMinutes"]} min)')
    share = SMART['tuneHoldShare']
    r = state['results']
    good = [c for c in state['candidates'] if not r[str(c)]['hot'] and (r[str(c)]['p5'] or 0) >= share * c]
    if not good:
        good = [c for c in state['candidates'] if (r[str(c)]['avg'] or 0) >= share * c] or [state['candidates'][0]]
    winner = max(good)
    state.update(active=False, winner=winner)
    write_json(path, state)
    return state, ('finish', winner)


def plan(appid, settings):
    history = sessions(appid)
    ladder = steps(refresh_rate())
    state, tune = tune_state(appid, settings, history, ladder)
    user = int(settings.get('fpsCap') or 0)
    if tune and tune[0] == 'finish':
        return {'fpsCap': tune[1], 'source': 'user', 'finishTune': tune[1],
                'reason': f'auto-tune finished: {tune[1]} fps held best, saved as this game\'s cap'}
    if tune:
        return {'fpsCap': tune[0], 'source': 'tune', 'reason': tune[1]}
    g = guard_cap(settings, history, ladder)
    if g:
        return {'fpsCap': g[0], 'source': 'guard', 'reason': 'thermal guard: ' + g[1]}
    return {'fpsCap': user, 'source': 'user', 'reason': ''}


def battery_rate(history):
    rates = []
    for x in history:
        b = x.get('battery') or {}
        secs = x.get('seconds', 0)
        if b.get('onBattery') and secs >= 600 and b.get('start') is not None and b.get('end') is not None \
                and b['start'] > b['end'] and (x.get('applied') or {}).get('onBattery', True):
            rates.append((b['start'] - b['end']) / (secs / 3600))
    if not rates:
        return None
    rates.sort()
    per_hour = rates[len(rates) // 2]
    return {'percentPerHour': round(per_hour, 1), 'hoursFromFull': round(100 / per_hour, 1) if per_hour > 0 else None,
            'sessions': len(rates)}


def mean(vals):
    vals = [v for v in vals if isinstance(v, (int, float))]
    return round(sum(vals) / len(vals), 1) if vals else None


def by_engine(history):
    groups = {}
    for x in history:
        if not qualifies(x):
            continue
        eng = (x.get('applied') or {}).get('engine') or 'unknown'
        groups.setdefault(eng, []).append(x)
    out = []
    for eng, xs in groups.items():
        out.append({'engine': eng, 'sessions': len(xs), 'last': xs[0]['start'],
                    'fps': mean([(x.get('fps') or {}).get('avg') for x in xs]),
                    'p5': mean([(x.get('fps') or {}).get('p5') for x in xs]),
                    'chipMax': mean([(x.get('chip') or {}).get('max') for x in xs]),
                    'hotShare': round(sum(1 for x in xs if hot(x)) / len(xs), 2),
                    'caps': sorted({(x.get('applied') or {}).get('fpsCap') or 0 for x in xs})})
    out.sort(key=lambda e: e['last'], reverse=True)
    return out


LAYER_NAMES = {'d3dmetal': 'D3DMetal', 'dxvk': 'DXVK', 'dxmt': 'DXMT'}


def settings_label(key):
    layer, dxr, fx, cap, batt = key
    return ' · '.join([LAYER_NAMES.get(layer, layer or 'unknown layer'),
                       'ray tracing on' if dxr else 'ray tracing off',
                       'MetalFX on' if fx else 'MetalFX off',
                       f'{cap} fps cap' if cap else 'no cap',
                       'on battery' if batt else 'plugged in'])


def by_settings(history):
    groups = {}
    for x in history:
        if not qualifies(x):
            continue
        a = x.get('applied') or {}
        key = (a.get('graphicsLayer') or '', bool(a.get('dxr')), bool(a.get('metalfx')),
               int(a.get('fpsCap') or 0), bool(a.get('onBattery')))
        groups.setdefault(key, []).append(x)
    out = []
    for key, xs in groups.items():
        out.append({'label': settings_label(key), 'sessions': len(xs), 'last': xs[0]['start'],
                    'fps': mean([(x.get('fps') or {}).get('avg') for x in xs]),
                    'p5': mean([(x.get('fps') or {}).get('p5') for x in xs]),
                    'minutes': round(sum(x.get('seconds', 0) for x in xs) / len(xs) / 60)})
    out.sort(key=lambda g: (g['fps'] or 0), reverse=True)
    best = out[0]['fps'] if out and out[0]['fps'] else None
    for g in out:
        g['vsBest'] = round((g['fps'] or 0) - best, 1) if best is not None else None
    return out


def summary(appid):
    history = sessions(appid)
    ladder = steps(refresh_rate())
    prof = read_json(os.path.join(CFG['profiles'], f'{appid}.json'), {}) or {}
    default = read_json(os.path.join(CFG['profiles'], 'default.json'), {}) or {}
    settings = {**default.get('defaults', {}), **prof.get('defaults', {}), **prof.get('settings', {})}
    tune = read_json(os.path.join(game_dir(appid), 'tune.json'), {}) or {}
    g = guard_cap(settings, history, ladder)
    return {'appid': appid, 'sessions': history, 'ladder': ladder,
            'thermalGuard': bool(settings.get('thermalGuard', True)),
            'guard': {'fpsCap': g[0], 'reason': g[1]} if g else None,
            'autoTune': bool(settings.get('autoTune')), 'tune': tune,
            'hotChipC': SMART['hotChipC'], 'minSessionMinutes': SMART['minSessionMinutes'],
            'battery': battery_rate(history), 'engines': by_engine(history), 'settings': by_settings(history),
            'batteryCap': int(settings.get('batteryCap') or 0),
            'batteryCapEnabled': bool((CFG.get('battery') or {}).get('capEnabled'))}


def main(argv):
    if len(argv) < 3:
        die(USAGE.strip())
    cmd, appid = argv[1], argv[2]
    if not GAMECFG.GAME_ID.fullmatch(appid):
        die('APPID must be a Steam appid or epic-<AppName>')
    if cmd == 'list':
        print(json.dumps(summary(appid)))
    elif cmd == 'plan':
        prof = read_json(os.path.join(CFG['profiles'], f'{appid}.json'), {}) or {}
        default = read_json(os.path.join(CFG['profiles'], 'default.json'), {}) or {}
        print(json.dumps(plan(appid, {**default.get('defaults', {}), **prof.get('defaults', {}),
                                      **prof.get('settings', {})})))
    elif cmd == 'delete' and len(argv) == 4:
        sid = os.path.basename(argv[3])
        path = os.path.join(game_dir(appid), sid + '.json')
        if sid == 'tune' or not os.path.isfile(path):
            die(f'no session {sid}')
        os.remove(path)
        print(json.dumps({'deleted': sid}))
    else:
        die(USAGE.strip())


if __name__ == '__main__':
    main(sys.argv)
