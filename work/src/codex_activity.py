"""Reconcile individual local sampling diagnostics with exact metered events."""
from bisect import bisect_left, bisect_right
from collections import defaultdict, deque
from contextlib import closing
from datetime import datetime, time, timedelta
import hashlib
import json
from pathlib import Path
import sqlite3
from uuid import UUID

from providers import UTC8, db_read

SECOND = 1_000_000
TOLERANCE = 2 * SECOND
MARKER = ': post sampling token usage turn_id='


def uuid_text(value):
    try:
        return str(UUID(value)) if isinstance(value, str) else ''
    except ValueError:
        return ''


def diagnostics(roots, first, last):
    events = set()
    for root in dict.fromkeys(roots):
        path = Path(root) / 'logs_2.sqlite'
        try:
            if not path.is_file():
                continue
            with closing(db_read(path)) as db:
                columns = {row[1] for row in db.execute('PRAGMA table_info(logs)')}
                nanos = 'ts_nanos' if 'ts_nanos' in columns else '0'
                # Diagnostic context sizes are unsuitable for billing. Read only event identity and time.
                rows = db.execute(f"""
                    SELECT thread_id,ts,{nanos},substr(feedback_log_body,instr(feedback_log_body,?)+length(?),36)
                      FROM logs WHERE ts BETWEEN ? AND ? AND target='codex_core::session::turn'
                       AND thread_id IS NOT NULL AND instr(feedback_log_body,?)>0
                       AND feedback_log_body GLOB '* model=[a-zA-Z0-9]*'
                """, (MARKER, MARKER, first, last, MARKER))
                for thread, stamp, ns, turn in rows:
                    thread = uuid_text(thread)
                    if thread and isinstance(stamp, int):
                        fraction = ns // 1000 if isinstance(ns, int) and 0 <= ns < 1_000_000_000 else 0
                        events.add((thread, stamp * SECOND + fraction, uuid_text(turn)))
        except (OSError, sqlite3.Error):
            continue
    return events


def checkpoint_edge(path, offset):
    with path.open('rb') as stream:
        stream.seek(max(0, offset-128))
        return hashlib.blake2s(stream.read(min(128, offset)), digest_size=8).digest()


def meter_times(db, thread, entry, scanner, reader, minimum, primary):
    cached = db.execute("""SELECT path,ino,size,mtime,offset,edge,state,points
                             FROM codex_sampling_rollouts WHERE thread=?""", (thread,)).fetchone()
    points = json.loads(cached[7]) if cached else []
    if not entry or not scanner or not reader:
        return points
    _, path, stat = entry
    version = (str(path), stat.st_ino, stat.st_size, stat.st_mtime_ns)
    if cached and cached[:4] == version:
        return points
    if primary:
        billed = db.execute('SELECT path,ino,size,mtime FROM files WHERE key=?', ('codex/'+thread,)).fetchone()
        if billed != version:
            return points

    try:
        offset = 0
        state, new_points = {}, []
        if (cached and cached[:2] == version[:2] and path.suffix != '.zst'
                and cached[2] < stat.st_size and checkpoint_edge(path, cached[4]) == cached[5]):
            offset = cached[4]
            state = json.loads(cached[6])
            new_points = [point for point in points if point[0] >= minimum]
        def count(instant, turn):
            stamp = round(instant.timestamp() * SECOND)
            if stamp >= minimum:
                new_points.append((stamp, uuid_text(turn)))
        end = reader(path, offset, state, scanner, on_meter=count)
        edge = b'' if path.suffix == '.zst' else checkpoint_edge(path, end)
        after = path.stat()
        if version[1:] != (after.st_ino, after.st_size, after.st_mtime_ns):
            return points
        # Reuse the primary parser's cursor; its aggregates and model labels are unnecessary here.
        resume = {k: state[k] for k in ('last','lastParts','lastOnly','meterTurn') if k in state}
        db.execute('INSERT OR REPLACE INTO codex_sampling_rollouts VALUES(?,?,?,?,?,?,?,?,?)',
                   (thread, *version, end, edge, json.dumps(resume), json.dumps(new_points)))
        return new_points
    except (OSError, ValueError, KeyError, TypeError, OverflowError):
        return points


def matched_samples(samples, points):
    """Give each accounting event to at most one compatible diagnostic."""
    ordered = sorted(points, key=lambda p: (p[0], p[1]))
    times = [p[0] for p in ordered]
    choices = {}
    for sample in samples:
        _, stamp, turn = sample
        group = range(bisect_left(times, stamp - TOLERANCE), bisect_right(times, stamp + TOLERANCE))
        choices[sample] = sorted((i for i in group if not turn or not ordered[i][1] or ordered[i][1] == turn),
                                 key=lambda i: (abs(stamp-times[i]), i))
    used = {}
    # Try closest candidates first. Reassignment avoids losing a valid match in a tight burst.
    for sample in sorted((s for s in samples if choices[s]),
                         key=lambda s: (abs(s[1]-times[choices[s][0]]), s)):
        parents = {sample: None}
        queue = deque([sample])
        while queue:
            current = queue.popleft()
            for i in choices[current]:
                owner = used.get(i)
                if owner is None:
                    while current is not None:
                        used[i] = current
                        previous = parents[current]
                        if previous is None:
                            break
                        current, i = previous
                    queue.clear()
                    break
                if owner not in parents:
                    parents[owner] = (current, i)
                    queue.append(owner)
    return set(used.values())


def pending(roots, measured_threads, *, now=None, index=None, files=None, scanner=None, reader=None):
    """Return the last locally observed sampling event per UTC+8 day without an exact counterpart."""
    if index is None:
        with closing(sqlite3.connect(':memory:')) as db:
            return pending(roots, measured_threads, now=now, index=db, files=files, scanner=scanner, reader=reader)
    end = datetime.now(UTC8) if now is None else datetime.fromtimestamp(now, UTC8)
    start = int(datetime.combine(end.date()-timedelta(days=1), time.min, UTC8).timestamp())
    fresh = diagnostics(roots, start, int(end.timestamp()))
    tables = {row[0] for row in index.execute("SELECT name FROM sqlite_master WHERE type='table'")}
    index.execute("""CREATE TABLE IF NOT EXISTS codex_sampling_events (
        thread TEXT, stamp INTEGER, turn TEXT, PRIMARY KEY(thread,stamp,turn)) WITHOUT ROWID""")
    index.execute("""CREATE TABLE IF NOT EXISTS codex_sampling_rollouts (
        thread TEXT PRIMARY KEY,path TEXT,ino INTEGER,size INTEGER,mtime INTEGER,
        offset INTEGER,edge BLOB,state TEXT,points TEXT) WITHOUT ROWID""")
    if 'codex_sampling_events' not in tables and 'codex_unmetered_activity' in tables:
        index.execute("""INSERT OR IGNORE INTO codex_sampling_events
                         SELECT thread,last_seen*1000000,'' FROM codex_unmetered_activity""")
    old = set(index.execute('SELECT thread,stamp,turn FROM codex_sampling_events'))
    events = old | fresh
    # A migrated 1.10.2 marker has only second precision. Prefer its original diagnostic when available.
    for thread, stamp, turn in fresh:
        legacy = (thread, stamp // SECOND * SECOND, '')
        if legacy != (thread, stamp, turn) and legacy not in fresh:
            events.discard(legacy)

    groups = defaultdict(list)
    for sample in events:
        groups[sample[0]].append(sample)
    kept, latest = set(), {}
    for thread, group in groups.items():
        samples = sorted(group, key=lambda s: (s[1], s[2]))
        points = []
        if thread in measured_threads:
            points = meter_times(index, thread, (files or {}).get('codex/'+thread), scanner, reader,
                                 min(samples[0][1], start * SECOND) - TOLERANCE, 'files' in tables)
        matched = matched_samples(samples, points)
        for _, stamp, _ in set(samples)-matched:
            sec = stamp // SECOND
            day = datetime.fromtimestamp(sec, UTC8).date().isoformat()
            latest[day] = max(sec, latest.get(day, 0))
        # Retain complete recent groups. Old unmatched groups survive log rotation together with
        # their closest matched neighbors so a previously consumed meter cannot be reused.
        i = 0
        while i < len(samples):
            j = i + 1
            while j < len(samples) and samples[j][1] - samples[j-1][1] <= 2*TOLERANCE:
                j += 1
            cluster = samples[i:j]
            if cluster[-1][1] >= start * SECOND or any(s not in matched for s in cluster):
                kept.update(cluster)
            i = j
    if old - kept:
        index.executemany('DELETE FROM codex_sampling_events WHERE thread=? AND stamp=? AND turn=?', old-kept)
    if kept - old:
        index.executemany('INSERT INTO codex_sampling_events VALUES(?,?,?)', kept-old)
    retained_threads = {s[0] for s in kept}
    expired = [row for row in index.execute('SELECT thread FROM codex_sampling_rollouts')
               if row[0] not in retained_threads]
    if expired:
        index.executemany('DELETE FROM codex_sampling_rollouts WHERE thread=?', expired)
    return latest
