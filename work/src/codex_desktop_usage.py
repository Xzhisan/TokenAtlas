"""Metered desktop background generations that have no conversational rollout."""
import datetime as dt
import hashlib
import json
from pathlib import Path
import re
import subprocess

ZONE = dt.timezone(dt.timedelta(hours=8))
FEATURES = {'ambient_suggestions', 'ambient_suggestion_safety', 'thread_title', 'thread_description'}
HEADER = re.compile(rb'^(\S{20,40}) info \[ephemeral-generation\] ephemeral_generation_token_usage ')
FIELD = re.compile(rb'(?:^| )([A-Za-z][A-Za-z0-9_]*)=([^\s]+)')
WINDOW_MS = 60_000


def _event(line):
    match = HEADER.match(line)
    if not match:
        return None
    fields = dict(FIELD.findall(line[match.end():]))
    try:
        if fields[b'event'] != b'ephemeral_generation_token_usage' or fields[b'status'] != b'success':
            return None
        feature = fields[b'feature'].decode('ascii')
        model = fields[b'model'].decode('ascii')
        if feature not in FEATURES or not re.fullmatch(r'[A-Za-z0-9][A-Za-z0-9._:/-]{0,127}', model):
            return None
        instant = dt.datetime.fromisoformat(match[1].decode('ascii').replace('Z', '+00:00'))
        if instant.tzinfo is None:
            return None
        raw = [fields[k] for k in (b'inputTokens', b'cachedInputTokens', b'outputTokens', b'totalTokens')]
        if not all(n.isdigit() and len(n) < 16 for n in raw):
            return None
        inp, cached, out, total = map(int, raw)
        if total <= 0 or total != inp + out or cached > inp:
            return None
        # A thread-associated event is outside the known ephemeral schema. The rollout owns that usage.
        if any(k in fields for k in (b'threadId', b'conversationId', b'thread_id')):
            return None
        when = instant.astimezone(dt.timezone.utc)
        request = fields.get(b'responseId') or fields.get(b'requestId')
        if request and re.fullmatch(rb'[A-Za-z0-9_-]{4,160}', request):
            identity = b'request|' + request
        else:
            identity = json.dumps([when.isoformat(), feature, model, inp, cached, out]).encode()
        return (hashlib.sha256(identity).hexdigest(), int(when.timestamp() * 1000),
                instant.astimezone(ZONE).date().isoformat(), model, inp-cached, cached, out)
    except (KeyError, OverflowError, UnicodeError, ValueError):
        return None


def _prepare(db):
    # Do not use executescript on the collector's connection: it would commit an in-progress batch.
    db.execute('''CREATE TABLE IF NOT EXISTS desktop_generation_events (
         id TEXT PRIMARY KEY, time INTEGER, day TEXT, model TEXT, fresh INTEGER, cached INTEGER, output INTEGER)''')
    db.execute('''CREATE TABLE IF NOT EXISTS desktop_generation_logs (
         path TEXT PRIMARY KEY, ino INTEGER, size INTEGER, mtime INTEGER, pos INTEGER, edge BLOB)''')
    db.execute('''CREATE TABLE IF NOT EXISTS desktop_generation_rollouts (
         key TEXT PRIMARY KEY, signature TEXT, matches TEXT)''')


def _edge(stream, pos):
    stream.seek(max(0, pos - 128))
    return hashlib.blake2s(stream.read(min(128, pos)), digest_size=8).digest()


def _read_logs(db, root):
    for path in root.glob('**/codex-desktop-*.log*'):
        if not re.search(r'\.log(?:\.\d+)?$', path.name):
            continue
        try:
            stat = path.stat()
            key = str(path.relative_to(root))
            previous = db.execute('SELECT ino,size,mtime,pos,edge FROM desktop_generation_logs WHERE path=?',
                                  (key,)).fetchone()
            stamp = (stat.st_ino, stat.st_size, stat.st_mtime_ns)
            if previous and previous[:3] == stamp:
                continue
            with path.open('rb') as stream:
                pos = 0
                if (previous and previous[0] == stat.st_ino and previous[1] <= stat.st_size
                        and _edge(stream, previous[3]) == previous[4]):
                    pos = previous[3]
                stream.seek(pos)
                for line in stream:
                    if not line.endswith(b'\n'):
                        break
                    pos = stream.tell()
                    if b'ephemeral_generation_token_usage' in line:
                        event = _event(line)
                        if event:
                            db.execute('INSERT OR IGNORE INTO desktop_generation_events VALUES(?,?,?,?,?,?,?)', event)
                tail = _edge(stream, pos)
            db.execute('INSERT OR REPLACE INTO desktop_generation_logs VALUES(?,?,?,?,?,?)',
                       (key, *stamp, pos, tail))
        except OSError:
            continue


def _matches(lines, candidates):
    matched = set()
    observed = set()
    last = None
    model = None
    for line in lines:
        if b'turn_context' not in line and (b'token_count' not in line or b'event_msg' not in line):
            continue
        try:
            event = json.loads(line)
            payload = event['payload']
            if event.get('type') == 'turn_context':
                model = payload.get('model')
                continue
            if event.get('type') != 'event_msg' or payload.get('type') != 'token_count':
                continue
            info = payload.get('info') or {}
            current = info.get('total_token_usage') or {}
            last_call = info.get('last_token_usage') or {}
            totals = current.get('total_tokens')
            delta = totals-last if isinstance(totals, int) and last is not None and totals >= last else None
            if isinstance(totals, int):
                last = totals
            when = dt.datetime.fromisoformat(event['timestamp'].replace('Z', '+00:00'))
            if when.tzinfo is None:
                continue
            ms = int(when.timestamp()*1000)
            signature = (ms, last_call.get('total_tokens'), totals)
            if signature in observed or (totals is not None and delta == 0):
                continue
            observed.add(signature)
            hits = []
            source_model = info.get('model') or payload.get('model') or model
            for key, time, _, name, fresh, cached, out in candidates:
                if source_model and source_model != 'unknown' and source_model != name:
                    continue
                if key in matched or abs(ms-time) > WINDOW_MS:
                    continue
                expected = fresh+cached+out
                if last_call.get('total_tokens') == expected:
                    components = [last_call.get(k) for k in ('input_tokens', 'cached_input_tokens', 'output_tokens')]
                    if None in components or components == [fresh+cached, cached, out]:
                        hits.append((abs(ms-time), key))
                elif not last_call and (delta == expected or totals == expected):
                    hits.append((abs(ms-time), key))
            if hits:
                matched.add(min(hits)[1])
        except (ValueError, KeyError, TypeError, AttributeError, OverflowError):
            continue
    return matched


def _rollout_matches(db, files, events, scanner):
    # A real duplicate must fit in the already billed model/day aggregate. This makes
    # historical reconciliation cheap when background and conversation models differ.
    by_day = {}
    for event in events:
        for delta in (-WINDOW_MS, 0, WINDOW_MS):
            day = dt.datetime.fromtimestamp((event[1]+delta)/1000, ZONE).date().isoformat()
            by_day.setdefault(day, {})[event[0]] = event
    excluded = set()
    if not events:
        return excluded
    query = "SELECT key,path,ino,size,mtime,data FROM files WHERE source='codex'"
    for key, path, ino, size, mtime, data in db.execute(query):
        row = json.loads(data)
        possible = {}
        for day in row.get('days', {}).keys() & by_day.keys():
            buckets = row.get('models', {}).get(day) or {'unknown': row['days'][day]}
            for identity, event in by_day[day].items():
                if max(buckets.get(event[3], 0), buckets.get('unknown', 0)) >= sum(event[4:]):
                    possible[identity] = event
        if not possible:
            continue
        signature = hashlib.sha256(json.dumps([ino,size,mtime,sorted(possible)]).encode()).hexdigest()
        previous = db.execute('SELECT signature,matches FROM desktop_generation_rollouts WHERE key=?', (key,)).fetchone()
        if previous and previous[0] == signature:
            excluded.update(json.loads(previous[1]))
            continue
        live = files.get(key)
        if not live or str(live[1]) != path or (live[2].st_ino,live[2].st_size,live[2].st_mtime_ns) != (ino,size,mtime):
            # Until the rollouts agree with the primary ledger, prefer its confirmed counts.
            excluded.update(possible)
            continue
        try:
            if path.endswith('.zst') and scanner is None:
                excluded.update(possible)
                continue
            if scanner is not None:
                with subprocess.Popen([str(scanner), path, '0', 'zst' if path.endswith('.zst') else 'raw'],
                                      stdout=subprocess.PIPE, stderr=subprocess.DEVNULL) as child:
                    found = _matches(child.stdout, possible.values())
                    if child.wait() != 0:
                        excluded.update(possible)
                        continue
            else:
                with open(path, 'rb') as stream:
                    found = _matches(stream, possible.values())
        except OSError:
            excluded.update(possible)
            continue
        db.execute('INSERT OR REPLACE INTO desktop_generation_rollouts VALUES(?,?,?)',
                   (key, signature, json.dumps(sorted(found))))
        excluded.update(found)
    return excluded


def collect(db, home, files, scanner=None):
    """Return (daily model parts, directly measured thread IDs) in the caller's transaction."""
    _prepare(db)
    _read_logs(db, Path(home)/'Library/Logs/com.openai.codex')
    events = list(db.execute('SELECT id,time,day,model,fresh,cached,output FROM desktop_generation_events'))
    excluded = _rollout_matches(db, files, events, scanner)
    sums = {}
    for identity, _, day, model, fresh, cached, out in events:
        if identity not in excluded:
            parts = sums.setdefault((day, model), [0, 0, 0])
            parts[0] += fresh
            parts[1] += cached
            parts[2] += out
    return [(day, model, parts) for (day, model), parts in sorted(sums.items())], set()
