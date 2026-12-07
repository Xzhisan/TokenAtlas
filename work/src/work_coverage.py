"""Preserve the dates of observed ChatGPT-backed Work conversation updates."""

from contextlib import closing
from pathlib import Path
import sqlite3
import time

from providers import datekey, db_read


def unmetered(home, index, *, now=None, exact_days=(), roots=None):
    """Return UTC+8 dates and their latest catalog update, without inferring tokens.

    An update belongs to the conversation and can originate on another device.
    The catalog supplies its latest update only. Use exact_days exclusively
    for dates completely covered by an authoritative Work usage source.
    The caller owns the index transaction.
    """
    index.execute("""CREATE TABLE IF NOT EXISTS work_cloud_updates (
                    day TEXT PRIMARY KEY, last_seen REAL NOT NULL) WITHOUT ROWID""")
    saved = dict(index.execute('SELECT day,last_seen FROM work_cloud_updates'))
    observed = {}
    cutoff = time.time() if now is None else now
    for root in ([Path(home)/'.codex'] if roots is None else roots):
        path = root/'sqlite/codex.db'
        try:
            if path.is_file():
                with closing(db_read(path)) as catalog:
                    for stamp, in catalog.execute("""
                        SELECT c.source_updated_at FROM local_thread_catalog AS c
                          JOIN local_thread_catalog_hosts AS h ON h.host_id = c.host_id
                         WHERE h.host_kind = 'chatgpt' AND c.source_kind = 'chatgpt'
                           AND c.conversation_origin = 'tpp' AND c.missing_candidate = 0
                           AND typeof(c.source_updated_at) IN ('real','integer')
                           AND c.source_updated_at > 0 AND c.source_updated_at <= ?
                        """, (cutoff,)):
                        day = datekey(stamp)
                        observed[day] = max(stamp, observed.get(day, 0))
        except (sqlite3.Error, OSError):
            # A missing/unavailable source never erases an already observed update.
            pass
    changed = [(day, stamp) for day, stamp in observed.items() if stamp > saved.get(day, 0)]
    if changed:
        index.executemany("""INSERT INTO work_cloud_updates VALUES(?,?)
                          ON CONFLICT(day) DO UPDATE SET last_seen = excluded.last_seen
                          WHERE work_cloud_updates.last_seen < excluded.last_seen""", changed)
        saved.update(changed)
    for day in exact_days:
        saved.pop(day, None)
    return saved
