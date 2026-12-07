"""Adapters for measured usage and quota snapshots. Imported daily buckets are absolute totals."""
import collections
import csv
import datetime as dt
import hashlib
import json
import math
import os
import plistlib
from pathlib import Path
import sqlite3
import subprocess
import time

UTC8 = dt.timezone(dt.timedelta(hours=8))
PROVIDERS = ('codex','anti','devin','cursor','deepseek','claude','gemini','openai','grok','kimi','qwen')
MAX_COUNT=10**15

def load(path, fallback):
    try:
        return json.loads(path.read_bytes())
    except (OSError,ValueError):
        return fallback

def number(x):
    if x is None or isinstance(x,bool): return None
    try:
        n=float(x)
        return n if math.isfinite(n) else None
    except (ValueError,TypeError,OverflowError): return None

def epoch(x):
    if isinstance(x,(int,float)): return x/1000 if x>10**11 else x
    if isinstance(x,str):
        try:return dt.datetime.fromisoformat(x.replace('Z','+00:00')).timestamp()
        except ValueError:pass
    return None

def datekey(ts):
    return dt.datetime.fromtimestamp(ts,UTC8).date().isoformat()

def ring(provider,key,label,left,unit,at,limit=None,reset=None,note=''):
    n,maximum=number(left),number(limit)
    if n is None or at is None or at<=0 or at>time.time()+300: return None
    if unit=='%' and not 0<=n<=100: return None
    if maximum is not None and (maximum<=0 or n>maximum):maximum=None
    return dict(id=provider+'/'+key,provider=provider,title=label,value=n,unit=unit,observed=float(at),
                limit=maximum,reset=reset if reset and reset>0 else None,note=note)

WEEK_LABELS = ('周', '本周')

def week_window(windows):
    return next((w for w in windows if w.get('label') in WEEK_LABELS
                 and number(w.get('value')) is not None and 0 <= float(w['value']) <= 100), None)

def weekly_balance(row):
    """Use the original sample's weekly amount and deadline, including on cache-only reads."""
    if not row or row.get('unit') != '%' or row.get('provider') not in ('codex', 'anti', 'devin'):
        return row
    if row['id'] == 'codex/accounts-10080':
        return dict(row, primaryWindow='周')
    win = week_window(row.get('windows') or [])
    if win:
        return dict(row, primaryWindow=win['label'], value=win['value'], reset=win.get('reset'))
    if row.get('primaryWindow') in WEEK_LABELS:
        return row
    if ('primaryWindow' in row or 'windows' in row or row['id'].startswith('codex/accounts-')
            or row['id'] in ('codex/shared', 'anti/gemini', 'anti/3p', 'devin/plan')):
        return None
    return row  # A separately imported balance need not represent a time window.

def limit_ring(provider,key,title,windows,at,credit=None,as_of=None):
    current=time.time() if as_of is None else as_of
    valid=[(name,p,r) for name,p,r in windows if p is not None and 0<=p<=100 and (not r or r>current)]
    periods = [dict(label=s, value=v, reset=r) for s, v, r in valid]
    week = week_window(periods)
    if week is None: return None
    note=' · '.join(f'{s}剩余 {v:.1f}%' for s,v,_ in valid)
    if credit is not None:note+=f' · 积分余额 {credit:,.2f}'
    item = ring(provider,key,title,week['value'],'%',at,100,week['reset'],note)
    if item:
        item['primaryWindow'] = week['label']
        item['windows'] = periods
    return item

def ag_quota_rows(payload):
    groups = payload.get('command', {}).get('data', {}).get('groups')
    if not isinstance(groups, list) or not groups:
        raise ValueError('missing quota groups')
    rows = []
    observed = time.time()
    for group in groups:
        windows, names = [], []
        buckets = group.get('buckets')
        if not isinstance(buckets, list) or not buckets:
            raise ValueError('missing quota windows')
        for bucket in buckets:
            if bucket.get('disabled'):
                continue
            key = bucket.get('id') or bucket.get('bucket_id') or bucket.get('bucketId') or ''
            fraction = number(bucket.get('remaining_fraction', bucket.get('remainingFraction')))
            if not key or fraction is None or not 0 <= fraction <= 1:
                raise ValueError('unmeasured quota window')
            names.append(key)
            reset = epoch(bucket.get('reset_time', bucket.get('resetTime')))
            period = '周' if 'week' in key.lower() else '5 小时' if '5h' in key.lower() else key
            windows.append((period, 100 * fraction, reset))
        if not names:
            continue
        key = group.get('id') or group.get('group_id') or group.get('groupId') or names[0].rsplit('-', 1)[0]
        label = group.get('display_name') or group.get('displayName') or group.get('name') or key
        short = 'Gemini' if 'gemini' in key.lower() else '第三方模型' if key.startswith('3p') else label
        entry = limit_ring('anti', key, short, windows, observed)
        if entry:
            entry['note'] = 'Anti-Gravity · ' + label + ' · ' + entry['note']
            rows.append(entry)
    return rows

def db_read(path):
    try:
        db=sqlite3.connect(path.as_uri()+'?mode=ro',uri=True,timeout=1)
        db.execute('select count(*) from sqlite_master').fetchone()
        return db
    except sqlite3.Error:
        # A checkpointed database without shm may be opened immutable. Never ignore a live WAL.
        wal=Path(str(path)+'-wal')
        if wal.exists() and wal.stat().st_size:raise
        return sqlite3.connect(path.as_uri()+'?mode=ro&immutable=1',uri=True)

def devin_cached(home, databases=None):
    root=home/'Library/Application Support/Devin/User/globalStorage'
    out=[]
    for path in databases if databases is not None else [root/'state.vscdb',root/'state.vscdb.backup']:
        if not path.is_file():continue
        try:
            db=db_read(path)
            with db:
                rows=db.execute("select value from ItemTable where key like 'windsurf.reactSettings.cachedPlanInfoData:%'").fetchall()
            db.close()
            if len(rows)!=1:continue
            j=json.loads(rows[0][0]);q=j.get('quota',{});at=path.stat().st_mtime
            w=[]
            for key,label in [('daily','当天'),('weekly','本周')]:
                if not q.get('hide'+key.title()+'Quota',False):
                    w.append((label,number(q.get(key+'RemainingPercent')),epoch(q.get(key+'ResetAtUnix'))))
            r=limit_ring('devin','plan','Devin',w,at,as_of=at)
            if r:
                r['note']='套餐本机缓存（文件时间） · '+r['note']
                out.append(r)
        except (sqlite3.Error,OSError,ValueError,TypeError,AttributeError):pass
    return out

def import_days(obj):
    result={}
    if not isinstance(obj,dict):return result
    for day,models in obj.items():
        try:
            if dt.date.fromisoformat(day).isoformat()!=day or not isinstance(models,dict):continue
        except (TypeError,ValueError):continue
        counts={k:v for k,v in models.items() if isinstance(k,str) and 0<len(k)<=100 and type(v) is int and 0<=v<=MAX_COUNT}
        if counts and len(counts)<=200:result[day]=counts
    return result if sum(sum(d.values()) for d in result.values())<10**17 else {}

def norm_quota(source,row):
    if not isinstance(row,dict):return None
    key=row.get('id');title=row.get('title');unit=row.get('unit')
    if not all(isinstance(v,str) and 0<len(v)<=60 for v in (key,title,unit)):return None
    return ring(source,key,title,row.get('remaining'),unit,epoch(row.get('observedAt')),
                100 if unit=='%' else row.get('limit'),epoch(row.get('expiresAt')),str(row.get('note',''))[:240])

def source_key(path):
    return hashlib.sha256(os.fsencode(path.resolve())).hexdigest()


def cursor_stamp(path):
    values = []
    for part in (path, Path(str(path)+'-wal')):
        try:
            st=part.stat()
            values.append([st.st_dev, st.st_ino, st.st_size, st.st_mtime_ns])
        except FileNotFoundError:
            values.append(None)
    return json.dumps(values, separators=(',',':'))


def cursor_records(path):
    from contextlib import closing
    with closing(db_read(path)) as db:
        for key,value in db.execute("select key,value from cursorDiskKV where key like 'bubbleId:%'"):
            try:
                row=json.loads(value)
                if row.get('type') != 2:
                    continue
                at=epoch(row.get('createdAt'))
                if not at:
                    continue
                day=datekey(at)
                ident=row.get('modelCallId') or key
                tokens=row.get('tokenCount') or {}
                count=sum(int(tokens.get(k) or 0) for k in ('inputTokens','outputTokens'))
                model=(row.get('modelInfo') or {}).get('modelName') or 'unknown'
                if not isinstance(ident,str) or not isinstance(model,str) or not 0 <= count <= MAX_COUNT:
                    continue
                call=hashlib.sha256(ident.encode()).digest()
                yield call,day,model,count
            except (ValueError,TypeError,AttributeError,OverflowError,OSError):
                continue


def cursor_local(home, databases=None, *, state=None):
    """Keep measured calls across profile removal and deduplicate copies by original call ID."""
    from contextlib import closing
    paths = databases if databases is not None else [home/'Library/Application Support/Cursor/User/globalStorage/state.vscdb']
    paths = [p for p in paths if p.is_file()]
    cache = state/'cursor-measurements.sqlite' if state else ':memory:'
    legacy = load(state/'cursor-local-cache.json',{}) if state else {}
    if not paths and (state is None or not cache.is_file()):
        return legacy.get('days',{}), dict(legacy.get('metrics',{}))
    with closing(sqlite3.connect(cache)) as index, index:
        index.execute('CREATE TABLE IF NOT EXISTS sources (source TEXT PRIMARY KEY, stamp TEXT NOT NULL) WITHOUT ROWID')
        index.execute('CREATE TABLE IF NOT EXISTS calls (id BLOB PRIMARY KEY, day TEXT NOT NULL, model TEXT NOT NULL, tokens INTEGER NOT NULL) WITHOUT ROWID')
        index.execute('CREATE TABLE IF NOT EXISTS projection (key INTEGER PRIMARY KEY, data TEXT NOT NULL)')
        index.execute('BEGIN IMMEDIATE')
        previous=dict(index.execute('SELECT source,stamp FROM sources'))
        dirty=False
        for path in paths:
            try:
                source=source_key(path)
                stamp=cursor_stamp(path)
                if previous.get(source)==stamp:
                    continue
                index.execute('SAVEPOINT profile')
                try:
                    index.executemany('''INSERT INTO calls VALUES(?,?,?,?)
                        ON CONFLICT(id) DO UPDATE SET day=excluded.day, model=excluded.model, tokens=excluded.tokens
                        WHERE excluded.tokens > calls.tokens''',cursor_records(path))
                    if cursor_stamp(path)!=stamp:
                        raise OSError('profile changed during read')
                    index.execute('INSERT OR REPLACE INTO sources VALUES(?,?)',(source,stamp))
                except BaseException:
                    index.execute('ROLLBACK TO profile')
                    raise
                finally:
                    index.execute('RELEASE profile')
                dirty=True
            except (OSError,sqlite3.Error):
                # Profile rotation, temporary locks and read errors retain earlier measurements.
                continue
        saved=index.execute('SELECT data FROM projection WHERE key=1').fetchone()
        if saved and not dirty:
            days,metrics=json.loads(saved[0])
        else:
            days={}
            for day, model, total in index.execute('SELECT day,model,SUM(tokens) FROM calls WHERE tokens>0 GROUP BY day,model'):
                days.setdefault(day,{})[model]=total
            rows,metered=index.execute('SELECT count(*),count(CASE WHEN tokens>0 THEN 1 END) FROM calls').fetchone()
            active=[r[0] for r in index.execute('SELECT DISTINCT day FROM calls ORDER BY day')]
            metrics={'cursorAssistantRows':rows,'cursorMeteredCalls':metered,'cursorActiveDates':active}
            index.execute('INSERT OR REPLACE INTO projection VALUES(1,?)',(json.dumps([days,metrics]),))

    # Legacy caches store whole-day totals without event identities. Until old profiles
    # can be indexed, use the larger complete observation for that day, never add both.
    for day, models in legacy.get('days',{}).items():
        if sum(models.values()) > sum(days.get(day,{}).values()):
            days[day]=models
    old_metrics=legacy.get('metrics',{})
    metrics['cursorActiveDates']=sorted(set(metrics['cursorActiveDates']) | set(old_metrics.get('cursorActiveDates',[])))
    for key in ('cursorAssistantRows','cursorMeteredCalls'):
        metrics[key]=max(metrics[key],old_metrics.get(key,0))
    return days,metrics


def cursor_csv(path):
    events=collections.Counter()
    with path.open(encoding='utf-8-sig',newline='') as f:
        rd=csv.DictReader(f)
        if not {'Date','Model','Total Tokens'}<=set(rd.fieldnames or []):raise ValueError('缺少 Cursor CSV 的 Date、Model 或 Total Tokens 列')
        for r in rd:
            at=epoch(r['Date'])
            count=r['Total Tokens']
            if count is None or not count.strip():raise ValueError('缺少 Token 数')
            n=int(count.replace(',',''))
            model=r['Model'] or 'unknown'
            if at is None or n<0 or n>MAX_COUNT or len(model)>100:raise ValueError('Cursor CSV 包含无效数据')
            cost=number((r.get('Cost') or '').strip().replace('$','').replace(',',''))
            micros=round(cost*1000000) if cost is not None and 0<=cost<=1000000 else None
            # Normalized event identity excludes mutable display fields such as cost and plan.
            events[round(at*1000000),model,n,micros]+=1
    return events

def merge_cursor_export(path,state,root):
    events=cursor_csv(path)
    if not events:raise ValueError('没有可导入的用量行')
    with sqlite3.connect(state/'cursor-imports.sqlite',timeout=15) as db:
        db.execute('CREATE TABLE IF NOT EXISTS events(ts INTEGER,model TEXT,tokens INTEGER,cost INTEGER,qty INTEGER,PRIMARY KEY(ts,model,tokens))')
        grouped={}
        for (stamp,model,n,cost),qty in events.items():
            key=(stamp,model,n)
            old_cost,old_qty=grouped.get(key,(None,0))
            grouped[key]=(cost if cost is not None else old_cost,qty+old_qty)
        db.execute('BEGIN IMMEDIATE')
        db.executemany('INSERT INTO events VALUES(?,?,?,?,?) ON CONFLICT(ts,model,tokens) DO UPDATE SET cost=coalesce(excluded.cost,cost),qty=max(qty,excluded.qty)',
                       [(stamp,model,n,cost,qty) for (stamp,model,n),(cost,qty) in grouped.items()])
        days=collections.defaultdict(collections.Counter);costs=collections.Counter()
        for stamp,model,n,cost,qty in db.execute('SELECT ts,model,tokens,cost,qty FROM events'):
            day=datekey(stamp/1000000)
            days[day][model]+=n*qty
            if cost is not None:costs[day]+=cost*qty
        if import_days(dict(days))!=dict(days):raise ValueError('Token 总量超出范围')
        dest=root/'cursor.json'
        obj=load(dest,{'version':1,'provider':'cursor','days':{}})
        obj.setdefault('days',{}).update(days)
        obj['costUSD']={day:value/1000000 for day,value in costs.items()}
        atomic_import(dest,obj)

def atomic_import(dest,obj):
    import tempfile
    with tempfile.NamedTemporaryFile('w',dir=dest.parent,delete=False) as f:
        json.dump(obj,f);tmp=Path(f.name)
    tmp.replace(dest)

def import_downloads(state,home):
    if (state/'cursor-auto-off').exists():return
    records_file=state/'cursor-export-files.json'
    seen=load(records_file,{})
    try:paths=(home/'Downloads').glob('*.csv')
    except OSError:return
    changed=False
    try:
        for path in paths:
            title=path.name.lower()
            candidate=title.startswith(('usage-events','usage_events','cursor-usage','cursor_usage','export-usage-events'))
            if not candidate and hasattr(os,'getxattr'):
                try:
                    where=plistlib.loads(os.getxattr(path,'com.apple.metadata:kMDItemWhereFroms'))
                    candidate=any(isinstance(u,str) and u.startswith('https://cursor.com/api/dashboard/export-usage-events-csv?') for u in where)
                except (OSError,ValueError,plistlib.InvalidFileException):pass
            if not candidate:continue
            try:
                stat=path.stat()
                stamp=[stat.st_size,stat.st_mtime_ns]
                if seen.get(path.name)==stamp:continue
                install_export(path,state)
                seen[path.name]=stamp;changed=True
            except (ValueError,OSError,TypeError,KeyError,OverflowError,sqlite3.Error):continue
    except OSError:return
    if changed:atomic_import(records_file,seen)

def previous_imports(state):
    """Migrate a missing legacy export only if its published totals have one known origin."""
    old=load(state/'summary.json',{})
    if 'lastActivityDays' in old or old.get('remaining') != 0:
        return {}
    result={}
    for provider,days in (old.get('extraDays') or {}).items():
        if provider not in PROVIDERS or import_days(days) != days or not days:
            continue
        paths=[Path(p) for p in old.get('sourceDiscovery',{}).get(provider,{}).get('paths',[])]
        files=[p for p in paths if p.suffix.lower()=='.json']
        if len(files)!=1:
            continue
        # These three native adapters could have supplied some rows: a mixed
        # aggregate cannot safely be reconstructed as an export.
        if provider in ('claude','gemini','cursor') and any(
                p not in files and p.suffix.lower()!='.app' for p in paths):
            continue
        result[provider]={source_key(files[0]):days}
    return result


def read_sources(state,home,files,scanner=None,quota_cache=None, *, sources=None, native_days=None, evidence=None, legacy_imports=None):
    import codex_quota
    import quota_history
    scanner=scanner or Path(__file__).resolve().parents[1]/"MacOS/token-scan"
    root=state/'providers';root.mkdir(exist_ok=True)
    import_downloads(state,home)
    cache = quota_cache if quota_cache is not None else load(state/'quota-cache-v1.json', {})
    now=time.time(); balances={}; extra={};issues=[]
    def merge(rows):
        for raw in rows or []:
            r = weekly_balance(raw)
            if r and ((r['id'] not in balances) or r['observed']>balances[r['id']]['observed']):balances[r['id']]=r
    detected = {p:list(paths) for p,paths in (evidence or {}).items()}
    native_devin = devin_cached(home, sources.ides['devin'] if sources else None)
    quota_keys = (sources.codex_quota_homes if sources else {}) or {'codex':None}
    official = [cache[k] for k in quota_keys if cache.get(k)]
    if (sources is None or any(entry[0] == 'codex' for entry in files.values()) or official
            or (state/'codex-quota-index-v1.json').is_file()):
        merge(codex_quota.read(files,state,scanner,load,atomic_import,live=official))
    merge(native_devin)
    merge(cache.get('anti',[]))
    for name, label in (('anti', 'Antigravity'), ('codex', 'Codex')):
        if sources is not None and name not in sources.remote:
            continue
        for key in (quota_keys if name == 'codex' else [name]):
            error = cache.get('checks', {}).get(key, {}).get('error')
            if error and f'{label} 额度 · {error}' not in issues:
                issues.append(f'{label} 额度 · {error}')
    dbs = sources.ides['cursor'] if sources else [home/'Library/Application Support/Cursor/User/globalStorage/state.vscdb']
    cursor,metrics=cursor_local(home,dbs,state=state)
    native = dict(native_days or {})
    if cursor:
        native['cursor'] = cursor

    if sources:
        # Explicit CSVs use the same event-level de-duplication as Downloads and manual import.
        ledger = state/'cursor-custom-exports.json'
        stamps = load(ledger,{})
        for csv_path in sources.imports.get('cursor', []):
            if csv_path.suffix.lower() != '.csv':
                continue
            try:
                stat=csv_path.stat()
                version=[stat.st_size,stat.st_mtime_ns]
                if stamps.get(str(csv_path)) != version:
                    install_export(csv_path,state)
                    stamps[str(csv_path)] = version
                    atomic_import(ledger,stamps)
                detected.setdefault('cursor',[]).append(str(csv_path))
            except (ValueError,OSError,TypeError,KeyError,OverflowError,sqlite3.Error):
                issues.append('Cursor CSV 数据无效')

    imports = {}
    retained_path = state/'provider-day-snapshots.json'
    retained = load(retained_path,None)
    changed = False
    if retained is None:
        retained = legacy_imports or {}
        changed = bool(retained)
    for provider in PROVIDERS:
        registered = root/(provider+'.json')
        selected = sources.imports.get(provider, []) if sources else []
        for p in dict.fromkeys([registered, *selected]):
            if not p.is_file() or p.suffix.lower() != '.json':
                continue
            obj=load(p,None)
            if not isinstance(obj,dict) or obj.get('version')!=1 or obj.get('provider')!=provider:
                if p == registered or p.name == provider+'.json':
                    issues.append(provider+' 接口格式无效')
                continue
            detected.setdefault(provider,[]).append(str(p))
            if provider=='cursor' and isinstance(obj.get('costUSD'),dict):
                metrics['cursorCostUSD']=obj['costUSD']
            raw=obj.get('balances',[])
            if isinstance(raw,list):merge(norm_quota(provider,r) for r in raw)
            else:issues.append(provider+' 额度字段无效')
            raw_days = obj.get('days',{})
            day_snapshot = import_days(raw_days)
            if day_snapshot != raw_days:
                issues.append(provider+' 用量字段无效')
                continue
            identity = source_key(p)
            history = retained.get(provider,{})
            if history.get(identity) != day_snapshot and (day_snapshot or identity in history):
                retained.setdefault(provider,{})[identity] = day_snapshot
                changed = True
        # Absolute exports can overlap. Keep a single complete model map per day in
        # registration/configuration order, including a temporarily unavailable file.
        history = retained.get(provider,{})
        if history:
            candidates = [registered]
            for custom in sources.custom.get(provider,[]) if sources else []:
                candidates.extend((custom, custom/(provider+'.json')))
            order = list(dict.fromkeys([*(source_key(p) for p in candidates), *history]))
            for identity in order:
                for day, counts in history.get(identity,{}).items():
                    imports.setdefault(provider,{}).setdefault(day,counts)
    if changed:
        atomic_import(retained_path,retained)
    for provider in (set(native) | set(imports)) - {'codex','anti'}:
        # Cursor's local database often meters only a subset of calls. Its official
        # export has always supplied the authoritative absolute total for that day.
        if provider == 'cursor':
            days = dict(native.get(provider,{}))
            days.update(imports.get(provider,{}))
        else:
            days = dict(imports.get(provider,{}))
            days.update(native.get(provider,{}))
        if days:
            extra[provider] = days
    native_imports = {p:imports[p] for p in ('codex','anti') if p in imports}
    sample_file=state/'quota-observations.json'
    history=load(sample_file,{})
    for item in list(native_devin)+list(balances.values()):
        day=datekey(item['observed'])
        bucket=history.setdefault(day,{})
        old=bucket.get(item['id'])
        if not old or old['observed']<=item['observed']:bucket[item['id']]=item
    keep={d:history[d] for d in sorted(history)[-400:]}
    if load(sample_file,None)!=keep:
        tmp=sample_file.with_suffix('.tmp');tmp.write_text(json.dumps(keep));tmp.replace(sample_file)
    tracks = quota_history.record(state, balances.values(), keep, now, load, atomic_import)
    live = [r for r in balances.values() if (not r['reset'] or r['reset']>now) and (r['reset'] or now-r['observed']<7*86400)]
    active = {r['id'] for r in live}
    expired = {}
    for day in sorted(keep):
        for key,old_row in keep[day].items():
            row = weekly_balance(old_row)
            if row and key not in active and row['unit']=='%':
                expired[key] = row
    return {'balances':live, 'expiredBalances':list(expired.values()), 'quotaTracks':tracks,
            'extraDays':extra,'sourceMetrics':metrics,'adapterIssues':issues,
            'nativeDayImports':native_imports,'detectedPaths':detected}

def install_export(path,state):
    root=state/'providers';root.mkdir(parents=True,exist_ok=True)
    if path.stat().st_size>100*1024*1024:raise ValueError('文件过大')
    if path.suffix.lower()=='.csv':
        return merge_cursor_export(path,state,root)
    else:
        obj=json.loads(path.read_bytes())
        if not isinstance(obj,dict) or obj.get('version')!=1 or obj.get('provider') not in PROVIDERS:raise ValueError('接口版本或提供方不匹配')
        provider=obj['provider'];raw=obj.get('balances',[]);rows=obj.get('days',{})
        if not isinstance(raw,list) or any(norm_quota(provider,r) is None for r in raw):raise ValueError('额度字段无效')
        parsed=import_days(rows)
        if parsed!=rows:raise ValueError('逐日数值无效')
        obj={'version':1,'provider':provider,'balances':raw,'days':parsed};dest=root/(provider+'.json')
    atomic_import(dest,obj)

if __name__=='__main__':
    import sys
    try:install_export(Path(sys.argv[1]),Path(sys.argv[2]))
    except (ValueError,OSError,TypeError,KeyError,sqlite3.Error,OverflowError) as e:
        print('无法导入：请核对文件格式和数据字段。',file=sys.stderr);sys.exit(1)
