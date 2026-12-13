#!/usr/bin/python3 -I
USAGE = """\
libraryctl.py compat ID [--refresh]   JSON: anti-cheat and community-profile info for a Steam appid or epic-<AppName>
libraryctl.py search TEXT            JSON: Steam store results, each with its anti-cheat verdict
libraryctl.py owned                  JSON: Steam games on your account that aren't installed here
libraryctl.py epic-verdicts          JSON: anti-cheat verdict for each game in your Epic library, by AppName
libraryctl.py community ID           JSON: the shared profile for a game, if the project has one
libraryctl.py use-community ID       save the shared profile as this game's profile (the old one is backed up)
libraryctl.py run ID SECONDS [--no-start]   record how long a launch ran (steam.sh calls this)
libraryctl.py last-run ID           JSON: the last recorded launch of a game
libraryctl.py stats ID              JSON: launches, quick closes, rescues and minutes played through Game Library
libraryctl.py stats-all             JSON: the same for every game that has a record
libraryctl.py count ID KEY          add one to a counter in the game's run record (rescues)
libraryctl.py explain ID            JSON: plain-words reasons the last launch of a game failed or closed fast
"""
import glob
import importlib.util
import json
import os
import re
import shutil
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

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
    sys.exit(f'libraryctl: {e}')
CACHE = CFG['cache']
COMPAT = CFG['compat']
STORE = CFG['steamStore']
PROJECT = CFG['project']
RUNS = CFG['runs']
HEADERS = {'User-Agent': f"{CFG['library']['name'].replace(' ', '')}/1"}


def die(msg, code=2):
    print(f'libraryctl: {msg}', file=sys.stderr)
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
        json.dump(data, f)
    os.replace(tmp, path)


def fetch(url, timeout=20):
    req = urllib.request.Request(url, headers=HEADERS)
    with urllib.request.urlopen(req, timeout=timeout) as r:
        return r.read()


def norm(s):
    return re.sub(r'[^a-z0-9]', '', (s or '').lower())


def cached(name, url, hours, refresh=False):
    path = os.path.join(CACHE, name)
    fresh = os.path.exists(path) and time.time() - os.path.getmtime(path) < hours * 3600
    if fresh and not refresh:
        return read_json(path), None
    try:
        data = json.loads(fetch(url))
        write_json(path, data)
        return data, None
    except Exception as e:
        return read_json(path), f'{type(e).__name__}: {e}'


def anticheat_db(refresh=False):
    data, err = cached('anticheat.json', COMPAT['antiCheatURL'], COMPAT['cacheHours'], refresh)
    steam, epic, names = {}, {}, {}
    for g in data or []:
        ids = g.get('storeIds') or {}
        if ids.get('steam'):
            steam[str(ids['steam'])] = g
        e = ids.get('epic')
        if isinstance(e, dict) and e.get('namespace'):
            epic[e['namespace']] = g
        names[norm(g.get('name'))] = g
    return steam, epic, names, err


def epic_namespace(app):
    m = read_json(os.path.join(CFG['epic'], 'legendary', 'metadata', f'{app}.json'), {}) or {}
    return (m.get('metadata') or {}).get('namespace', '')


def game_name(gid):
    try:
        return GAMECFG.game_name(gid) or ''
    except Exception:
        return ''


def verdict_for(entry):
    if not entry:
        return {'verdict': 'unknown', 'antiCheat': [], 'note': 'Not on the anti-cheat list, so nothing is known to block it.'}
    harmless = set(COMPAT['harmlessAntiCheats'])
    ac = [a for a in entry.get('anticheats', []) if a not in harmless]
    status = entry.get('status', '')
    if not ac:
        return {'verdict': 'ok', 'antiCheat': entry.get('anticheats', []), 'status': status,
                'note': 'Only anti-cheat that works under Wine.'}
    if status == 'Denied' or status == 'Broken':
        note = f"{', '.join(ac)} blocks Wine and Proton, so online play won't work."
        return {'verdict': 'blocked', 'antiCheat': ac, 'status': status, 'note': note}
    note = (f"{', '.join(ac)}: works on Linux through Proton's anti-cheat runtime, which macOS Wine doesn't have. "
            'Single-player or offline modes may still run.')
    return {'verdict': 'warn', 'antiCheat': ac, 'status': status, 'note': note}


def community_url(gid):
    return (f"https://raw.githubusercontent.com/{PROJECT['repo']}/{PROJECT['branch']}/profiles/"
            f"{urllib.parse.quote(gid)}.json")


def community(gid, refresh=False):
    if not PROJECT.get('repo'):
        return None, 'no project repo set'
    path = os.path.join(CACHE, 'community', f'{gid}.json')
    if os.path.exists(path) and not refresh and time.time() - os.path.getmtime(path) < COMPAT['cacheHours'] * 3600:
        d = read_json(path)
        return (d or None), None
    try:
        d = json.loads(fetch(community_url(gid)))
    except urllib.error.HTTPError as e:
        if e.code == 404:
            write_json(path, {})
            return None, None
        return read_json(path) or None, f'HTTP {e.code}'
    except Exception as e:
        return read_json(path) or None, f'{type(e).__name__}: {e}'
    if not isinstance(d, dict) or d.get('appid', gid) != gid:
        return None, 'shared profile has the wrong game id'
    write_json(path, d)
    return d, None


def runs_path(gid):
    return os.path.join(CFG['logs'], 'runs', f'{gid}.json')


def cmd_run(gid, seconds, started):
    d = read_json(runs_path(gid), {}) or {}
    now = time.strftime('%Y-%m-%d %H:%M:%S')
    quick = not started or seconds < RUNS['quickExitSeconds']
    d['last'] = {'end': now, 'seconds': seconds, 'started': started, 'quick': quick}
    d['launches'] = d.get('launches', 0) + 1
    if started:
        d['totalSeconds'] = d.get('totalSeconds', 0) + seconds
    if quick:
        d['quickCloses'] = d.get('quickCloses', 0) + 1
    if started and seconds >= RUNS['worksMinutes'] * 60:
        d['worked'] = {'date': now[:10], 'minutes': seconds // 60}
    write_json(runs_path(gid), d)
    print(json.dumps(d))


COUNTERS = ('rescues',)


def cmd_count(gid, key):
    if key not in COUNTERS:
        die(f"counter must be one of {', '.join(COUNTERS)}")
    d = read_json(runs_path(gid), {}) or {}
    d[key] = d.get(key, 0) + 1
    write_json(runs_path(gid), d)
    print(json.dumps({key: d[key]}))


def stats_for(d):
    return {'launches': d.get('launches', 0), 'quickCloses': d.get('quickCloses', 0), 'rescues': d.get('rescues', 0),
            'minutes': d.get('totalSeconds', 0) // 60, 'lastEnd': (d.get('last') or {}).get('end', ''),
            'worked': bool(d.get('worked'))}


def cmd_stats_all():
    out = {}
    folder = os.path.join(CFG['logs'], 'runs')
    for name in sorted(os.listdir(folder)) if os.path.isdir(folder) else []:
        if name.endswith('.json'):
            out[name[:-5]] = stats_for(read_json(os.path.join(folder, name), {}) or {})
    print(json.dumps(out))


def log_slice(gid, limit=400):
    try:
        with open(os.path.join(CFG['logs'], 'launcher.log'), encoding='utf-8', errors='replace') as f:
            lines = f.read().splitlines()[-4000:]
    except OSError:
        return []
    start = 0
    for i, line in enumerate(lines):
        if re.search(rf' play {re.escape(gid)}( |$)', line):
            start = i
    return lines[start:][:limit]


def names_of(items):
    return [i.get('name', '') for i in items or [] if isinstance(i, dict) and i.get('name')]


def cmd_explain(gid):
    text = '\n'.join(log_slice(gid))
    run = (read_json(runs_path(gid), {}) or {}).get('last', {})
    prof = read_json(os.path.join(CFG['profiles'], f'{gid}.json'), {}) or {}
    det = prof.get('detected') or {}
    harmless = set(COMPAT['harmlessAntiCheats'])
    reasons = []
    if 'rescue: gave up' in text:
        reasons.append("The game hung, and the automatic fixes (ray tracing and MetalFX off, then Metal 3) were already tried or in place. "
                       "Try another Graphics layer in the game's settings, or Undo Last Change if an earlier setting worked.")
    m = re.findall(r'NOT (?:launching|starting Steam): (.*)', text)
    if m:
        reasons.append(m[-1].strip())
    if 'did not start within 3 min' in text:
        reasons.append("Steam never started the game. Open Steam and look for an update, a license screen or a prompt, then try again.")
    if run.get('started') and run.get('quick'):
        secs = run.get('seconds', 0)
        ac = [n for n in names_of(det.get('antiCheat')) if n not in harmless]
        drm = [n for n in names_of(det.get('drm')) if 'Denuvo' in n]
        needs = det.get('needs') or []
        engine = (det.get('engine') or {}).get('name', '')
        if ac:
            reasons.append(f"It closed after {secs} seconds. This game has anti-cheat ({', '.join(ac)}); "
                           "anti-cheat that can't run on a Mac closes the game on purpose, and nothing here works around it.")
        if drm:
            reasons.append(f"It closed after {secs} seconds. {drm[0]} can refuse to start after hardware or system changes; "
                           "starting the game once from Steam itself sometimes clears it.")
        if needs:
            reasons.append(f"The game lists {', '.join(needs)} as needed. Install them from Windows runtimes in the game's settings.")
        elif 'Unreal' in engine and not ac and not drm:
            reasons.append("Unreal games that close right away often miss the Visual C++ runtimes. Check Windows runtimes in the game's settings.")
        if not reasons:
            reasons.append(f"The game closed after {secs} seconds without saying why. Show Launcher Log (in More) has the lines from just before it closed.")
    print(json.dumps({'id': gid, 'text': ' '.join(reasons[:2]), 'reasons': reasons}))


def cmd_compat(gid, refresh=False):
    steam, epic, names, err = anticheat_db(refresh)
    name = game_name(gid)
    entry = None
    if gid.startswith('epic-'):
        ns = epic_namespace(gid[5:])
        entry = epic.get(ns) if ns else None
    else:
        entry = steam.get(gid)
    if not entry and norm(name):
        entry = names.get(norm(name))
    out = {'id': gid, 'name': name, **verdict_for(entry), 'source': COMPAT['antiCheatInfo']}
    if err:
        out['offline'] = err
    prof = read_json(os.path.join(CFG['profiles'], f'{gid}.json'))
    tested = (prof or {}).get('tested') or {}
    if tested.get('result') in ('works', 'broken'):
        out['tested'] = tested
        if out['verdict'] == 'blocked' and tested['result'] == 'broken':
            out['note'] = f"Tested {tested.get('date', 'on this Mac')}: doesn't start. " + ' '.join(tested.get('notes', []))
        elif out['verdict'] != 'blocked':
            out['verdict'] = tested['result']
            out['note'] = (f"Tested {tested.get('date', 'on this Mac')}: "
                           + ('works. ' if tested['result'] == 'works' else "doesn't work. ")
                           + ' '.join(tested.get('notes', [])))
    seen = (read_json(runs_path(gid), {}) or {}).get('worked')
    if seen and 'tested' not in out:
        out['seen'] = seen
        if out['verdict'] != 'blocked':
            out['verdict'] = 'works'
            out['note'] = f"Ran {seen['minutes']} min on this Mac ({seen['date']})."
    shared, cerr = community(gid, refresh)
    out['community'] = {'available': bool(shared), 'error': cerr, 'url': community_url(gid),
                        'notes': (shared or {}).get('notes', []), 'hasLocal': bool(prof),
                        'localIsAuto': bool(prof and (prof.get('detected') or {}).get('scanner') and not prof.get('settings'))}
    print(json.dumps(out))


def cmd_search(text):
    q = urllib.parse.urlencode({'term': text, 'l': 'english', 'cc': STORE['country']})
    try:
        d = json.loads(fetch(f"{STORE['searchURL']}?{q}"))
    except Exception as e:
        die(f"Steam store search failed: {type(e).__name__}: {e}", 1)
    steam, _, names, _ = anticheat_db()
    installed = set()
    for p in glob.glob(os.path.join(CFG['steamDir'], 'steamapps', 'appmanifest_*.acf')):
        installed.add(os.path.basename(p)[12:-4])
    items = []
    for it in d.get('items', []):
        aid = str(it.get('id'))
        v = verdict_for(steam.get(aid) or names.get(norm(it.get('name'))))
        plat = it.get('platforms') or {}
        price = it.get('price') or {}
        items.append({'id': aid, 'name': it.get('name'), 'image': it.get('tiny_image'),
                      'windows': bool(plat.get('windows')), 'mac': bool(plat.get('mac')),
                      'price': (price.get('final') or 0) / 100 if price else 0,
                      'currency': price.get('currency', ''), 'installed': aid in installed, **v})
    print(json.dumps({'items': items}))


def vdf_apps(text):
    i = text.find('"apps"')
    if i < 0:
        return []
    depth, ids, j = 0, [], text.find('{', i)
    tok = re.compile(r'"([^"]*)"|([{}])')
    last = None
    for m in tok.finditer(text, j):
        if m.group(2) == '{':
            depth += 1
            if depth == 2 and last and last.isdigit():
                ids.append(last)
        elif m.group(2) == '}':
            depth -= 1
            if depth == 0:
                break
        else:
            last = m.group(1)
    return ids


def app_details(ids):
    path = os.path.join(CACHE, 'steam-apps.json')
    known = read_json(path, {}) or {}
    missing = [a for a in ids if a not in known][:40]
    for a in missing:
        q = urllib.parse.urlencode({'appids': a, 'filters': 'basic', 'cc': STORE['country'], 'l': 'english'})
        try:
            d = json.loads(fetch(f"{STORE['detailsURL']}?{q}", timeout=10)).get(a) or {}
        except Exception:
            break
        data = d.get('data') or {}
        known[a] = {'name': data.get('name', ''), 'type': data.get('type', 'unknown' if d.get('success') else 'gone'),
                    'image': data.get('header_image', '')}
        time.sleep(0.4)
    write_json(path, known)
    return known, len([a for a in ids if a not in known])


def cmd_owned():
    steam = CFG['steamDir']
    if not steam:
        die('Steam is not set up yet')
    ids = []
    for f in glob.glob(os.path.join(steam, 'userdata', '*', 'config', 'localconfig.vdf')):
        try:
            ids += vdf_apps(open(f, encoding='utf-8', errors='replace').read())
        except OSError:
            pass
    installed = {os.path.basename(p)[12:-4] for p in glob.glob(os.path.join(steam, 'steamapps', 'appmanifest_*.acf'))}
    ids = [a for a in dict.fromkeys(ids) if a not in installed]
    known, pending = app_details(ids)
    acs, _, names, _ = anticheat_db()
    games = []
    for a in ids:
        k = known.get(a) or {}
        if k.get('type') != 'game':
            continue
        games.append({'id': a, 'name': k['name'], 'image': k.get('image', ''),
                      **verdict_for(acs.get(a) or names.get(norm(k['name'])))})
    games.sort(key=lambda g: g['name'].lower())
    print(json.dumps({'games': games, 'pending': pending}))


def cmd_epic_verdicts():
    lib = read_json(os.path.join(CFG['epic'], 'library.json'), {}) or {}
    _, epic, names, err = anticheat_db()
    out = {}
    for g in lib.get('games', []):
        app = g.get('app')
        if not app:
            continue
        ns = epic_namespace(app)
        out[app] = verdict_for((epic.get(ns) if ns else None) or names.get(norm(g.get('title'))))
    print(json.dumps({'games': out, **({'offline': err} if err else {})}))


def cmd_use_community(gid):
    shared, err = community(gid, refresh=True)
    if not shared:
        die(err or 'no shared profile for this game', 1)
    path = os.path.join(CFG['profiles'], f'{gid}.json')
    if os.path.exists(path):
        bdir = os.path.join(CFG['backup'], 'profiles')
        os.makedirs(bdir, exist_ok=True)
        shutil.copy2(path, os.path.join(bdir, f'{gid}.json.{time.strftime("%Y%m%d-%H%M%S")}'))
        local = read_json(path, {}) or {}
        if local.get('detected') and not shared.get('detected'):
            shared['detected'] = local['detected']
    shared['appid'] = gid
    tmp = path + '.tmp'
    with open(tmp, 'w', encoding='utf-8') as f:
        json.dump(shared, f, indent=2)
        f.write('\n')
    os.replace(tmp, path)
    print(json.dumps({'saved': path}))


def main(argv):
    if len(argv) < 2:
        die(USAGE.strip())
    cmd = argv[1]
    if cmd == 'owned':
        return cmd_owned()
    if cmd == 'stats-all':
        return cmd_stats_all()
    if cmd == 'epic-verdicts':
        return cmd_epic_verdicts()
    if len(argv) < 3:
        die(USAGE.strip())
    if cmd == 'search':
        return cmd_search(' '.join(argv[2:]))
    gid = argv[2]
    if not GAMECFG.GAME_ID.fullmatch(gid):
        die('ID must be a Steam appid or epic-<AppName>')
    if cmd == 'compat':
        cmd_compat(gid, '--refresh' in argv)
    elif cmd == 'community':
        d, err = community(gid, '--refresh' in argv)
        print(json.dumps({'profile': d, 'error': err}))
    elif cmd == 'use-community':
        cmd_use_community(gid)
    elif cmd == 'run':
        if len(argv) < 4 or not argv[3].isdigit():
            die('usage: libraryctl.py run ID SECONDS [--no-start]')
        cmd_run(gid, int(argv[3]), '--no-start' not in argv)
    elif cmd == 'stats':
        print(json.dumps(stats_for(read_json(runs_path(gid), {}) or {})))
    elif cmd == 'count' and len(argv) == 4:
        cmd_count(gid, argv[3])
    elif cmd == 'explain':
        cmd_explain(gid)
    elif cmd == 'last-run':
        print(json.dumps(read_json(runs_path(gid), {}) or {}))
    else:
        die(USAGE.strip())


if __name__ == '__main__':
    main(sys.argv)
