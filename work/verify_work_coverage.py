"""Check that only observed Work update dates get an unmetered marker."""

from datetime import datetime
from pathlib import Path
import sqlite3
import sys
import tempfile

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).parent / 'src'))
from providers import UTC8
from work_coverage import unmetered


def timestamp(day, hour=0):
    return datetime(2026, 12, day, hour, tzinfo=UTC8).timestamp()


with tempfile.TemporaryDirectory() as tmp, sqlite3.connect(':memory:') as index:
    home = Path(tmp)
    path = home / '.codex/sqlite/codex.db'
    path.parent.mkdir(parents=True)
    end = timestamp(8, 1)
    assert unmetered(home, index, now=end) == {}
    with sqlite3.connect(path) as catalog:
        catalog.execute('CREATE TABLE local_thread_catalog_hosts (host_id TEXT, host_kind TEXT)')
        catalog.executemany('INSERT INTO local_thread_catalog_hosts VALUES(?,?)',
                            [('cloud', 'chatgpt'), ('device', 'local')])
        catalog.execute('''CREATE TABLE local_thread_catalog (host_id TEXT, source_kind TEXT,
                        conversation_origin TEXT, missing_candidate INTEGER, source_updated_at REAL)''')
        entries = [
            ('cloud', 'chatgpt', 'tpp', 0, timestamp(7)-0.25),
            ('cloud', 'chatgpt', 'tpp', 0, timestamp(8)),
            ('cloud', 'chatgpt', 'tpp', 0, timestamp(8)+12.5),
            ('cloud', 'chatgpt', 'tpp', 0, timestamp(9)),
            ('device', 'chatgpt', 'tpp', 0, end),
            ('cloud', 'vscode', 'tpp', 0, end),
            ('cloud', 'chatgpt', None, 0, end),
            ('cloud', 'chatgpt', 'tpp', 1, end),
        ]
        catalog.executemany('INSERT INTO local_thread_catalog VALUES(?,?,?,?,?)', entries)
    expected = {'2026-12-06': timestamp(7)-0.25, '2026-12-08': timestamp(8)+12.5}
    assert unmetered(home, index, now=end) == expected
    writes = index.total_changes
    assert unmetered(home, index, now=end) == expected and index.total_changes == writes
    assert index.in_transaction
    with sqlite3.connect(path) as catalog:
        catalog.execute('DELETE FROM local_thread_catalog')
        catalog.execute('INSERT INTO local_thread_catalog VALUES(?,?,?,?,?)',
                        ('cloud', 'chatgpt', 'tpp', 0, timestamp(8)+30))
    expected['2026-12-08'] = timestamp(8)+30
    assert unmetered(home, index, now=end) == expected
    path.unlink()
    assert unmetered(home, index, now=end) == expected
    assert unmetered(home, index, now=end, exact_days=['2026-12-08']) == {
        '2026-12-06': timestamp(7)-0.25}
    # Only the day and its timestamp are retained; no account, thread or title.
    assert [c[1] for c in index.execute('PRAGMA table_info(work_cloud_updates)')] == ['day','last_seen']
print('Verified Work metadata source filters, UTC+8, missing days, offline retention and exact-day coverage.')
