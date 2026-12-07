"""Locate supported records without enumerating unrelated user directories."""
import hashlib
import json
import os
import pwd
import shutil
from pathlib import Path

from providers import PROVIDERS


def paths_for(value, home):
    if not isinstance(value, list):
        return []
    paths = []
    for entry in value:
        if not isinstance(entry, str) or not entry.strip() or '\x00' in entry:
            continue
        if entry == '~' or entry.startswith('~/'):
            entry = str(home / entry[2:])
        path = Path(entry)
        if path.is_absolute():
            try:
                paths.append(path.resolve())
            except (OSError, RuntimeError):
                continue
    return list(dict.fromkeys(paths))


def read_config(path, default):
    try:
        return json.loads(path.read_bytes())
    except (OSError, ValueError):
        return default


class Sources:
    def __init__(self, home, state, native_roots, report_dir):
        config = read_config(state / 'source-paths.json', {})
        self.custom = {p: paths_for(config.get(p), home) for p in PROVIDERS} if isinstance(config, dict) else {}
        self.paths = {}
        self.roots = []
        self.codex_homes = []
        self.reports = []
        self.ides = {'cursor': [], 'devin': []}
        self.imports = {}
        self.clis = {}
        self.remote = set()
        self.desktop_logs = home / 'Library/Logs/com.openai.codex'

        def evidence(provider, path):
            self.paths.setdefault(provider, []).append(str(path))

        for source, root in native_roots:
            if root.is_dir():
                self.roots.append((source, root))
                evidence('codex' if source == 'codex' else 'anti', root)
        default_home = home / '.codex'
        env = paths_for([os.environ.get('CODEX_HOME')], home)
        legacy = paths_for(read_config(state/'codex-homes.json', []), home)
        for path in dict.fromkeys([*env, default_home, *legacy, *self.custom.get('codex', [])]):
            root = path.parent if path.name in ('sessions', 'archived_sessions') else path
            if not root.is_dir():
                continue
            if any((root / name).exists() for name in (
                    'sessions', 'archived_sessions', 'auth.json', 'session_index.jsonl', 'sqlite/codex.db',
                    'log', 'logs', 'config.toml', 'logs_1.sqlite', 'logs_2.sqlite')):
                self.codex_homes.append(root)
                evidence('codex', root)
                self.roots.extend(('codex', root/name) for name in ('sessions','archived_sessions') if (root/name).is_dir())
        if self.desktop_logs.is_dir():
            evidence('codex', self.desktop_logs)

        def report(path):
            if path.is_file() and path not in self.reports:
                self.reports.append(path)
        for path in [report_dir/'index.html', home/'Desktop/Antigravity Token 统计.html', report_dir/'latest_stats.json']:
            report(path)
        for path in self.custom.get('anti', []):
            if path.is_file():
                if path.suffix.lower() in ('.html', '.htm') or path.name == 'latest_stats.json':
                    report(path)
                continue
            if not path.is_dir():
                continue
            for data in (path, path/'antigravity', path/'antigravity-cli'):
                root = data if data.name == 'brain' else data/'brain'
                if root.is_dir():
                    source = 'cli' if 'cli' in root.parent.name.lower() else 'app'
                    self.roots.append((source, root))
                    evidence('anti', root)
            for directory in (path, path/'scratch/antigravity-token-stats'):
                report(directory/'index.html')
                report(directory/'latest_stats.json')

        # Installation is evidence of availability, never evidence of billed tokens.
        apps = {'codex':('Codex',), 'anti':('Antigravity',), 'cursor':('Cursor',),
                'devin':('Devin','Windsurf'), 'claude':('Claude',), 'gemini':('Gemini',), 'kimi':('Kimi',)}
        local_user = home == Path(pwd.getpwuid(os.getuid()).pw_dir)
        app_folders = [home/'Applications'] + ([Path('/Applications')] if local_user else [])
        for provider, names in apps.items():
            for directory in app_folders:
                for name in names:
                    app = directory/(name+'.app')
                    if (app/'Contents/Info.plist').is_file():
                        evidence(provider, app)
        local_context = {'codex':bool(self.codex_homes or any(s=='codex' for s,_ in self.roots)),
                         'anti':any(s in ('app','cli') for s,_ in self.roots)
                                or (home/'.gemini/antigravity-cli').is_dir()}
        for provider, program in [('codex','codex'), ('anti','agy'), ('claude','claude'), ('gemini','gemini')]:
            paths = [home/'.local/bin'/program]
            if local_user:
                found = shutil.which(program)
                if found:
                    paths.append(Path(found))
                paths.extend(Path(directory)/program for directory in ('/opt/homebrew/bin','/usr/local/bin'))
            for path in paths:
                if path.is_file() and os.access(path, os.X_OK):
                    self.clis[provider] = path
                    if local_context.get(provider):
                        self.remote.add(provider)
                    evidence(provider, path)
                    break

        for provider, name in [('cursor', 'Cursor'), ('devin','Devin')]:
            bases = [home/'Library/Application Support'/name, home/'.config'/name, *self.custom.get(provider, [])]
            for base in bases:
                for folder in (base/'User/globalStorage', base/'globalStorage', base):
                    for filename in ('state.vscdb','state.vscdb.backup') if provider == 'devin' else ('state.vscdb',):
                        db = base if base.name == filename else folder/filename
                        if db.is_file() and db not in self.ides[provider]:
                            self.ides[provider].append(db)
                            evidence(provider, db)
        for provider, entries in self.custom.items():
            for path in entries:
                # A directory explicitly selected as a source may carry its normalized provider export.
                file = path/(provider+'.json') if path.is_dir() else path
                if file.name in ('auth.json','config.json','credentials.json','.credentials.json','latest_stats.json'):
                    continue
                if file.is_file() and (file.suffix.lower() == '.json' or provider == 'cursor' and file.suffix.lower() == '.csv'):
                    if file not in self.imports.setdefault(provider, []):
                        self.imports[provider].append(file)

        self.roots = list(dict.fromkeys(self.roots))
        self.codex_homes = list(dict.fromkeys(self.codex_homes))
        self.codex_quota_homes = {}
        if self.codex_homes:
            self.codex_quota_homes['codex'] = self.codex_homes[0]
            for root in self.codex_homes[1:]:
                if (root/'auth.json').is_file():
                    key = 'codex-' + hashlib.sha256(os.fsencode(root)).hexdigest()[:24]
                    self.codex_quota_homes[key] = root
        self.paths = {provider:list(dict.fromkeys(entries)) for provider,entries in self.paths.items()}
