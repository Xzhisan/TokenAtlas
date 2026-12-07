"""Read native Claude Code and Gemini CLI token records without retaining transcript content."""
import hashlib
import json
import os
import re
import sqlite3
from contextlib import closing
from datetime import datetime, timedelta, timezone
from pathlib import Path

ZONE = timezone(timedelta(hours=8))
PROVIDERS = ('claude', 'gemini')
LABEL = {'claude': 'Claude Code', 'gemini': 'Gemini CLI'}
UUID = re.compile(r'[0-9a-fA-F]{8}(?:-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}\Z')
MODEL = re.compile(r'[A-Za-z0-9][A-Za-z0-9._:/@-]{0,159}\Z')
CACHE = 'native-cli-usage-v1.sqlite'
SKIP = {'.git', 'node_modules', '.venv', 'venv', 'tool-results', 'shell-snapshots'}


def digest(*values):
    return hashlib.sha256('\0'.join(str(value) for value in values).encode('utf-8', 'surrogatepass')).digest()


def count(value):
    return value if type(value) is int and 0 <= value < 2**53 else 0


def day_of(value):
    if not isinstance(value, str):
        return None
    try:
        date = datetime.fromisoformat(value.replace('Z', '+00:00'))
        if date.tzinfo is None:
            return None
        return date.astimezone(ZONE).date().isoformat()
    except (ValueError, OverflowError):
        return None


def model_name(value):
    if isinstance(value, str) and MODEL.fullmatch(value) and not value.startswith(('sk-', 'AIza', 'ghp_', 'https:')):
        return value
    return '未注明模型'


def identifier(value):
    return value if isinstance(value, str) and 0 < len(value) <= 256 else None


def claude_event(row):
    message = row.get('message')
    if row.get('type') != 'assistant' or not isinstance(message, dict) or message.get('role', 'assistant') != 'assistant':
        return None
    usage = message.get('usage')
    if not isinstance(usage, dict):
        return None
    creation = count(usage.get('cache_creation_input_tokens'))
    buckets = usage.get('cache_creation')
    if 'cache_creation_input_tokens' not in usage and isinstance(buckets, dict):
        creation = count(buckets.get('ephemeral_5m_input_tokens')) + count(buckets.get('ephemeral_1h_input_tokens'))
    total = creation + sum(count(usage.get(key)) for key in ('input_tokens', 'cache_read_input_tokens', 'output_tokens'))
    stamp = row.get('timestamp')
    day = day_of(stamp)
    if not day or not total or message.get('model') == '<synthetic>':
        return None
    model = model_name(message.get('model'))
    # Claude emits multiple rows (and mirrored forks) for one assistant message.
    # Prefer the server message ID even if some copies lack the request ID.
    event = identifier(message.get('id')) or identifier(row.get('requestId')) or identifier(row.get('uuid'))
    if not event:
        return None
    return digest(event), day, model, total


def gemini_event(row, session):
    if row.get('type') not in ('gemini', 'model') and row.get('role') != 'model':
        return None
    usage = row.get('tokens')
    if not isinstance(usage, dict):
        usage = row.get('usageMetadata')
    if not isinstance(usage, dict):
        return None
    total = count(usage.get('total')) or count(usage.get('totalTokenCount'))
    if not total:
        # Gemini input already includes cached input. Thought and tool-use tokens
        # are separate from candidates and user prompt tokens respectively.
        total = sum(count(usage.get(short, usage.get(long))) for short, long in (
            ('input', 'promptTokenCount'), ('output', 'candidatesTokenCount'),
            ('thoughts', 'thoughtsTokenCount'), ('tool', 'toolUsePromptTokenCount')))
    stamp = row.get('timestamp')
    day = day_of(stamp)
    if not total or not day:
        return None
    model = model_name(row.get('model'))
    event = identifier(row.get('id')) or identifier(row.get('messageId'))
    # Older messages without IDs still have a timestamp in their session.
    # Native message UUIDs are global: a resumed/forked session may checkpoint
    # the original message under a new session ID. Scope short legacy IDs locally.
    if event and UUID.fullmatch(event):
        key = digest('uuid', event.lower())
    else:
        key = digest(session, event or stamp, '' if event else model)
    return key, day, model, total


def interaction(provider, row):
    """An actual chat participant spoke or responded. Ignore transcript maintenance."""
    kind = row.get('type')
    if provider == 'claude':
        message = row.get('message')
        if (kind not in ('user', 'assistant') or not isinstance(message, dict)
                or message.get('role') != kind or message.get('model') == '<synthetic>'
                or any(row.get(flag) for flag in ('isMeta', 'isCompactSummary', 'isApiErrorMessage',
                                                  'isVisibleInTranscriptOnly', 'toolUseResult'))):
            return False
        content = message.get('content')
        if kind == 'user':
            # Claude wraps tool results and local command notices in the user role.
            parts = content if isinstance(content, list) else [{'type':'text', 'text':content}]
            for part in parts:
                if not isinstance(part, dict):
                    continue
                if part.get('type') in ('image', 'document'):
                    return True
                text = part.get('text')
                if part.get('type') == 'text' and isinstance(text, str) and text.strip() and not text.lstrip().startswith((
                        '<local-command-', '<command-name>', '<command-message>', '<system-reminder>', '<task-notification>')):
                    return True
            return False
        if isinstance(content, str) and content.strip():
            return True
        if isinstance(content, list) and any(isinstance(part, dict) and
                (part.get('text') or part.get('thinking') or part.get('type') in ('tool_use', 'redacted_thinking'))
                for part in content):
            return True
        return bool(identifier(message.get('id')) and isinstance(message.get('usage'), dict))

    if kind not in ('user', 'gemini', 'model'):
        return False
    content = row.get('content')
    parts = content if isinstance(content, list) else [content]
    for part in parts:
        if isinstance(part, str) and part.strip():
            return True
        if isinstance(part, dict) and (part.get('text') or part.get('inlineData') or part.get('fileData')
                                     or (kind != 'user' and part.get('functionCall'))):
            return True
    return kind != 'user' and bool(identifier(row.get('id')) and
                                  (isinstance(row.get('tokens'), dict) or row.get('thoughts') or row.get('toolCalls')))


def observation(provider, row, session):
    event = claude_event(row) if provider == 'claude' else gemini_event(row, session)
    if event:
        return event[1], event
    day = day_of(row.get('timestamp'))
    if day and interaction(provider, row):
        return day, None
    return None


def roots_for(home, custom, provider):
    home = Path(home)
    if provider == 'claude':
        roots = [home/'.claude/projects']
        configured = os.environ.get('CLAUDE_CONFIG_DIR')
        if configured:
            roots.append(Path(configured).expanduser()/'projects')
    else:
        roots = [home/'.gemini/tmp']
        configured = os.environ.get('GEMINI_CLI_HOME')
        if configured:
            base = Path(configured).expanduser()
            roots.append(base/'.gemini/tmp')
            if base.name == '.gemini':
                roots.append(base/'tmp')
    values = custom.get(provider, [])
    if isinstance(values, (str, os.PathLike)):
        values = [values]
    for value in values if isinstance(values, (list, tuple, set)) else ():
        if not isinstance(value, (str, os.PathLike)) or not value:
            continue
        root = Path(value).expanduser()
        children = ('projects', '.claude/projects') if provider == 'claude' else ('tmp', '.gemini/tmp')
        standard = [root/suffix for suffix in children if (root/suffix).is_dir()]
        # A selected home/config root should only be searched inside native log folders.
        if standard:
            roots.extend(standard)
        elif root.resolve() not in (home.resolve(), Path('/')) and root.name not in ('.claude', '.gemini'):
            roots.append(root)
    return sorted({root.resolve() for root in roots}, key=str)


def discover(home, custom, issues):
    files, evidence = {}, {}
    for provider in PROVIDERS:
        for root in roots_for(home, custom, provider):
            if not root.is_dir():
                continue
            found = False
            def unreadable(_error):
                issues.add(LABEL[provider] + ' · 部分会话目录暂时无法读取')
            for folder, directories, names in os.walk(root, onerror=unreadable):
                directories[:] = [d for d in directories if d not in SKIP and not d.startswith('.')]
                for name in names:
                    if provider == 'claude':
                        matches = name.endswith('.jsonl') and name != 'history.jsonl'
                    else:
                        main = name.startswith('session-') and name.endswith(('.json', '.jsonl'))
                        subagent = Path(folder).parent.name == 'chats' and name.endswith('.jsonl')
                        matches = main or subagent
                    if not matches:
                        continue
                    path = Path(folder)/name
                    files[digest(provider, str(path))] = (provider, path)
                    found = True
            if found:
                evidence.setdefault(provider, []).append(str(root))
    return files, evidence


def jsonl(stream, start, provider, session):
    stream.seek(start)
    offset = start
    for line in stream:
        end = stream.tell()
        if line.endswith(b'\n'):
            offset = end
        try:
            row = json.loads(line)
        except (ValueError, UnicodeError, RecursionError):
            continue
        if not isinstance(row, dict):
            continue
        if provider == 'claude':
            event = observation(provider, row, session)
        else:
            # Session metadata, checkpoint and standalone message records share one
            # append-only stream. A rewind or a content/tool patch doesn't refund tokens.
            meta = row.get('$set')
            if not isinstance(meta, dict):
                meta = row
            if identifier(meta.get('sessionId')):
                session = digest(meta['sessionId']).hex()
            messages = meta.get('messages')
            if isinstance(messages, list):
                for message in messages:
                    if isinstance(message, dict):
                        checkpoint_event = observation(provider, message, session)
                        if checkpoint_event:
                            yield checkpoint_event
                continue
            payload = row.get('message') if isinstance(row.get('message'), dict) else row
            event = observation(provider, payload, session)
        if event:
            yield event
    return offset, session


def anchor(stream, offset):
    # Guard the append fast path against an in-place rewrite, truncation and rotation.
    stream.seek(max(0, offset - 128))
    tail = stream.read(min(128, offset))
    stream.seek(0)
    return hashlib.sha256(stream.read(min(128, offset)) + tail).digest()


def store_event(db, key, provider, row, modified):
    event, day, model, tokens = row
    # Only revise the two affected daily-model buckets. A busy transcript must
    # not cause a full history scan every time the desktop collector wakes up.
    lookup = '''SELECT day,model,tokens FROM events WHERE provider=? AND event=?
                ORDER BY revision DESC,tokens DESC,day,model,file LIMIT 1'''
    identity = (provider, event)
    previous = db.execute(lookup, identity).fetchone()
    change = db.execute("""INSERT INTO events VALUES (?,?,?,?,?,?,0) ON CONFLICT(file,event)
        DO UPDATE SET day=excluded.day,model=excluded.model,tokens=excluded.tokens,revision=?
        WHERE excluded.tokens > events.tokens OR (excluded.provider='gemini'
              AND (excluded.tokens,excluded.model,excluded.day) != (events.tokens,events.model,events.day))
              OR (excluded.tokens=events.tokens AND events.model='未注明模型' AND excluded.model!='未注明模型')""",
        (key, provider, event, day, model, tokens, modified))
    if not change.rowcount:
        return
    current = db.execute(lookup, identity).fetchone()
    if previous == current:
        return
    if previous:
        old_day, old_model, old_tokens = previous
        db.execute('UPDATE summary SET tokens=tokens-? WHERE provider=? AND day=? AND model=?',
                   (old_tokens, provider, old_day, old_model))
    new_day, new_model, new_tokens = current
    db.execute('''INSERT INTO summary VALUES (?,?,?,?) ON CONFLICT(provider,day,model)
                  DO UPDATE SET tokens=summary.tokens+excluded.tokens''', (provider,new_day,new_model,new_tokens))


def update_file(db, key, provider, path, stamp, old, today):
    with path.open('rb') as stream:
        initial = os.fstat(stream.fileno())
        live = (initial.st_dev, initial.st_ino, initial.st_size, initial.st_mtime_ns)
        if live != stamp:
            raise OSError('file changed')
        # Both CLIs append JSONL records. Legacy Gemini JSON is a whole-session document.
        append = (path.suffix == '.jsonl' and old and old[0:2] == stamp[0:2] and stamp[2] > old[2]
                  and old[7] is not None and old[4] > 0 and anchor(stream, old[4]) == old[5])
        start = old[4] if append else 0
        session = old[6] if append else digest(path.stem).hex()
        if not append:
            # Reread rewritten files and correct individual events. Log rotation,
            # compaction or retention cannot undo an already measured request.
            stream.seek(0)
        # NULL marks files indexed by a version that only read token records.
        # Replay those files once even when unchanged; their counts are already current.
        only_activity = old is not None and old[:4] == stamp and old[7] is None
        latest = (old[7] or '') if old else ''
        if path.suffix == '.jsonl':
            reader = jsonl(stream, start, provider, session)
        else:
            content = json.load(stream)
            messages = content.get('messages') if isinstance(content, dict) else None
            if not isinstance(messages, list):
                raise ValueError('unrecognized session')
            session = digest(identifier(content.get('sessionId')) or path.stem).hex()
            reader = (observation(provider, row, session) for row in messages if isinstance(row, dict))
        while True:
            try:
                row = next(reader)
            except StopIteration as end:
                if end.value is None:
                    offset = stamp[2]
                else:
                    offset, session = end.value
                break
            if row:
                day, event = row
                if day <= today:
                    latest = max(latest, day)
                if event and not only_activity:
                    store_event(db, key, provider, event, stamp[3])
        # Never commit a mix of two file revisions. The next collection retries.
        final = os.fstat(stream.fileno())
        if live != (final.st_dev, final.st_ino, final.st_size, final.st_mtime_ns):
            raise OSError('file changed')
        mark = anchor(stream, offset) if path.suffix == '.jsonl' else None
        db.execute('''INSERT OR REPLACE INTO files
            (file,provider,device,inode,size,mtime,offset,anchor,scope,last_activity_day)
            VALUES (?,?,?,?,?,?,?,?,?,?)''', (key, provider, *stamp, offset, mark, session, latest))


def collect(home, state, custom_roots=None, *, activity_days=None):
    """Return counts, evidence roots and issues. Populate activity_days from dated interactions if supplied."""
    issues = set()
    files, evidence = discover(home, custom_roots if isinstance(custom_roots, dict) else {}, issues)
    cache = Path(state)/CACHE
    if not files and not cache.exists():
        return {}, evidence, sorted(issues)
    totals = {}
    today = datetime.now(ZONE).date().isoformat()
    latest = {}
    try:
        cache.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
        if not cache.exists():
            cache.touch(mode=0o600, exist_ok=True)
        with closing(sqlite3.connect(cache, timeout=5)) as db, db:
            db.execute('BEGIN IMMEDIATE')
            db.execute('''CREATE TABLE IF NOT EXISTS files (file BLOB PRIMARY KEY,provider TEXT,
                device INTEGER,inode INTEGER,size INTEGER,mtime INTEGER,offset INTEGER,anchor BLOB,scope TEXT,last_activity_day TEXT)''')
            if 'last_activity_day' not in {row[1] for row in db.execute('PRAGMA table_info(files)')}:
                db.execute('ALTER TABLE files ADD COLUMN last_activity_day TEXT')
            db.execute('''CREATE TABLE IF NOT EXISTS events (file BLOB,provider TEXT,event BLOB,
                day TEXT,model TEXT,tokens INTEGER,revision INTEGER,PRIMARY KEY(file,event)) WITHOUT ROWID''')
            db.execute('''CREATE INDEX IF NOT EXISTS events_identity ON events
                          (provider,event,revision DESC,tokens DESC,day,model,file)''')
            db.execute('''CREATE TABLE IF NOT EXISTS summary (provider TEXT,day TEXT,model TEXT,tokens INTEGER,
                          PRIMARY KEY(provider,day,model)) WITHOUT ROWID''')
            existing = dict((row[0], row[1:]) for row in db.execute('SELECT file,device,inode,size,mtime,offset,anchor,scope,last_activity_day FROM files'))
            for key, (provider, path) in files.items():
                try:
                    info = path.stat()
                    stamp = (info.st_dev, info.st_ino, info.st_size, info.st_mtime_ns)
                    old = existing.get(key)
                    if old and old[:4] == stamp and old[7] is not None:
                        continue
                    db.execute('SAVEPOINT transcript')
                    try:
                        update_file(db, key, provider, path, stamp, old, today)
                    except BaseException:
                        db.execute('ROLLBACK TO transcript')
                        raise
                    finally:
                        db.execute('RELEASE transcript')
                except (OSError, ValueError, OverflowError, RecursionError):
                    issues.add(LABEL[provider] + ' · 部分会话记录待重新读取')
            for provider, day, model, tokens in db.execute('SELECT provider,day,model,tokens FROM summary WHERE tokens>0'):
                totals.setdefault(provider, {}).setdefault(day, {})[model] = tokens
            if activity_days is not None:
                latest = dict(db.execute("""SELECT provider,MAX(last_activity_day) FROM files
                    WHERE last_activity_day>'' GROUP BY provider"""))
                for provider, rows in totals.items():
                    dated = [day for day in rows if day <= today]
                    if dated:
                        latest[provider] = max(latest.get(provider, ''), max(dated))
        if activity_days is not None:
            activity_days.update(latest)
    except (OSError, sqlite3.Error):
        issues.add('本机 CLI 用量索引暂时无法读取')
    return totals, evidence, sorted(issues)
