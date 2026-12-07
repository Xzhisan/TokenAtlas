"""Regression checks for counting, source separation, quota history and session ranking."""
import datetime as dt
import json
from pathlib import Path
import sqlite3
import sys
import tempfile
from uuid import UUID

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).parent/'src'))
import collect
import codex_quota
import providers
import quota_history
import session_ranks


def usage(a, c, o):
    return dict(input_tokens=a, cached_input_tokens=c, output_tokens=o, total_tokens=a+o, reasoning_output_tokens=o)


with tempfile.TemporaryDirectory() as tmp:
    root = Path(tmp)
    sid = str(UUID(int=1))
    path = root / ('rollout-2026-12-05T01-02-03-' + sid + '.jsonl')
    scanner = Path(__file__).parent/'build/token-scan'
    def event(t, cumulative, last):
        return dict(timestamp=t,type='event_msg',payload=dict(type='token_count',info=dict(total_token_usage=cumulative,last_token_usage=last)))
    first = event('2026-12-05T02:00:00+08:00',usage(305,105,51),usage(5,3,1))
    second = event('2026-12-05T02:01:00+08:00',usage(335,122,57),{})
    path.write_text('\n'.join(json.dumps(e) for e in [first,first,second])+'\n')
    state = {}; pos=collect.codex(path,0,state,scanner); collect.codex(path,pos,state,scanner)
    assert state['days'] == {'2026-12-05':42} and state['tokenParts']['2026-12-05'] == [15,20,7]
    assert collect.token_parts(dict(input_tokens=8,cache_read_tokens=3,output_tokens=2)) == [8,3,2]
    assert collect.token_parts(dict(input_tokens=8,output_tokens=2)) is None
    assert collect.token_parts(usage(2,9,3),True) is None
    # Desktop background calls have exact usage but no conversation to rank.
    with sqlite3.connect(':memory:') as index:
        index.execute('CREATE TABLE files (key TEXT,source TEXT,data TEXT)')
        index.execute('INSERT INTO files VALUES(?,?,?)',('codex/'+sid,'codex',json.dumps(state)))
        result_path = root/'summary.json'
        def missing(measured):
            assert measured == {sid}
            return {'2026-12-06':1796486401}
        collect.aggregate(index,result_path,({},None),[],0,{'codex'},{},
                          desktop_usage=[('2026-12-05','background-model',[7,12,3])],activity=missing)
        summary = json.loads(result_path.read_text())
        assert summary['days']['2026-12-05'] == [64,0]
        assert summary['models']['2026-12-05'][0]['background-model'] == 22
        assert summary['tokenParts']['2026-12-05']['codex'] == [22,32,10]
        assert summary['sessionRanks']['all']['codex'][0]['tokens'] == 42
        assert summary['codexUnmeteredActivity'] == {'2026-12-06':1796486401}
    now = dt.datetime.now().timestamp()
    cx = codex_quota.observation(dict(type='event_msg',timestamp=now,payload=dict(type='token_count',rate_limits={
        'primary':dict(window_minutes=300,used_percent=18), 'secondary':dict(window_minutes=10080,used_percent=60,resets_at=now+7200)})),None)
    assert cx['windows']['300']['reset'] is None and cx['windows']['10080']['reset']==now+7200
    pool = providers.limit_ring('anti','gemini','Gemini',[('周',76,now+7200),('5 小时',20,now+3600)],now)
    assert pool['provider']=='anti' and pool['primaryWindow']=='周' and pool['value']==76 and pool['reset']==now+7200
    old=dict(pool,observed=now-86400,windows=[{'label':'周','value':82,'reset':now+7200}])
    daily={'day':{pool['id']:old}}
    one=quota_history.record(root,[pool],daily,now,providers.load,providers.atomic_import)
    two=quota_history.record(root,[pool],daily,now,providers.load,providers.atomic_import)
    assert one==two and [p.get('daily',False) for tr in two[pool['id']] if tr['label']=='周' for p in tr['points']]==[True,False]
    for origin, folder in [('app','antigravity'),('cli','antigravity-cli')]:
        base=root/'.gemini'/folder; base.mkdir(parents=True)
        with sqlite3.connect(base/'conversation_summaries.db') as db:
            db.execute('CREATE TABLE conversation_summaries (conversation_id TEXT,title TEXT,preview TEXT)')
            db.execute('INSERT INTO conversation_summaries VALUES(?,?,?)',(sid,origin+' title','private body'))
    cxdir=root/'.codex';cxdir.mkdir()
    (cxdir/'session_index.jsonl').write_text(json.dumps({'id':sid,'thread_name':'renamed'})+'\n')
    names=session_ranks.titles(root,[])
    assert names=={('app',sid):'app title',('cli',sid):'cli title',('codex',sid):'renamed'}
    assert session_ranks.session_id('app/'+sid+'/.system_generated/logs')==sid
    today=dt.date(2026,12,7)
    # The weekly winner ranks sixth on both individual days.
    records=[('codex',sid,{'2026-12-06':95,'2026-12-07':95})]
    for day in (6,7):
        records += [('codex',str(UUID(int=day*10+i)),{f'2026-12-0{day}':100}) for i in range(5)]
    ranks=session_ranks.build(records,names,today)
    assert ranks['recent7']['codex'][0]['tokens']==190 and ranks['all']['codex'][0]['title']=='renamed'
    assert all(len(group['codex'])==5 for group in ranks.values())
    assert all(row['title'] is None for row in ranks['2026-12-06']['codex'])
print('Verified incremental token parts, fork/replay, missing data, quota windows and gaps, independent metadata sources and exact session ranking.')
