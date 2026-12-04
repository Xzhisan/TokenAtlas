"""Attribute first-party rate snapshots to account-scoped Codex sessions."""
import hashlib
import json
import math
import subprocess
import time
from pathlib import Path
from datetime import datetime

WEEK = 10080
MAX_AGE = 7 * 86400

def timestamp(value):
    if isinstance(value,str):
        try: return datetime.fromisoformat(value.replace('Z','+00:00')).timestamp()
        except (ValueError,OverflowError,OSError): return None
    return value if type(value) in (int,float) and math.isfinite(value) else None

def decode(line):
    try:
        obj=json.loads(line)
        return obj if isinstance(obj,dict) else {}
    except (ValueError,UnicodeError):
        return {}

def header(event,expected):
    data=event.get('payload') or {}
    if event.get('type')!='session_meta' or data.get('id')!=expected:
        return None, None
    born=timestamp(data.get('timestamp') or event.get('timestamp'))
    ids=[data.get('creator_account_id'),data.get('creator_user_id')]
    if data.get('account_scoped') is not True or not all(isinstance(v,str) and v for v in ids):
        return None,born
    return hashlib.sha256(json.dumps(ids,separators=(',',':')).encode()).hexdigest()[:32],born

def observation(event,born):
    p=event.get('payload') or {}
    if event.get('type')!='event_msg' or p.get('type')!='token_count':return None
    at=timestamp(event.get('timestamp'))
    limits=p.get('rate_limits') or {}
    if not at or (born and at<born) or limits.get('limit_id') not in (None,'codex'):return None
    windows={}
    for name in ('primary','secondary'):
        w=limits.get(name) or {}
        minutes=w.get('window_minutes');used=w.get('used_percent')
        if type(minutes) is not int or minutes<=0 or type(used) not in (int,float) or not 0<=used<=100:continue
        reset=timestamp(w.get('resets_at'))
        if reset is not None and reset<=at:continue
        if str(minutes) not in windows or 100-used<windows[str(minutes)]['value']:
            windows[str(minutes)]={'value':100-used,'end':reset or at+min(minutes*60,MAX_AGE)}
    try: credit=float((limits.get('credits') or {}).get('balance'))
    except (ValueError,TypeError,OverflowError): credit=None
    if credit is not None and not math.isfinite(credit):credit=None
    if not windows and credit is None:return None
    return {'at':at,'windows':windows,'credit':credit}

def scan_file(path,stat,scanner):
    expected=path.name.split('.jsonl',1)[0][-36:]
    owner=None
    born=None
    if path.suffix=='.jsonl':
        with path.open('rb') as f:
            owner,born=header(decode(f.readline(2*1024*1024)),expected)
            start=max(0,stat.st_size-512*1024)
            f.seek(start)
            tail=f.read(stat.st_size-start).split(b'\n')[:-1]
            for line in reversed(tail[1:] if start else tail):
                if b'"token_count"' in line[:768]:
                    sample=observation(decode(line),born)
                    if sample:return owner,sample
            if not start:return owner,None
    # Handles compressed rollouts and long tool outputs following the last quota.
    mode='quota-zst' if path.suffix=='.zst' else 'quota-raw'
    latest=None
    with subprocess.Popen([str(scanner),str(path),'0',mode],stdout=subprocess.PIPE) as proc:
        for line in proc.stdout:
            if b'"session_meta"' in line[:160]:
                owner,born=header(decode(line),expected)
            elif b'"token_count"' in line[:768]:
                s=observation(decode(line),born)
                if s and (latest is None or s['at']>=latest['at']):latest=s
        if proc.wait():raise OSError('quota scan failed')
    return owner,latest

def window_name(minutes):
    return {10080:'周',1440:'日',300:'5 小时'}.get(minutes,str(minutes)+' 分钟')

def read(files,state,scanner,load,save,now=None):
    now=time.time() if now is None else now
    dest=state/'codex-quota-index-v1.json'
    cache=load(dest,{})
    slots=cache.get('slots',{}); old_files=cache.get('files',{})
    # Retain a known, unexpired observation if a session is archived or rotated.
    checkpoint={k:v for k,v in cache.get('accounts',{}).items() if 0<=now-v['at']<MAX_AGE}
    entries={}; anonymous=None
    for key,(src,path,stat) in files.items():
        if src!='codex' or stat.st_mtime<now-MAX_AGE:continue
        stamp=[stat.st_ino,stat.st_size,stat.st_mtime_ns]
        old=old_files.get(key)
        if old and old['stamp']==stamp:
            entry=old
        else:
            try:owner,sample=scan_file(path,stat,scanner)
            except (OSError,ValueError,TypeError):continue
            entry={'stamp':stamp,'owner':owner,'sample':sample}
        entries[key]=entry
        sample=entry['sample'];owner=entry['owner']
        if not sample or not 0<=now-sample['at']<MAX_AGE:continue
        if owner:
            if owner not in checkpoint or sample['at']>checkpoint[owner]['at']:checkpoint[owner]=sample
        elif anonymous is None or sample['at']>anonymous['at']:anonymous=sample
    for owner in sorted(checkpoint,key=lambda k:(checkpoint[k]['at'],k)):
        if owner not in slots:slots[owner]=max(slots.values(),default=0)+1
    updated={'files':entries,'accounts':checkpoint,'slots':slots}
    if cache!=updated:save(dest,updated)

    def valid(sample):
        return {int(m):w for m,w in sample['windows'].items() if w['end']>now}
    def detail(sample,windows):
        parts=[f'{window_name(m)}剩余 {w["value"]:g}%' for m,w in sorted(windows.items(),reverse=True)]
        if sample['credit'] is not None:parts.append(f'积分余额 {sample["credit"]:,.2f}')
        return ' · '.join(parts)
    groups={}; wallets=[]
    for owner,sample in sorted(checkpoint.items(),key=lambda item:slots[item[0]]):
        windows=valid(sample);number=slots[owner]
        if not windows:
            if sample['credit'] is not None:
                wallets.append(dict(id='codex/wallet-'+str(number),provider='codex',title=f'账号 {number}',value=sample['credit'],unit='积分',
                                    observed=sample['at'],limit=None,reset=None,note='Codex 积分余额'))
            continue
        duration=WEEK if WEEK in windows else max(windows)
        w=windows[duration]
        groups.setdefault(duration,[]).append(dict(slot=number,value=w['value'],observed=sample['at'],reset=w['end'],note=detail(sample,windows)))
    rows=[]
    for duration,accounts in sorted(groups.items(),key=lambda x:(x[0]!=WEEK,-x[0])):
        period=window_name(duration)
        rows.append(dict(id=f'codex/accounts-{duration}',provider='codex',title='Codex' if duration==WEEK else 'Codex '+period,
                         value=sum(a['value'] for a in accounts),unit='%',limit=100*len(accounts),observed=max(a['observed'] for a in accounts),
                         reset=max(a['reset'] for a in accounts),note=period+'额度，每个账号满额为 100%',accounts=accounts))
    if rows or wallets:return rows+wallets
    # Legacy rollouts without a scoped identity can supply a single estimate only.
    if anonymous:
        windows=valid(anonymous)
        if windows:
            duration=WEEK if WEEK in windows else max(windows);w=windows[duration]
            return [dict(id='codex/shared',provider='codex',title='Codex',value=w['value'],unit='%',limit=100,
                         observed=anonymous['at'],reset=w['end'],note='账号未区分 · '+detail(anonymous,windows))]
        if anonymous['credit'] is not None:
            return [dict(id='codex/wallet',provider='codex',title='Codex',value=anonymous['credit'],unit='积分',
                         observed=anonymous['at'],reset=None,limit=None,note='账号未区分')]
    return []
