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

def limit_ring(provider,key,title,windows,at,credit=None,as_of=None):
    current=time.time() if as_of is None else as_of
    valid=[(name,p,r) for name,p,r in windows if p is not None and 0<=p<=100 and (not r or r>current)]
    if not valid:return None
    name,p,reset=min(valid,key=lambda w:w[1])
    note=' · '.join(f'{s}剩余 {v:.1f}%' for s,v,_ in valid)
    if credit is not None:note+=f' · 积分余额 {credit:,.2f}'
    return ring(provider,key,title,p,'%',at,100,reset,note)

def ag_quota(home):
    exe=home/'.local/bin/agy'
    if not exe.is_file():return None
    try:
        r=subprocess.run([str(exe),'usage','--json'],cwd=str(home),stdin=subprocess.DEVNULL,stdout=subprocess.PIPE,stderr=subprocess.DEVNULL,timeout=15)
        if r.returncode:return None
        obj=json.loads(r.stdout); groups=obj.get('command',{}).get('data',{}).get('groups')
        if not isinstance(groups,list):return None
        rows=[]; now=time.time()
        for g in groups:
            windows=[]; names=[]
            for bucket in g.get('buckets',[]):
                if bucket.get('disabled'):continue
                key=str(bucket.get('id') or bucket.get('bucket_id') or bucket.get('bucketId') or '')
                frac=number(bucket.get('remaining_fraction',bucket.get('remainingFraction')))
                if frac is None:continue
                names.append(key);reset=epoch(bucket.get('reset_time',bucket.get('resetTime')))
                windows.append(('周' if 'week' in key else '5 小时' if '5h' in key else key,100*frac,reset))
            group=str(g.get('id') or g.get('group_id') or g.get('groupId') or (names[0].rsplit('-',1)[0] if names else ''))
            label=g.get('display_name') or g.get('displayName') or g.get('name') or group
            short='Gemini' if 'gemini' in group.lower() else '第三方模型' if group.startswith('3p') else str(label)
            entry=limit_ring('anti',group,short,windows,now)
            if entry:
                entry['note']='Anti-Gravity · '+str(label)+' · '+entry['note']
                rows.append(entry)
        return rows
    except (OSError,ValueError,AttributeError,subprocess.TimeoutExpired):return None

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

def devin_cached(home):
    root=home/'Library/Application Support/Devin/User/globalStorage'
    out=[]
    for path in [root/'state.vscdb',root/'state.vscdb.backup']:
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

def cursor_local(home):
    path=home/'Library/Application Support/Cursor/User/globalStorage/state.vscdb'
    if not path.is_file():return {},{}
    days=collections.defaultdict(collections.Counter);seen={}; recorded=0;active=collections.Counter()
    try:
        db=db_read(path)
        for key,value in db.execute("select key,value from cursorDiskKV where key like 'bubbleId:%'"):
            try:
                j=json.loads(value)
                if j.get('type')!=2:continue
                recorded+=1; at=epoch(j.get('createdAt'));t=j.get('tokenCount') or {}
                n=sum(int(t.get(k) or 0) for k in ('inputTokens','outputTokens'))
                if at:active[datekey(at)]+=1
                if n<=0 or not at:continue
                ident=j.get('modelCallId') or key
                model=(j.get('modelInfo') or {}).get('modelName') or 'unknown'
                if ident not in seen or n>seen[ident][2]:seen[ident]=(datekey(at),model,n)
            except (ValueError,TypeError,AttributeError):continue
        db.close()
        for d,m,n in seen.values():days[d][m]+=n
        return dict(days),{'cursorAssistantRows':recorded,'cursorMeteredCalls':len(seen),'cursorActiveDates':sorted(active)}
    except (sqlite3.Error,OSError):return {},{}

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

def read_sources(state,home,files,scanner=None):
    import codex_quota
    scanner=scanner or Path(__file__).resolve().parents[1]/"MacOS/token-scan"
    root=state/'providers';root.mkdir(exist_ok=True)
    import_downloads(state,home)
    cachefile=state/'quota-cache-v1.json';cache=load(cachefile,{})
    now=time.time(); balances={}; extra={};issues=[]
    def merge(rows):
        for r in rows or []:
            if r and ((r['id'] not in balances) or r['observed']>balances[r['id']]['observed']):balances[r['id']]=r
    native_devin=devin_cached(home)
    merge(codex_quota.read(files,state,scanner,load,atomic_import)); merge(native_devin)
    if now-cache.get('attempt',0)>=900:
        new=ag_quota(home);cache['attempt']=now
        if new is not None:cache['anti']=new
        tmp=cachefile.with_suffix('.tmp');tmp.write_text(json.dumps(cache));tmp.replace(cachefile)
    merge(cache.get('anti',[]))
    cursor_db=home/'Library/Application Support/Cursor/User/globalStorage/state.vscdb'
    stamp=[]
    for part in (cursor_db,Path(str(cursor_db)+'-wal')):
        try:
            st=part.stat();stamp.append([st.st_size,st.st_mtime_ns])
        except OSError:stamp.append(None)
    checkpoint=state/'cursor-local-cache.json'
    saved=load(checkpoint,{})
    if saved.get('stamp')==stamp:
        cursor,metrics=saved['days'],saved['metrics']
    else:
        cursor,metrics=cursor_local(home)
        if metrics:
            atomic_import(checkpoint,{'stamp':stamp,'days':cursor,'metrics':metrics})
    if cursor:extra['cursor']=cursor
    for provider in PROVIDERS:
        p=root/(provider+'.json')
        if not p.exists():continue
        obj=load(p,None)
        if not isinstance(obj,dict) or obj.get('version')!=1 or obj.get('provider')!=provider:
            issues.append(provider+' 接口格式无效');continue
        if provider=='cursor' and isinstance(obj.get('costUSD'),dict):metrics['cursorCostUSD']=obj['costUSD']
        raw=obj.get('balances',[])
        if isinstance(raw,list):merge(norm_quota(provider,r) for r in raw)
        else:issues.append(provider+' 额度字段无效')
        if provider not in ('codex','anti'):
            extra.setdefault(provider,{}).update(import_days(obj.get('days',{})))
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
    # Hide expired windows. Older still-valid samples carry their observation time in the UI.
    return {'balances':[r for r in balances.values() if (not r['reset'] or r['reset']>now) and (r['reset'] or now-r['observed']<7*86400)],
            'extraDays':extra,'sourceMetrics':metrics,'adapterIssues':issues}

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
        if parsed!=rows or (provider in ('codex','anti') and parsed):raise ValueError('逐日数值无效，或会与原生采集重复')
        obj={'version':1,'provider':provider,'balances':raw,'days':parsed};dest=root/(provider+'.json')
    atomic_import(dest,obj)

if __name__=='__main__':
    import sys
    try:install_export(Path(sys.argv[1]),Path(sys.argv[2]))
    except (ValueError,OSError,TypeError,KeyError,sqlite3.Error,OverflowError) as e:
        print('无法导入：请核对文件格式和数据字段。',file=sys.stderr);sys.exit(1)
