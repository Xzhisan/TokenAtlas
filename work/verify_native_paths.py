"""Exercise native discovery and export reconciliation with synthetic local accounts."""
import json
import os
import sys
import time
from contextlib import ExitStack
from pathlib import Path
from tempfile import TemporaryDirectory
from unittest.mock import patch
from uuid import UUID

SRC = Path(__file__).resolve().parent/'src'
sys.path.insert(0, str(SRC))
import codex_quota
import collect
import discovery
import live_quota
import providers

DAY = '2026-03-07'
YESTERDAY = '2026-03-06'
STAMP = '2026-03-07T05:00:00Z'
SCAN = SRC.parent/'build/token-scan'

def save(path, obj):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(obj)+'\n')

def rollout(root, n, sid):
    file = root/'sessions'/('rollout-2026-03-07T08-00-00-'+str(UUID(int=sid))+'.jsonl')
    save(file, {'timestamp':STAMP, 'type':'event_msg', 'payload':{'type':'token_count', 'info':{
        'model':'native', 'last_token_usage':{'total_tokens':n}, 'total_token_usage':{'total_tokens':n}}}})
    return file

with TemporaryDirectory() as tmp, ExitStack() as stack:
    home = Path(tmp)
    state = home/'state'
    user = home/'runtime-home'
    other = home/'account-b'
    legacy = home/'legacy'
    app = home/'ag/brain'
    cli = home/'ag/antigravity-cli/brain'
    stack.enter_context(patch.multiple(collect, HOME=home, ROOTS=[], REPORT_DIR=home/'no-report'))
    stack.enter_context(patch.dict(os.environ, {'CODEX_HOME':str(user)}))
    save(state/'source-paths.json', {'codex':[str(other/'sessions')], 'anti':[str(app),str(home/'ag')]})
    save(state/'codex-homes.json',[str(legacy)])
    for root, n in [(user,17), (other,23), (legacy,7)]:
        rollout(root,n,n)
    # A duplicate visible from another HOME is still the same Codex rollout.
    rollout(other,17,17)
    save(other/'auth.json',{})  # Presence only. A synthetic official reply identifies the account.
    for root,n in [(app,11),(cli,3)]:
        save(root/str(UUID(int=2))/'transcript.jsonl',
             {'type':'PLANNER_RESPONSE','created_at':STAMP,'input_tokens':n,'cache_read_tokens':0,'output_tokens':0,'model':'native'})
    for provider in ('anti','codex'):
        file = home/(provider+'.json')
        save(file, {'provider':provider,'version':1,
                    'days':{DAY:{'export-overlap':999},YESTERDAY:{'import-only':8}}})
        providers.install_export(file,state)
    views = []
    def read():
        snap=json.loads((state/'summary.json').read_bytes())
        assert snap['days'][DAY] == [47,14] and snap['days'][YESTERDAY] == [8,8]
        assert snap['models'][DAY] == [{'native':47},{'native':14}]
        assert snap['models'][YESTERDAY] == [{'import-only':8},{'import-only':8}]
        assert not snap['extraDays'] and not snap['issues']
        assert set(snap['sourceDiscovery']) == {'codex','anti'}
        assert all(p['hasUsage'] for p in snap['sourceDiscovery'].values())
        views.append(snap)
    collect.collect(state,SCAN,local_only=True)
    read()
    binary=home/'.local/bin/codex'
    binary.parent.mkdir(parents=True)
    binary.touch(mode=0o755)
    homes=set()
    def official(executable, cwd, env):
        root=Path(env['CODEX_HOME'])
        homes.add(root)
        window={'usedPercent':10,'windowDurationMins':10080,'resetsAt':time.time()+7200}
        return codex_quota.official_sample({'userId':root.name},{'accountId':'fixture','rateLimits':{'primary':window}},time.time())
    with patch.object(live_quota,'codex',side_effect=official):
        collect.collect(state,SCAN,force_quotas=True)
    read()
    assert homes == {user.resolve(),other.resolve()}, homes
    rings=[r for r in views[-1]['balances'] if r['provider']=='codex']
    assert len(rings)==1 and rings[0]['value']==180 and len(rings[0]['accounts'])==2
    collect.collect(state,SCAN,local_only=True)
    read()
    assert views[-1]['balances']==views[-2]['balances']
    # Removing directories stops discovery but does not discard native accounting.
    save(state/'source-paths.json', {})
    save(state/'codex-homes.json', [])
    collect.collect(state,SCAN,local_only=True)
    read()

with TemporaryDirectory() as tmp:
    home=Path(tmp)
    binary=home/'.local/bin/codex'
    binary.parent.mkdir(parents=True)
    binary.touch(mode=0o755)
    sources=discovery.Sources(home,home/'state',[],home/'report')
    assert sources.paths=={'codex':[str(binary)]} and not sources.remote

print('Verified CODEX_HOME, multiple accounts and roots, Anti App/CLI custom data, native/export overlap, offline retention and installation-only discovery.')
