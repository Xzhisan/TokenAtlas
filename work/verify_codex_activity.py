"""Cross-day, replay and late arrival checks for per-sampling-event coverage."""
from contextlib import closing
from datetime import datetime
import json
from pathlib import Path
import sqlite3
import sys
from tempfile import TemporaryDirectory
from uuid import uuid4

sys.path.insert(0, str(Path(__file__).parent / 'src'))
from codex_activity import matched_samples, pending
from collect import codex
from providers import UTC8


def epoch(value):
    return int(datetime.fromisoformat(value).replace(tzinfo=UTC8).timestamp())


def diag(thread, stamp, turn, ns=0):
    return thread, stamp, ns, 'codex_core::session::turn', (
        f'turn model=gpt-6.2-sol span=x: post sampling token usage turn_id={turn} total_usage_tokens=9999999')


def append_meter(path, stamp, turn, total):
    when = datetime.fromtimestamp(stamp, UTC8).isoformat()
    context = dict(timestamp=when, type='turn_context', payload={'turn_id':turn,'model':'gpt-6.2-sol'})
    meter = dict(timestamp=when, type='event_msg', payload={'type':'token_count','info':{
        'total_token_usage':{'total_tokens':total}, 'last_token_usage':{'total_tokens':7}}})
    with path.open('ab') as out:
        for obj in (context, meter, meter):
            out.write((json.dumps(obj)+'\n').encode())


with TemporaryDirectory() as tmp, closing(sqlite3.connect(':memory:')) as index:
    root = Path(tmp)
    t = epoch('2026-12-08T00:00:00')
    thread, other, previous, a, b, c, unknown = (str(uuid4()) for _ in range(7))
    source = root/'logs_2.sqlite'
    with closing(sqlite3.connect(source)) as logs:
        logs.execute('CREATE TABLE logs(thread_id TEXT,ts INTEGER,ts_nanos INTEGER,target TEXT,feedback_log_body TEXT)')
        logs.execute('CREATE INDEX idx_logs_ts ON logs(ts)')
        rows = [diag(thread,t-30,previous), diag(thread,t+20,a), diag(thread,t+30,b), diag(thread,t+40,c),
                diag(other,t+42,unknown,123000000),diag(thread,t+20,a),diag(other,t+42,unknown,123000000),
                diag(None,t+90,b),diag(thread,t+400,b)]
        logs.executemany('INSERT INTO logs VALUES(?,?,?,?,?)', rows)
        logs.commit()
    index.execute('CREATE TABLE codex_unmetered_activity(day TEXT,thread TEXT,last_seen INTEGER)')
    index.execute('INSERT INTO codex_unmetered_activity VALUES(?,?,?)', ('2026-12-08',other,t+42))
    index.execute('INSERT INTO codex_unmetered_activity VALUES(?,?,?)', ('2026-12-06',other,t-90000))
    path = root/('rollout-2026-12-07T23-00-00-'+thread+'.jsonl')
    other_path = root/('rollout-2026-12-07T23-00-00-'+other+'.jsonl')
    scan = Path(__file__).parent/'build/token-scan'
    offsets = []
    def reader(path, offset, state, scanner, **options):
        offsets.append(offset)
        return codex(path, offset, state, scanner, **options)
    def check(now=t+100):
        files = {'codex/'+key:('codex',p,p.stat()) for key,p in ((thread,path),(other,other_path)) if p.is_file()}
        return pending([root,root,root/'missing'], {thread,other}, now=now, index=index,
                       files=files, scanner=scan, reader=reader)

    # This thread already had exact usage yesterday. Its three later diagnostics remain pending.
    append_meter(path,t-30,previous,7)
    assert check()=={'2026-12-06':t-90000,'2026-12-08':t+42}
    assert index.execute('SELECT count(*) FROM codex_sampling_events').fetchone()[0] == 6
    assert index.in_transaction
    index.commit()
    changes, reads = index.total_changes, len(offsets)
    check()
    assert index.total_changes == changes and len(offsets) == reads and not index.in_transaction

    # Late and out-of-order exact events only resolve the corresponding individual sample.
    append_meter(other_path,t+42.123,unknown,7)
    append_meter(path,t+40,c,14)
    assert check()['2026-12-08']==t+30 and offsets[-2:] != [0,0]
    append_meter(path,t+30,b,21)
    assert check()['2026-12-08']==t+20 and offsets[-1]>0
    source.unlink()
    source.write_bytes(b'rotated diagnostics')
    assert check(now=t+4*86400)['2026-12-08']==t+20
    append_meter(path,t+20,a,28)
    assert check(now=t+4*86400)=={'2026-12-06':t-90000}
    # A second call in the same second cannot borrow the verified meter of the first.
    samples=[(thread,1000100,a),(thread,1001600,a),(thread,2000000,b)]
    assert matched_samples(samples,[(1000100,a),(2000000,'different-turn')])=={samples[0]}
    # Overlapping time windows can both resolve with unique assignments.
    group=[(thread,0,''),(thread,1999900,'')]
    assert matched_samples(group,[(-1999900,''),(1000000,'')])==set(group)

print('Verified individual Codex samples across midnight, turn correlation, log rotation, replay, delayed billing, migration and incremental reads.')
