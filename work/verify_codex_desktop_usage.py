"""Verify the independent Codex desktop meter alongside its primary rollout ledger."""
import json
import sqlite3
import sys
import tempfile
from pathlib import Path

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).parent/'src'))
import codex_desktop_usage as meter


def record(stamp='2026-12-07T16:00:20.000Z', **changes):
    fields = dict(event='ephemeral_generation_token_usage', feature='thread_title', status='success',
                  model='gpt-6-luna', inputTokens=60, cachedInputTokens=40, outputTokens=9,
                  reasoningOutputTokens=5, totalTokens=69)
    fields.update(changes)
    return (stamp+' info [ephemeral-generation] ephemeral_generation_token_usage '+
            ' '.join(f'{k}={v}' for k,v in fields.items())+'\n').encode()


def new_db():
    db = sqlite3.connect(':memory:')
    db.execute('CREATE TABLE files (key TEXT,source TEXT,path TEXT,ino INTEGER,size INTEGER,mtime INTEGER,data TEXT)')
    return db


with tempfile.TemporaryDirectory() as folder:
    home = Path(folder)
    logs = home/'Library/Logs/com.openai.codex/2026/12/07'
    logs.mkdir(parents=True)
    writer = logs/'codex-desktop-test.log'
    before = record(stamp='2026-12-07T15:59:58.000Z')
    after = record()
    writer.write_bytes(before + before + after[:-1])
    db = new_db()
    def collect(files=None):
        return meter.collect(db, home, files or {})
    yes = ('2026-12-07', 'gpt-6-luna', [20, 40, 9])
    tomorrow = ('2026-12-08', 'gpt-6-luna', [20, 40, 9])
    assert collect() == ([yes], set())
    with writer.open('ab') as out:
        out.write(b'\n' + record(status='failed') + record(cachedInputTokens=61) +
                  record(totalTokens=9) + record(feature='conversation') +
                  record(threadId='other') + after.replace(b'[ephemeral-generation]', b'[other]') +
                  record(stamp='bad') + record(stamp='2026-12-07T17:28:30'))
    assert collect() == ([yes, tomorrow], set())
    saved = logs/'codex-desktop-test.log.1'
    writer.rename(saved)
    writer.write_bytes(before+after)
    assert collect() == ([yes, tomorrow], set())
    saved.unlink()
    writer.write_bytes(b'unrelated\n')
    assert collect() == ([yes, tomorrow], set())

    # Stable request identities win over re-emissions with different timestamps.
    additional = record(stamp='2026-12-07T19:00:00Z',requestId='sample')
    writer.write_bytes(additional + record(stamp='2026-12-07T19:00:01Z',requestId='sample'))
    assert collect()[0][-1][2] == [40,80,18]

    # A real rollout counted at the same time with equal inclusive/cached/output parts.
    payout = dict(input_tokens=60,cached_input_tokens=40,output_tokens=9,total_tokens=69)
    midpoint = '2026-12-07T16:00:29.000Z'
    raw = dict(type='event_msg',timestamp=midpoint,payload=dict(type='token_count',
               info=dict(last_token_usage=payout,total_token_usage=payout)))
    path = home/'fake.jsonl'
    path.write_text(json.dumps(raw)+'\n')
    stat = path.stat()
    daystate = dict(days={'2026-12-08':69},models={'2026-12-08':{'gpt-6-luna':69}})
    db.execute("INSERT INTO files VALUES('test','codex',?,?,?,?,?)",
               (str(path),stat.st_ino,stat.st_size,stat.st_mtime_ns,json.dumps(daystate)))
    files={'test':('codex',path,stat)}
    assert collect(files)[0] == [yes, tomorrow]
    assert collect(files)[0] == [yes, tomorrow]
    path.unlink()
    assert collect()[0] == [yes, tomorrow]  # Retain verified matches after source rotation.
    db.execute('DELETE FROM files')
    assert collect()[0][-1][2] == [40,80,18]
    assert db.in_transaction

    candidates = [meter._event(after)]
    context = json.dumps(dict(type='turn_context',payload={'model':'another-model'})).encode()
    assert not meter._matches([context,json.dumps(raw).encode()],candidates)
    assert len(meter._matches([json.dumps(raw).encode()]*2,candidates)) == 1
    mismatch = dict(raw, payload=dict(type='token_count',info={'last_token_usage':dict(payout,cached_input_tokens=0)}))
    assert not meter._matches([json.dumps(mismatch).encode()],candidates)
print('Verified strict desktop meter parsing, midnight, partial writes, rotations, stable identities and rollout overlap.')
