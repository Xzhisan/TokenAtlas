"""Exercise per-step model attribution through the normal incremental collector."""
from contextlib import ExitStack, closing
from pathlib import Path
from tempfile import TemporaryDirectory
from unittest.mock import patch
from uuid import UUID
import json
import sqlite3
import sys

sys.path.insert(0, str(Path(__file__).parent / 'src'))
import collect


def varint(value):
    data = bytearray()
    while value >= 128:
        data.append((value & 127) | 128)
        value >>= 7
    data.append(value)
    return bytes(data)


def field(tag, value):
    if isinstance(value, int):
        return varint(tag << 3) + varint(value)
    return varint(tag << 3 | 2) + varint(len(value)) + value


def write_step(db, step, enum, name, counts, *, gen_counts=None, reference=True):
    def usage(values):
        return field(1, enum) + b''.join(field(tag, n) for tag, n in zip((2, 5, 3), values) if n)
    meta = field(9, usage(counts)) + field(11, enum)
    if reference:
        meta += field(20, field(3, step) if step else b'')
    generation = field(1, field(4, usage(gen_counts or counts)) + field(19, name.encode()))
    with db:
        db.execute('INSERT OR REPLACE INTO steps VALUES(?,?)', (step, meta))
        db.execute('INSERT OR REPLACE INTO gen_metadata VALUES(?,?)', (step, generation))


def append(path, index, counts, model=None):
    row = dict(type='PLANNER_RESPONSE', step_index=index, created_at='2026-12-07T02:00:00Z',
               input_tokens=counts[0], cache_read_tokens=counts[1], output_tokens=counts[2])
    if model:
        row['model'] = model
    with path.open('a') as file:
        file.write(json.dumps(row) + '\n')


with TemporaryDirectory() as folder, ExitStack() as stack:
    home = Path(folder)
    state = home/'state'
    sid = str(UUID(int=1))
    roots, logs, dbs = [], {}, {}
    for source, name in [('app','antigravity'), ('cli','antigravity-cli')]:
        location = home/'.gemini'/name
        roots.append((source, location/'brain'))
        logs[source] = location/'brain'/sid/'.system_generated/logs/transcript.jsonl'
        logs[source].parent.mkdir(parents=True)
        conversations = location/'conversations'
        conversations.mkdir()
        dbs[source] = stack.enter_context(closing(sqlite3.connect(conversations/(sid+'.db'))))
        dbs[source].execute('PRAGMA journal_mode=WAL')
        dbs[source].execute('CREATE TABLE steps (idx INTEGER PRIMARY KEY, metadata BLOB)')
        dbs[source].execute('CREATE TABLE gen_metadata (idx INTEGER PRIMARY KEY, data BLOB)')
    stack.enter_context(patch.multiple(collect, HOME=home, ROOTS=roots, REPORT_DIR=home/'report'))
    day = '2026-12-07'

    def read():
        collect.collect(state, home/'unused-scanner', local_only=True)
        summary = json.loads((state/'summary.json').read_text())
        models = summary['models'][day][1]
        assert sum(models.values()) == summary['days'][day][1]
        return models

    same = (10, 5, 1)
    append(logs['app'], 0, same)
    append(logs['app'], 1, same)
    append(logs['app'], 2, (2, 0, 1))
    append(logs['app'], 3, (9, 0, 1))
    append(logs['cli'], 0, (4, 2, 3), 'gemini-4-neon-xhigh')
    assert read() == {'unknown':45, 'gemini-4-neon-xhigh':9}
    # Existing installations have totals but no attribution checkpoint.
    with closing(sqlite3.connect(state/'index-v2.sqlite')) as index, index:
        index.execute("""UPDATE files SET data=json_remove(data,'$.modelIndexOffset','$.modelPending','$.modelStamp')""")
    app, cli = dbs['app'], dbs['cli']
    write_step(app, 0, 1532, 'gemini-4-neon', same)
    write_step(app, 1, 1402, 'claude-opus-5-5-high', same)
    write_step(app, 2, 1401, 'claude-opus-5-5-medium', (2, 0, 1))
    write_step(app, 3, 1531, 'gemini-4-hydrogen-tiered-xhigh', (9, 0, 1), gen_counts=(8, 1, 1))
    write_step(cli, 0, 1532, 'gemini-4-neon', (4, 2, 3))
    expected = {'gemini-4-neon':25, 'claude-opus-5-5-high':16, 'claude-opus-5-5-medium':3, 'unknown':10}
    assert read() == expected
    assert read() == expected
    # Only the WAL changes. Reread the late generation and move its amount once.
    write_step(app, 3, 1531, 'gemini-4-hydrogen-tiered-xhigh', (9, 0, 1))
    expected['gemini-4-hydrogen-tiered-xhigh'] = expected.pop('unknown')
    assert read() == expected
    append(logs['app'], 4, same, 'reported-model')
    write_step(app, 4, 1532, 'gemini-4-neon', same, reference=False)
    expected['reported-model'] = 16
    assert read() == expected  # A missing reference must never borrow generation zero.
    write_step(app, 4, 1532, 'gemini-4-neon', same)
    expected['gemini-4-neon'] += expected.pop('reported-model')
    assert read() == expected and read() == expected

print('Verified legacy backfill, App/CLI grouping, distinct model names, direct references, WAL-only updates and replay.')
