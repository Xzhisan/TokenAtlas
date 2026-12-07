"""Read official CLI quota windows and keep the last successful sample per provider."""
import concurrent.futures
import json
import os
import selectors
import shutil
import subprocess
import time
import urllib.request
from pathlib import Path

import codex_quota
import providers


class QuotaError(Exception):
    """A credential-free diagnostic suitable for the dashboard."""


def command_environment():
    # GUI jobs may lack the proxy environment already configured in macOS.
    env = os.environ.copy()
    existing = {k.lower() for k in env}
    system_proxies = getattr(urllib.request, 'getproxies_macosx_sysconf', urllib.request.getproxies)
    for scheme, url in system_proxies().items():
        if scheme in ('http', 'https') and scheme + '_proxy' not in existing:
            env[scheme.upper() + '_PROXY'] = url
    return env


def transport_error(raw):
    message = raw.lower()
    if any(word in message for word in ('eof', 'connection reset', 'broken pipe')):
        return '服务连接中断'
    if any(word in message for word in ('timed out', 'timeout', 'deadline exceeded')):
        return '服务响应超时'
    if any(word in message for word in ('unauthenticated', 'not logged in', 'unauthorized', '401')):
        return '当前登录状态不可用'
    if '429' in message or 'too many requests' in message:
        return '服务暂时限制查询频率'
    return '官方额度查询未成功'


def antigravity(executable, home, env):
    reply = subprocess.run([str(executable), 'usage', '--json'], cwd=home, env=env,
                           stdin=subprocess.DEVNULL, capture_output=True, timeout=15)
    if reply.returncode:
        raise QuotaError(transport_error((reply.stderr or reply.stdout).decode(errors='replace')))
    payload = json.loads(reply.stdout)
    return providers.ag_quota_rows(payload)


def codex(executable, home, env):
    args = [str(executable), 'app-server', '--listen', 'stdio://']
    proc = subprocess.Popen(args, cwd=home, env=env, stdin=subprocess.PIPE,
                            stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)

    def send(message):
        proc.stdin.write(json.dumps(message).encode() + b'\n')
        proc.stdin.flush()

    replies = {}
    try:
        send({'id': 1, 'method': 'initialize', 'params': {
            'clientInfo': {'name': 'tokenatlas', 'title': 'TokenAtlas', 'version': '1'}}})
        deadline = time.monotonic() + 12
        pending = b''
        with selectors.DefaultSelector() as selector:
            selector.register(proc.stdout, selectors.EVENT_READ)
            while 2 not in replies or 3 not in replies:
                if not selector.select(max(0, deadline - time.monotonic())) or time.monotonic() >= deadline:
                    raise QuotaError('服务响应超时')
                chunk = os.read(proc.stdout.fileno(), 65536)
                if not chunk:
                    raise QuotaError('官方服务提前结束')
                pending += chunk
                while b'\n' in pending:
                    line, pending = pending.split(b'\n', 1)
                    response = json.loads(line)
                    key = response.get('id')
                    if key not in (1, 2, 3) or 'method' in response:
                        continue
                    if 'error' in response:
                        raise QuotaError(transport_error(str(response['error'].get('message', ''))))
                    if key == 1:
                        send({'method': 'initialized'})
                        send({'id': 2, 'method': 'account/read', 'params': {'refreshToken': False}})
                        send({'id': 3, 'method': 'account/rateLimits/read',
                              'params': {'excludeResetCreditDetails': True}})
                    else:
                        replies[key] = response['result']
        return codex_quota.official_sample(replies[2], replies[3], time.time())
    finally:
        try:
            proc.stdin.close()
        except BrokenPipeError:
            pass
        try:
            proc.wait(timeout=0.5)
        except subprocess.TimeoutExpired:
            proc.terminate()
            try:
                proc.wait(timeout=1)
            except subprocess.TimeoutExpired:
                proc.kill()
                proc.wait()
        proc.stdout.close()


class Refresh:
    def __init__(self, state, home, pool, *, force, requested, cached_only=False, sources=None):
        self.path = state / 'quota-cache-v1.json'
        self.cache = providers.load(self.path, {})
        self.jobs = {}
        if cached_only:
            return
        checks = self.cache.get('checks', {})
        for name, cli, fetch, interval in [('anti', 'agy', antigravity, 60), ('codex', 'codex', codex, 300)]:
            if sources is not None:
                if name not in sources.remote:
                    continue
                executable = sources.clis[name]
            else:
                executable = home / '.local/bin' / cli
                if not executable.is_file() and home == Path.home():
                    found = shutil.which(cli)
                    if found:
                        executable = Path(found)
            scopes = (sources.codex_quota_homes if sources and name == 'codex' else {}) or {name:None}
            for key, root in scopes.items():
                previous = checks.get(key, {})
                last = previous.get('checked', self.cache.get('attempt', 0) if name == 'anti' else 0)
                failures = previous.get('failures', 0)
                delay = min(300, 60 * 2 ** min(failures - 1, 3)) if failures else interval
                if last >= requested or (not force and time.time() - last < delay):
                    continue
                if not executable.is_file():
                    continue
                env = command_environment()
                if root is not None:
                    env['CODEX_HOME'] = str(root)
                self.jobs[pool.submit(fetch, executable, home, env)] = key

    def collect_ready(self):
        ready = [job for job in self.jobs if job.done()]
        for job in ready:
            name = self.jobs.pop(job)
            checks = self.cache.setdefault('checks', {})
            previous = checks.get(name, {})
            try:
                value = job.result()
            except QuotaError as error:
                issue = str(error)
            except subprocess.TimeoutExpired:
                issue = '服务响应超时'
            except FileNotFoundError:
                issue = '未找到官方命令'
            except (OSError, ValueError, KeyError, TypeError, AttributeError):
                issue = '额度回包或来源不可用'
            else:
                self.cache[name] = value
                issue = None
            now = time.time()
            checks[name] = {'checked': now, 'failures': previous.get('failures', 0) + 1 if issue else 0,
                            'error': issue}
            if name == 'anti':
                self.cache['attempt'] = now
        if ready:
            providers.atomic_import(self.path, self.cache)
        return bool(ready)

    def completions(self):
        return concurrent.futures.as_completed(tuple(self.jobs))
