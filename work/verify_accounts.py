"""Regression checks covering shared-desktop quota identity, histories, and expiry."""
import argparse
import datetime as dt
import json
import os
import sys
import tempfile
import time
import uuid
from pathlib import Path

sys.path.insert(0,str(Path(__file__).parent/'src'))
import codex_quota
import providers

base=Path(__file__).resolve().parent
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--scanner', type=Path, default=base / 'build/token-scan')
scanner = parser.parse_args().scanner.resolve()
if not scanner.is_file():
    parser.error('Build the scanner with python3 work/deploy.py or pass --scanner.')

def zstd_frame(data):
    # A single-segment Zstandard frame containing one RFC 8878 raw last block.
    assert 0 < len(data) <= 128 * 1024
    return (bytes.fromhex('28 b5 2f fd a0') + len(data).to_bytes(4, 'little')
            + (len(data) * 8 + 1).to_bytes(3, 'little') + data)

def iso(ts):
    return dt.datetime.fromtimestamp(ts,dt.timezone.utc).isoformat()

with tempfile.TemporaryDirectory() as temp:
    state=Path(temp); clock=int(time.time());files={}
    def log(owner,value,at,reset,mins=10080,zipped=False,scoped=True,padding=False):
        thread=str(uuid.uuid4())
        def encode(obj):return (json.dumps(obj)+'\n').encode()
        head=encode({'type':'session_meta','payload':{'id':thread,'timestamp':iso(at-10),'account_scoped':scoped,
                     'creator_account_id':'workspace','creator_user_id':owner}})
        event=encode({'type':'event_msg','timestamp':iso(at),'payload':{'type':'token_count','rate_limits':
                     {'limit_id':'codex','primary':{'used_percent':100-value,'window_minutes':mins,'resets_at':reset}}}})
        raw=head+event
        if padding:raw+=encode({'type':'tool','payload':'x'*600000})
        path=state/('rollout-test-'+thread+'.jsonl')
        if zipped:
            path=Path(str(path)+'.zst')
            raw=zstd_frame(raw)
        path.write_bytes(raw);os.utime(path,(at,at))
        files[thread]=('codex',path,path.stat())
    def read(t=clock):return codex_quota.read(files,state,scanner,providers.load,providers.atomic_import,t)
    log('A',34,clock-100,clock+4000)
    for i in range(27):log('B',100,clock-80+i,clock+500,zipped=i==26)
    log('C',100,clock-40,clock+1200,padding=True)
    log('?',100,clock-5,clock+4000,scoped=False)
    single=read();assert len(single)==1
    r=single[0];assert (r['value'],r['limit'])==(234,300)
    assert [a['value'] for a in r['accounts']]==[34,100,100]
    assert [a['slot'] for a in r['accounts']]==[1,2,3]
    assert read()==single
    log('A',0,clock-1,clock+4000)
    assert read()[0]['value']==200
    log('D',80,clock-1,clock+2000,mins=300)
    log('A',99,clock,clock+600,mins=300)
    groups=read();assert [(r['value'],r['limit']) for r in groups]==[(200,300)]
    a=next(a for a in groups[0]['accounts'] if a['slot']==1)
    assert a['value']==0 and a['observed']==clock-1 and a['reset']==clock+4000
    after=read(clock+550)
    assert [a['slot'] for a in after[0]['accounts']]==[1,3] and after[0]['value']==100
    assert read(clock+4100)==[]
    print('Verified 3 accounts, 27 sessions for one owner, scoped and legacy records, compressed and long logs, zero, expiry, stable slots, disjoint windows and repeat reads.')
