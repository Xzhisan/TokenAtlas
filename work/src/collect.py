"""Incremental accounting with aggregate counts and locally indexed titles for ranked sessions."""
import sys
sys.dont_write_bytecode = True
import providers
import discovery
import local_usage
import community
import live_quota
import session_ranks
import anti_models
import codex_activity
import codex_desktop_usage
import work_coverage
import argparse
import collections
import concurrent.futures
import datetime as dt
import fcntl
import hashlib
import json
import os
from pathlib import Path
import sqlite3
import subprocess
import time

ZONE = dt.timezone(dt.timedelta(hours=8))
HOME = Path.home()
DEFAULT_STATE = HOME / 'Library/Application Support' / os.environ.get('TOKENATLAS_BUNDLE_PREFIX', 'org.example.TokenAtlas')
REPORT_DIR = HOME / '.gemini/antigravity/scratch/antigravity-token-stats'
ROOTS = [('codex', HOME / '.codex/sessions'), ('codex', HOME / '.codex/archived_sessions'),
         ('app', HOME / '.gemini/antigravity/brain'), ('cli', HOME / '.gemini/antigravity-cli/brain')]

def parsed(s):
    return dt.datetime.fromisoformat(s.replace('Z', '+00:00')).astimezone(ZONE)

def atomic(path, data):
    tmp = path.with_suffix('.tmp')
    tmp.write_text(json.dumps(data, separators=(',', ':')), encoding='utf-8')
    tmp.replace(path)

def fail(e):
    raise e

def inventory(extra_roots=(), *, roots=None):
    files, issues, available = {}, [], set()
    for source, root in dict.fromkeys([*(ROOTS if roots is None else roots), *extra_roots]):
        try:
            if not root.is_dir():
                continue
            for parent, _, names in os.walk(root, onerror=fail):
                for name in names:
                    if source == 'codex':
                        if not name.startswith('rollout-') or not name.endswith(('.jsonl', '.jsonl.zst')):
                            continue
                        # The same rollout may move between active and archived or be compressed.
                        key = 'codex/' + name.split('.jsonl', 1)[0][-36:]
                    else:
                        if name != 'transcript.jsonl':
                            continue
                        key = source + '/' + str(Path(parent).relative_to(root))
                    path = Path(parent) / name
                    try:
                        stat = path.stat()
                    except FileNotFoundError:
                        continue
                    old = files.get(key)
                    if old is None or (stat.st_mtime_ns, not name.endswith('.zst')) > (old[2].st_mtime_ns, old[1].suffix != '.zst'):
                        files[key] = (source, path, stat)
            available.add(source)
        except OSError:
            issues.append(source + ' 目录读取失败')
    return files, issues, available

def add_usage(state, day, name, amount):
    bucket = state.setdefault('models', {}).setdefault(day, {})
    model = name.strip() if isinstance(name, str) and name.strip() else 'unknown'
    bucket[model] = bucket.get(model, 0) + amount
    return model

def token_parts(usage, codex=False):
    keys = ('input_tokens', 'cached_input_tokens' if codex else 'cache_read_tokens', 'output_tokens')
    values = [usage.get(k) for k in keys]
    if any(type(n) is not int or n < 0 for n in values):
        return None
    if codex:
        values[0] -= values[1]
        if values[0] < 0 or sum(values) != usage.get('total_tokens'):
            return None
    return values

def add_parts(state, day, values, amount):
    if values is None or sum(values) != amount or min(values) < 0:
        return
    bucket = state.setdefault('tokenParts', {}).setdefault(day, [0, 0, 0])
    for i, value in enumerate(values):
        bucket[i] += value

def codex(path, offset, state, scan, *, on_meter=None):
    # Child forks may start with inherited cumulative usage. Bill the first fresh event's last usage.
    last = state.get('last')
    previous_parts = state.get('lastParts')
    days = state.setdefault('days', {})
    born = dt.datetime.strptime(path.name[8:27], '%Y-%m-%dT%H-%M-%S').replace(tzinfo=ZONE)
    end = None
    with subprocess.Popen([str(scan), str(path), str(offset), 'zst' if path.suffix == '.zst' else 'raw'],
                          stdout=subprocess.PIPE) as reader:
        for line in reader.stdout:
            if line.startswith(b'#'):
                end = int(line[1:])
                continue
            event = json.loads(line)
            pay = event.get('payload', {})
            if event.get('type') == 'turn_context':
                state['model'] = pay.get('model')
                if on_meter:
                    state['meterTurn'] = pay.get('turn_id')
                continue
            if event.get('type') != 'event_msg'  or pay.get('type') != 'token_count':
                continue
            info = pay.get('info') or {}
            cumulative = (info.get('total_token_usage') or {}).get('total_tokens')
            increment = (info.get('last_token_usage') or {}).get('total_tokens')
            if cumulative is None and increment is None:
                continue
            instant = parsed(event['timestamp'])
            # Old forks can contain copies of their parent's entire transcript before creation.
            if instant < born:
                continue
            if cumulative is None:
                signature = [event['timestamp'], increment]
                if signature == state.get('lastOnly'):
                    continue
                state['lastOnly'] = signature
                amount = increment
            elif last is None or cumulative < last:
                amount = increment if increment is not None else cumulative
            else:
                amount = cumulative - last
            totals = token_parts(info.get('total_token_usage') or {}, codex=True)
            if amount > 0:
                if on_meter:
                    on_meter(instant, state.get('meterTurn'))
                day = instant.date().isoformat()
                days[day] = days.get(day, 0) + amount
                add_usage(state,day,info.get('model') or pay.get('model') or state.get('model'),amount)
                detail = token_parts(info.get('last_token_usage') or {}, codex=True)
                if detail is None or sum(detail) != amount:
                    if totals is not None and previous_parts is not None and last is not None and cumulative >= last:
                        detail = [new - old for new, old in zip(totals, previous_parts)]
                    elif increment is None and totals is not None and cumulative == amount:
                        detail = totals
                add_parts(state, day, detail, amount)
            if cumulative is not None:
                last, previous_parts = cumulative, totals
        if reader.wait() or end is None:
            raise ValueError('Codex 会话尚未完整写入')
    state['last'] = last
    state['lastParts'] = previous_parts
    return end

def anti(path, offset, state, track_models=False):
    days = state.setdefault('days', {})
    events = state.setdefault('times', [])
    today = dt.datetime.now(ZONE).date().isoformat()
    with path.open('rb') as fp:
        fp.seek(offset)
        while True:
            line = fp.readline()
            if not line.endswith(b'\n'):
                return offset
            offset = fp.tell()
            if b'PLANNER_RESPONSE' not in line:
                continue
            d = json.loads(line)
            if d.get('type') != 'PLANNER_RESPONSE' or not d.get('created_at'):
                continue
            instant = parsed(d['created_at'])
            day = instant.date().isoformat()
            if day <= today:
                state['lastActivityDay'] = max(state.get('lastActivityDay',''), day)
            counts = [d.get(k) or 0 for k in ('input_tokens', 'cache_read_tokens', 'output_tokens')]
            amount = sum(int(n) for n in counts)
            if amount:
                days[day] = days.get(day, 0) + amount
                fallback = add_usage(state, day, d.get('model'), amount)
                step = d.get('step_index')
                if track_models and type(step) is int and step >= 0 and all(type(n) is int and n >= 0 for n in counts):
                    state.setdefault('modelPending', []).append([step, day, fallback, counts])
                    state.pop('modelStamp', None)
                add_parts(state, day, token_parts(d), amount)
                events.append([int(instant.timestamp()*1000), amount])

def report(paths=None, *, with_path=False, all_sources=False):
    candidates = paths if paths is not None else [
        REPORT_DIR / 'index.html', HOME / 'Desktop/Antigravity Token 统计.html', REPORT_DIR/'latest_stats.json']
    reports = []
    for path in candidates:
        try:
            if path.suffix.lower() == '.json':
                data = json.loads(path.read_bytes())['all']['daily']
                cutoff = path.stat().st_mtime
            else:
                body = path.read_text(encoding='utf-8')
                obj = json.JSONDecoder().raw_decode(body.split('const DATA =', 1)[1].lstrip())[0]
                data = obj['daily']
                cutoff = dt.datetime.strptime(obj['generated_at'], '%Y-%m-%d %H:%M:%S UTC+8').replace(tzinfo=ZONE).timestamp()
            days = {row['date']: int(row['total']) for row in data}
            if any(dt.date.fromisoformat(day).isoformat() != day or n < 0 for day,n in days.items()):
                continue
            reports.append((days, cutoff, path))
        except (OSError, IndexError, KeyError, TypeError, ValueError):
            continue
    # The HTML declares its report cutoff. A copied JSON's filesystem mtime can
    # be later than generation and incorrectly suppress subsequent live events.
    stamped = [row for row in reports if row[2].suffix.lower() != '.json']
    if all_sources:
        # A sibling JSON and HTML are two serializations of the same dashboard.
        html_dirs = {row[2].parent for row in stamped if row[2].name=='index.html'}
        return [row for row in reports if row[2].suffix.lower() != '.json' or row[2].parent not in html_dirs]
    selected = max(stamped or reports, key=lambda row:row[1]) if reports else ({},None,None)
    return selected if with_path else selected[:2]


def legacy_report(state, db):
    # On first upgrade an older summary can identify a report-only baseline.
    # Reconstruct only the gap not already covered by native transcripts, and
    # undo the former collector's live top-up before applying the same cutoff.
    old = providers.load(state/'summary.json',{})
    cutoff = old.get('reportAt')
    if not cutoff or old.get('remaining') != 0 or 'lastActivityDays' in old:
        return {},None,None
    paths = [Path(p) for p in old.get('sourceDiscovery',{}).get('anti',{}).get('paths',[])]
    reports = [p for p in paths if p.suffix.lower() in ('.html','.htm') or p.name=='latest_stats.json']
    if len(reports)!=1 or any(p.suffix.lower()=='.json' and p.name!='latest_stats.json' for p in paths):
        return {},None,None
    native = collections.Counter()
    after = 0
    cutoffday = dt.datetime.fromtimestamp(cutoff,ZONE).date().isoformat()
    for raw, in db.execute("SELECT data FROM files WHERE source IN ('app','cli')"):
        row = json.loads(raw)
        native.update(row.get('days',{}))
        for stamp,n in row.get('times',[]):
            if (int(cutoff)+1)*1000 <= stamp <= old['updated']*1000 and providers.datekey(stamp/1000)==cutoffday:
                after += n
    inferred = {}
    for day,counts in old.get('days',{}).items():
        if day <= cutoffday and len(counts)==2 and counts[1] > native[day]:
            amount = counts[1] - (after if day == cutoffday else 0)
            if amount>0:
                inferred[day]=amount
    if inferred:
        return inferred,cutoff,reports[0]
    return {},None,None


def retained_report(state, db, live, *, migrate):
    """Reconcile absolute report snapshots by origin/day before topping up native calls."""
    path = state/'anti-report-baseline.json'
    previous = providers.load(path,{})
    records = dict(previous.get('dates',{}))
    newest = previous.get('cutoff')
    if previous.get('origin') and 'days' in previous:
        records = {day:[previous['origin'],newest,n] for day,n in previous['days'].items()}
    if migrate and not previous:
        old_days, old_cutoff, old_origin = legacy_report(state,db)
        if old_origin:
            records = {day:[providers.source_key(old_origin),old_cutoff,n] for day,n in old_days.items()}
            newest = old_cutoff
    for days,cutoff,origin in sorted(live,key=lambda r:r[1]):
        key = providers.source_key(origin)
        newest = max(newest or cutoff, cutoff)
        # A full revised snapshot may remove dates it owned. Leave a dated
        # tombstone so an outdated copy cannot bring its old amount back.
        for day, (owner,stamp,n) in list(records.items()):
            if owner == key and day not in days and n is not None:
                records[day] = [key,cutoff,None]
        for day,n in days.items():
            old = records.get(day)
            if not old or key == old[0] or cutoff > old[1]:
                records[day] = [key,cutoff,n]
    if newest is not None:
        current = {'cutoff':newest, 'dates':records}
        if previous != current:
            providers.atomic_import(path,current)
    values = {day:row[2] for day,row in records.items() if row[2] is not None}
    cutoffs = {day:records[day][1] for day in values}
    return values,newest,cutoffs


def boundary(path, offset):
    if offset == 0:
        return ''
    with path.open('rb') as fp:
        fp.seek(max(0, offset-128))
        return hashlib.blake2s(fp.read(min(128, offset)), digest_size=8).hexdigest()

def aggregate(db, snapshot, report_data, issues, remaining, available, extensions, titles=None,
              desktop_usage=(), activity=None):
    baseline, cutoff = report_data[:2]
    extensions = dict(extensions)
    imported = extensions.pop('nativeDayImports', {})
    evidence = extensions.pop('detectedPaths', {})
    last_activity = dict(extensions.get('lastActivityDays', {}))
    today = dt.datetime.now(ZONE).date().isoformat()
    cx, ag = collections.Counter(), collections.Counter()
    models = collections.defaultdict(lambda: [collections.Counter(),collections.Counter()])
    parts = {}
    after = collections.Counter()
    cutoffs = report_data[2] if len(report_data)>2 else {day:cutoff for day in baseline}
    live_start = {day:(int(stamp)+1)*1000 for day,stamp in cutoffs.items()
                  if stamp is not None and providers.datekey(stamp)==day}
    sessions = []
    measured_threads = set()
    for key, source, data in db.execute('SELECT key,source,data FROM files'):
        if source not in ('codex','app','cli'):
            continue
        row = json.loads(data)
        sid = session_ranks.session_id(key)
        sessions.append((source, sid, row['days']))
        provider = 'codex' if source == 'codex' else 'anti'
        if row.get('lastActivityDay') and row['lastActivityDay'] <= today:
            last_activity[provider] = max(last_activity.get(provider,''),row['lastActivityDay'])
        for day, counts in row.get('tokenParts', {}).items():
            bucket = parts.setdefault(day, {}).setdefault(provider, [0, 0, 0])
            for i, count in enumerate(counts):
                bucket[i] += count
        for day,counts in row.get('models',{}).items():
            models[day][0 if source=='codex' else 1].update(counts)
        if source == 'codex':
            cx.update(row['days'])
            if sid and row['days']:
                measured_threads.add(sid)
        else:
            ag.update(row['days'])
            if live_start.keys() & row['days'].keys():
                for stamp,n in row['times']:
                    day=providers.datekey(stamp/1000)
                    if day in live_start and stamp>=live_start[day]:
                        after[day]+=n
    for day, model, counts in desktop_usage:
        amount = sum(counts)
        cx[day] += amount
        models[day][0][model] += amount
        bucket = parts.setdefault(day, {}).setdefault('codex', [0, 0, 0])
        for i, count in enumerate(counts):
            bucket[i] += count
    for day, amount in baseline.items():
        ag[day] = max(ag[day], amount + after[day])
    # An import describes an absolute provider/day total. Native measurements win
    # the whole day and provisional snapshots wait for native reconciliation.
    if remaining == 0:
        for platform, index, amounts in [('codex',0,cx), ('anti',1,ag)]:
            for day, counts in imported.get(platform, {}).items():
                if day not in amounts:
                    amounts[day] = sum(counts.values())
                    models[day][index].update(counts)
    # Live totals and report totals describe the same traffic.
    known = sorted(cx.keys() | ag.keys())
    for d in known:
        for i,n in enumerate((cx[d],ag[d])):
            gap=n-sum(models[d][i].values())
            if gap>0:
                models[d][i]['unknown']+=gap
    ranks = session_ranks.build(sessions, titles or {}, dt.datetime.now(ZONE).date())
    unmetered = activity(measured_threads) if activity else {}
    measured = {name for name, days in extensions.get('extraDays', {}).items()
                if any(any(n > 0 for n in counts.values()) for counts in days.values())}
    measured.update(p for p, days in [('codex', cx), ('anti', ag)] if any(days.values()))
    def record_days(provider, days):
        most_recent=max((day for day in days if day <= today),default='')
        if most_recent:
            last_activity[provider]=max(last_activity.get(provider,''),most_recent)
    for name,days in extensions.get('extraDays',{}).items():
        record_days(name,(day for day,counts in days.items() if any(n>0 for n in counts.values())))
    for name,days in [('codex',cx),('anti',ag)]:
        record_days(name,(day for day,n in days.items() if n>0))
    record_days('codex',unmetered)
    record_days('cursor',extensions.get('sourceMetrics',{}).get('cursorActiveDates',[]))
    extensions['lastActivityDays'] = last_activity
    funded = {row['provider'] for row in extensions.get('balances', [])}
    historical = {row['provider'] for row in extensions.get('expiredBalances', [])}
    extensions['sourceDiscovery'] = {p:dict(paths=sorted(set(evidence.get(p, []))), hasUsage=p in measured,
                                                 hasBalance=p in funded)
                                     for p in sorted(set(evidence) | measured | funded | historical | set(last_activity))}
    atomic(snapshot, dict(**extensions, models=models, tokenParts=parts, sessionRanks=ranks, codexUnmeteredActivity=unmetered, updated=time.time(), reportAt=cutoff, remaining=remaining, issues=sorted(set(issues)),
                          codexAvailable='codex' in available or 'codex' in measured, antiLive=bool({'app','cli'} & available),
                          antiAvailable=bool({'app','cli'} & available or cutoff is not None or 'anti' in measured),
                          days={d:[cx[d], ag[d]] for d in known}))

def collect(state_dir, scan, force_quotas=False, *, local_only=False, wait=False):
    state_dir.mkdir(parents=True, exist_ok=True, mode=0o700)
    requested = time.time()
    with (state_dir/'collect.lock').open('a') as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX if force_quotas or wait else fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            return
        sources = discovery.Sources(HOME, state_dir, ROOTS, REPORT_DIR)
        with concurrent.futures.ThreadPoolExecutor(max_workers=2) as pool:
            quotas = live_quota.Refresh(state_dir, HOME, pool, force=force_quotas, requested=requested, cached_only=local_only, sources=sources)
            collect_locked(state_dir, scan, quotas, sources, local_only=local_only)

def collect_locked(state_dir, scan, quotas, sources, *, local_only=False):
    db = sqlite3.connect(state_dir/'index-v2.sqlite')
    db.execute('CREATE TABLE IF NOT EXISTS files (key TEXT PRIMARY KEY,source TEXT,path TEXT,ino INTEGER,size INTEGER,mtime INTEGER,offset INTEGER,mark TEXT,data TEXT)')
    db.execute('CREATE TABLE IF NOT EXISTS settings (key TEXT PRIMARY KEY,value INTEGER)')
    previous = {k: (p,i,s,m,o,g) for k,p,i,s,m,o,g in db.execute('SELECT key,path,ino,size,mtime,offset,mark FROM files')}
    upgrade = {r[0] for r in db.execute("""SELECT key FROM files WHERE json_extract(data,'$.partsVersion') IS NOT 1
        OR (source IN ('app','cli') AND json_extract(data,'$.modelIndexOffset') IS NOT offset)""")}
    files, issues, available = inventory(roots=sources.roots)
    native_activity_days = {}
    local_days, local_paths, local_issues = local_usage.collect(HOME, state_dir, sources.custom, activity_days=native_activity_days)
    issues.extend(local_issues)
    evidence = {p:list(paths) for p,paths in sources.paths.items()}
    for platform, paths in local_paths.items():
        evidence.setdefault(platform, []).extend(map(str,paths))
    codex_roots = sources.codex_homes
    titles = session_ranks.titles(HOME, codex_roots, native_roots=sources.roots)
    snap = state_dir/'summary.json'
    migrate = db.execute("SELECT 1 FROM settings WHERE key='usage-retention-v1'").fetchone() is None
    old_imports = providers.previous_imports(state_dir) if migrate else {}
    live_reports = report(sources.reports, all_sources=True)
    rep = retained_report(state_dir, db, live_reports, migrate=migrate)
    if live_reports:
        evidence.setdefault('anti', []).extend(str(row[2]) for row in live_reports)
    desktop_usage, desktop_threads = None, set()
    desktop_final = False
    indexed = {name for name, in db.execute("SELECT name FROM sqlite_master WHERE type='table'")}
    def has_rows(table):
        return table in indexed and db.execute(f'SELECT 1 FROM {table} LIMIT 1').fetchone() is not None
    have_desktop = sources.desktop_logs.is_dir() or has_rows('desktop_generation_events')
    have_sampling = any((root/'logs_2.sqlite').is_file() for root in codex_roots) or any(
        has_rows(name) for name in ('codex_sampling_events','codex_unmetered_activity'))
    have_coverage = any((root/'sqlite/codex.db').is_file() for root in codex_roots) or has_rows('work_cloud_updates')
    activity_days = None
    def unmetered(measured):
        nonlocal activity_days
        if activity_days is None:
            activity_days = codex_activity.pending(codex_roots, measured | desktop_threads,
                files=files, scanner=scan, reader=codex, index=db) if have_sampling else {}
        return activity_days
    extensions = None
    def publish(remaining):
        nonlocal extensions, desktop_usage, desktop_threads, desktop_final, activity_days
        if desktop_usage is None or (remaining == 0 and not desktop_final):
            desktop_usage, desktop_threads = codex_desktop_usage.collect(db, HOME, files, scanner=scan) if have_desktop else ([], set())
            desktop_final = remaining == 0
            activity_days = None
        changed = quotas.collect_ready()
        if extensions is None or changed:
            extensions = providers.read_sources(state_dir, HOME, files, scan, quotas.cache, sources=sources,
                                                native_days=local_days, evidence=evidence, legacy_imports=old_imports)
            extensions['lastActivityDays'] = native_activity_days
            extensions['workActivityWithoutTokens'] = work_coverage.unmetered(HOME, db, roots=codex_roots) if have_coverage else {}
        aggregate(db, snap, rep, issues, remaining, available, extensions, titles,
                  desktop_usage=desktop_usage, activity=unmetered)
        if migrate:
            db.execute("INSERT OR IGNORE INTO settings VALUES('usage-retention-v1',1)")
        db.commit()
    now = time.time()
    check = db.execute("SELECT value FROM settings WHERE key='full'").fetchone()
    # Validate byte checkpoints four times per 24 h, including unchanged plain logs.
    reconcile = not check or now-check[0] >= 6*3600
    pending = []
    for key,(src,path,stat) in files.items():
        prev = previous.get(key)
        exact = prev and prev[:4] == (str(path),stat.st_ino,stat.st_size,stat.st_mtime_ns)
        if exact and key not in upgrade:
            if not reconcile or path.suffix == '.zst':
                continue
            try:
                if boundary(path, prev[4]) == prev[5]:
                    continue
            except OSError:
                pass
        pending.append((key,src,path,stat))
    pending.sort(key=lambda row:(row[1]=='codex', -row[3].st_mtime))
    if pending and quotas.jobs:
        publish(len(pending))
    last_publish = time.monotonic()
    for idx,(key,src,path,stat) in enumerate(pending):
        try:
            prev = previous.get(key)
            state,offset = {},0
            if (prev and key not in upgrade and path.suffix != '.zst' and (str(path),stat.st_ino)==prev[:2]
                  and stat.st_size > prev[2] and boundary(path,prev[4])==prev[5]):
                offset = prev[4]
                state = json.loads(db.execute('SELECT data FROM files WHERE key=?',(key,)).fetchone()[0])
            if src == 'codex':
                end = codex(path, offset, state, scan)
            else:
                end = anti(path, offset, state, track_models=session_ranks.session_id(key) is not None)
                state['modelIndexOffset'] = end
            state['partsVersion'] = 1
            mark = '' if path.suffix=='.zst' else boundary(path,end)
            db.execute('INSERT OR REPLACE INTO files VALUES(?,?,?,?,?,?,?,?,?)',
                       (key,src,str(path),stat.st_ino,stat.st_size,stat.st_mtime_ns,end,mark,json.dumps(state,separators=(',',':'))))
        except (ValueError, OSError, KeyError, OverflowError):
            issues.append(('Codex' if src=='codex' else 'Anti-Gravity')+' 部分文件待重试')
        if time.monotonic()-last_publish > 5 or any(job.done() for job in quotas.jobs):
            db.commit()
            publish(len(pending)-idx-1)
            last_publish=time.monotonic()
    if {'app','cli'} & available:
        anti_models.resolve_pending(db, HOME, revisit=reconcile)
    if reconcile and not issues:
        db.execute("INSERT OR REPLACE INTO settings VALUES('full',?)",(int(now),))
    db.commit()
    publish(0)
    # Publish local counts immediately, then each official reply as it arrives.
    for completed in quotas.completions():
        if completed in quotas.jobs:
            publish(0)
    db.close()
    try:
        if not local_only:
            community.client(state_dir)
        status=community.read(state_dir/community.STATUS)
        board=status.get('board') or {}
        if status.get('enabled') and board.get('day')==community.today():
            summary=community.read(snap)
            summary.update(updated=time.time(),leaderboardDay=board['day'],leaderboardRank=board['rank'])
            atomic(snap,summary)
    except (OSError,ValueError,TypeError,KeyError):
        pass

if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('--state',type=Path,default=DEFAULT_STATE)
    parser.add_argument('--scanner',type=Path,default=Path(__file__).resolve().parents[1]/'MacOS/token-scan')
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument('--refresh-quotas', action='store_true', help='Check official quotas now.')
    mode.add_argument('--local-only', action='store_true', help='Read local records and cached quotas without contacting providers or the leaderboard.')
    parser.add_argument('--wait', action='store_true', help='Finish a scheduled full collection even when another sampler is running.')
    args=parser.parse_args()
    collect(args.state, args.scanner, args.refresh_quotas, local_only=args.local_only, wait=args.wait)
