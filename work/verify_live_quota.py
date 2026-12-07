"""Verify live quota publication, failures and coalescing without a vendor account."""
import concurrent.futures
import datetime as dt
import json
import sys
import tempfile
import threading
import time
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent / 'src'))
import codex_quota
import collect
import live_quota
import providers


def ag_reply(fraction):
    window = {'id': 'gemini-week', 'remainingFraction': fraction, 'resetTime': time.time() + 7200}
    return {'command': {'data': {'groups': [{'id':'gemini', 'buckets':[window]}]}}}


def official(user, used):
    window = {'usedPercent': used, 'windowDurationMins': 10080, 'resetsAt': time.time() + 3600}
    return codex_quota.official_sample({'userId': user}, {'accountId': 'work', 'rateLimits': {
        'limitId': 'codex', 'primary': window}}, time.time())


def snapshot(state):
    return providers.load(state / 'summary.json', {})


def rows(obj):
    return {r['provider']: r for r in obj.get('balances', [])}


now = time.time()
weekly = {'id':'3p-week','remainingFraction':.14,'resetTime':now+5*86400}
short = {'id':'3p-5h','remainingFraction':0,'resetTime':now+1800}
def group(windows):
    return {'command':{'data':{'groups':[{'id':'3p','displayName':'Third Party','buckets':windows}]}}}
for windows in ([weekly,short],[short,weekly]):
    row, = providers.ag_quota_rows(group(windows))
    assert row['primaryWindow']=='周' and abs(row['value']-14)<1e-6 and row['reset']==weekly['resetTime']
    assert len(row['windows'])==2
    legacy = dict(row, primaryWindow='5 小时', value=0, reset=short['resetTime'])
    with tempfile.TemporaryDirectory() as work:
        root = Path(work)
        result = providers.read_sources(root,root,{},quota_cache={'anti':[legacy]})
        assert result['balances'] == [row]
        assert {t['label'] for t in result['quotaTracks']['anti/3p']}=={'周','5 小时'}
assert not providers.ag_quota_rows(group([short]))
assert not providers.ag_quota_rows(group([dict(weekly,resetTime=now-1),short]))
assert providers.ag_quota_rows(group([dict(weekly,remainingFraction=0),dict(short,remainingFraction=1)]))[0]['value']==0

with tempfile.TemporaryDirectory() as folder:
    home = Path(folder)
    state = home / 'state'
    state.mkdir()
    cli_dir = home / '.local/bin'
    cli_dir.mkdir(parents=True)
    for name in ('agy', 'codex'):
        (cli_dir / name).touch(mode=0o755)
    roots = [(name, home / name) for name in ('codex', 'app', 'cli')]
    for _, path in roots:
        path.mkdir()
    event = {'type':'PLANNER_RESPONSE','created_at':dt.datetime.now(dt.timezone.utc).isoformat(),
             'model':'fixture', 'input_tokens':7, 'cache_read_tokens':2, 'output_tokens':1}
    (home / 'app/transcript.jsonl').write_text(json.dumps(event) + '\n')
    old = providers.ag_quota_rows(ag_reply(.91))
    old[0]['observed'] -= 720
    providers.atomic_import(state / 'quota-cache-v1.json', {'attempt':time.time(),'anti':old})
    release, started = threading.Event(), threading.Event()

    def slow_anti(*args):
        started.set()
        assert release.wait(6)
        return providers.ag_quota_rows(ag_reply(0))

    with mock.patch.object(collect, 'HOME', home), mock.patch.object(collect, 'ROOTS', roots), \
            mock.patch.object(collect, 'REPORT_DIR', home/'none'), \
            mock.patch.object(live_quota, 'antigravity', side_effect=slow_anti) as anti, \
            mock.patch.object(live_quota, 'codex', side_effect=lambda *args: official('A', 64)) as cx, \
            concurrent.futures.ThreadPoolExecutor(max_workers=2) as pool:
        task = pool.submit(collect.collect, state, home/'scanner', True)
        try:
            assert started.wait(3)
            deadline = time.monotonic() + 4
            while time.monotonic() < deadline:
                interim = snapshot(state)
                if 'codex' in rows(interim):
                    break
                time.sleep(.02)
            assert list(interim['days'].values()) == [[0, 10]]
            assert rows(interim)['codex']['value'] == 36 and rows(interim)['anti']['observed'] == old[0]['observed']
            # A manual request during the slow check joins its result.
            waiting = pool.submit(collect.collect, state, home/'scanner', True)
            time.sleep(.06)
        finally:
            release.set()
        task.result(timeout=5)
        waiting.result(timeout=5)
        assert anti.call_count == 1
        measured = rows(snapshot(state))['anti']
        assert measured['value'] == 0 and measured['observed'] > old[0]['observed']
        anti.side_effect = live_quota.QuotaError('服务连接中断')
        collect.collect(state, home/'scanner', True)
        failed = snapshot(state)
        assert rows(failed)['anti'] == measured
        assert 'Antigravity 额度 · 服务连接中断' in failed['adapterIssues']
        collect.collect(state, home/'scanner')
        assert anti.call_count == 2
        anti.side_effect = lambda *args: providers.ag_quota_rows(ag_reply(.3))
        cx.side_effect = lambda *args: official('B', 71)
        collect.collect(state, home/'scanner', True)
        recovered = snapshot(state)
        assert not recovered['adapterIssues'] and rows(recovered)['anti']['value'] == 30
        accounts = rows(recovered)['codex']['accounts']
        assert [(a['slot'], a['value']) for a in accounts] == [(1, 36), (2, 29)]
        assert recovered['days'] == interim['days']
        # A desktop tick sees new tokens and consumes cached quotas even when both official checks are due.
        cache_path = state / 'quota-cache-v1.json'
        cache = providers.load(cache_path, {})
        for check in cache['checks'].values():
            check['checked'] -= 7200
        providers.atomic_import(cache_path, cache)
        with (home / 'app/transcript.jsonl').open('a') as log:
            log.write(json.dumps(event) + '\n')
        calls = (anti.call_count, cx.call_count)
        with mock.patch.object(collect.community, 'client') as board:
            collect.collect(state, home/'scanner', local_only=True)
            board.assert_not_called()
        local = snapshot(state)
        assert list(local['days'].values()) == [[0, 20]]
        assert rows(local) == rows(recovered) and providers.load(cache_path, {}) == cache
        assert (anti.call_count, cx.call_count) == calls
    try:
        official(None, 90)
        raise AssertionError('missing user identity must not be guessed')
    except ValueError:
        pass
print('Verified independent publication, cache migration, forced refresh, concurrent requests, zero, failure, retry, recovery and account isolation.')
