"""Join numeric sessions to local title indexes without reading conversation text."""
from collections import Counter, defaultdict
from contextlib import closing
from datetime import timedelta
import json
import sqlite3
from uuid import UUID

from providers import db_read


def session_id(key):
    try:
        return str(UUID(key.split('/', 2)[1]))
    except (IndexError, ValueError):
        return None


def titles(home, extra_homes, *, native_roots=None):
    found = {}

    def put(origin, key, title):
        if isinstance(title, str) and title.strip():
            found[(origin, key)] = ' '.join(title.split())[:200]

    def read_db(origin, path, query):
        if path.is_file():
            try:
                with closing(db_read(path)) as db:
                    for key, title in db.execute(query):
                        put(origin, key, title)
            except sqlite3.Error:
                pass

    for root in dict.fromkeys([home/'.codex', *extra_homes] if native_roots is None else extra_homes):
        for path in sorted(root.glob('state_*.sqlite')):
            if path.stem[6:].isdigit():
                read_db('codex', path, 'SELECT id,title FROM threads')
        try:
            with (root/'session_index.jsonl').open() as stream:
                for line in stream:
                    try:
                        item = json.loads(line)
                        if isinstance(item, dict): put('codex', item.get('id'), item.get('thread_name'))
                    except (ValueError, UnicodeError):
                        continue
        except OSError:
            pass
    anti = [(origin, home/'.gemini'/folder) for origin,folder in [('app','antigravity'),('cli','antigravity-cli')]] if native_roots is None else [
        (source, root.parent) for source,root in native_roots if source in ('app','cli')]
    for origin, directory in dict.fromkeys(anti):
        read_db(origin, directory/'conversation_summaries.db',
                'SELECT conversation_id,title FROM conversation_summaries')
    return found


def build(sessions, names, today):
    scopes = defaultdict(lambda: defaultdict(Counter))
    first = (today - timedelta(days=6)).isoformat()
    for origin, sid, days in sessions:
        if not sid: continue
        provider = {'codex':'codex', 'app':'anti', 'cli':'anti'}.get(origin)
        if provider is None: continue
        for day, count in days.items():
            if count <= 0: continue
            for key in [day, 'all'] + (['recent7'] if first <= day <= today.isoformat() else []):
                scopes[key][provider][(origin,sid)] += count
    result = {}
    for key, groups in scopes.items():
        result[key] = {}
        for provider, counts in groups.items():
            winners = sorted(counts.items(), key=lambda pair:(-pair[1],pair[0]))[:5]
            result[key][provider] = [dict(id=sid, origin=origin, provider=provider,
                                         title=names.get((origin,sid)), tokens=count)
                                     for (origin,sid),count in winners]
    return result
