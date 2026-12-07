"""Match Anti-Gravity transcript steps to the model recorded for their generation."""
from contextlib import closing
from pathlib import Path
import json
import sqlite3

from providers import db_read
from session_ranks import session_id


def database(home, source, session_id):
    if not session_id or source not in ('app', 'cli'):
        return None
    folder = 'antigravity' if source == 'app' else 'antigravity-cli'
    return home / '.gemini' / folder / 'conversations' / (session_id + '.db')


def stamp(path):
    # A generation can be committed after the transcript without changing its mtime.
    result = []
    for part in (path, Path(str(path) + '-wal')):
        try:
            stat = part.stat()
            result.append([stat.st_ino, stat.st_size, stat.st_mtime_ns])
        except OSError:
            result.append(None)
    return result


def _varint(data, offset):
    value = 0
    for shift in range(0, 70, 7):
        if offset >= len(data):
            break
        byte = data[offset]
        offset += 1
        if shift == 63 and byte > 1:
            break
        value |= (byte & 127) << shift
        if byte < 128:
            return value, offset
    raise ValueError('Invalid metadata varint')


def _fields(blob, wanted):
    """Read selected singular protobuf fields and skip other fields without copying them."""
    data = memoryview(blob)
    found = {}
    pos = 0
    while pos < len(data):
        key, pos = _varint(data, pos)
        tag, wire = divmod(key, 8)
        if not 0 < tag < (1 << 29):
            raise ValueError('Invalid metadata field number')
        if wire == 0:
            value, pos = _varint(data, pos)
        elif wire in (1, 2, 5):
            length = 8 if wire == 1 else 4
            if wire == 2:
                length, pos = _varint(data, pos)
            end = pos + length
            if end > len(data):
                raise ValueError('Incomplete metadata field')
            value = data[pos:end]
            pos = end
        else:
            raise ValueError('Unsupported metadata wire type')
        if tag in wanted:
            if wire != wanted[tag] or tag in found:
                raise ValueError('Unexpected metadata field')
            found[tag] = value
    return found


def _usage(blob):
    # Model enum, input, cache read and output. Protobuf omits zero-valued counters.
    values = _fields(blob, {1: 0, 2: 0, 5: 0, 3: 0})
    return values[1], (values.get(2, 0), values.get(5, 0), values.get(3, 0))


def _model(db, index, counts):
    step = db.execute('SELECT metadata FROM steps WHERE idx=?', (index,)).fetchone()
    if not step or not step[0]:
        return None
    meta = _fields(step[0], {9: 2, 11: 0, 20: 2})
    model_id, step_counts = _usage(meta[9])
    if not model_id or step_counts != counts or meta.get(11, model_id) != model_id:
        return None
    # An existing reference with an omitted index points to generation zero.
    ref = _fields(meta[20], {3: 0}).get(3, 0)
    record = db.execute('SELECT data FROM gen_metadata WHERE idx=?', (ref,)).fetchone()
    if not record or not record[0]:
        return None
    generation = _fields(record[0], {1: 2})
    details = _fields(generation[1], {4: 2, 19: 2})
    if _usage(details[4]) != (model_id, counts):
        return None
    name = bytes(details[19]).decode('utf-8').strip()
    if name and name.isprintable() and name.casefold() != 'unknown' and not name.startswith('MODEL_PLACEHOLDER_'):
        return name
    return None


def resolve(path, pending, models):
    """Reclassify already-counted amounts. Keep unresolved steps for a later database commit."""
    remaining = []
    moves = []
    with closing(db_read(path)) as db:
        db.execute('BEGIN')
        for step, day, fallback, counts in pending:
            try:
                name = _model(db, step, tuple(counts))
            except (ValueError, TypeError, KeyError, OverflowError):
                name = None
            if name is None:
                remaining.append([step, day, fallback, counts])
            elif name != fallback:
                moves.append((day, fallback, name, sum(counts)))
    # A failed or interrupted SQLite read must leave every previously counted amount intact.
    for day, fallback, name, amount in moves:
        bucket = models[day]
        bucket[fallback] -= amount
        if bucket[fallback] == 0:
            del bucket[fallback]
        bucket[name] = bucket.get(name, 0) + amount
    return remaining


def resolve_pending(index, home, revisit=False):
    waiting = index.execute("""SELECT key,source,path,json_extract(data,'$.modelStamp') FROM files
                               WHERE source IN ('app','cli') AND json_array_length(data,'$.modelPending') > 0""").fetchall()
    for key, source, transcript, previous in waiting:
        sid = session_id(key)
        path = database(home, source, sid)
        if sid:
            for ancestor in Path(transcript).parents:
                if ancestor.name == sid:
                    path = ancestor.parent.parent / 'conversations' / (sid+'.db')
                    break
        if path is None:
            continue
        current = stamp(path)
        if not revisit and previous and json.loads(previous) == current:
            continue
        state = json.loads(index.execute('SELECT data FROM files WHERE key=?', (key,)).fetchone()[0])
        if current[0] is not None:
            try:
                state['modelPending'] = resolve(path, state['modelPending'], state['models'])
            except (sqlite3.Error, OSError):
                # Keep the old stamp so the next collection retries a busy database.
                continue
        if state['modelPending']:
            state['modelStamp'] = current
        else:
            state.pop('modelStamp', None)
            del state['modelPending']
        index.execute('UPDATE files SET data=? WHERE key=?', (json.dumps(state, separators=(',', ':')), key))
