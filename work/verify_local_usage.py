"""Native CLI adapters. All transcripts and identities below are synthetic."""
import json
import os
import shutil
import sqlite3
import sys
import tempfile
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent/'src'))
import local_usage


def write_jsonl(path, rows, append=False):
    path.parent.mkdir(parents=True, exist_ok=True)
    with path.open('a' if append else 'w') as out:
        for row in rows:
            out.write(json.dumps(row) + '\n')


stamp = '2026-04-01T16:10:00Z'
day = '2026-04-02'
private_text = 'FAKE_TRANSCRIPT_SECRET_MUST_NEVER_BE_CACHED'
private_id = 'fixture-private-message-identifier'


def claude(msg_id, **usage):
    return {'type':'assistant','timestamp':stamp,'message':{'id':msg_id,'role':'assistant',
            'content':private_text,'model':'claude-sonnet','usage':usage}}


def gemini(msg_id, **tokens):
    return {'id':msg_id,'type':'gemini','timestamp':stamp,'model':'gemini-pro',
            'content':private_text,'tokens':tokens}


def tests():
    with tempfile.TemporaryDirectory() as tmp, patch.dict(os.environ, {}, clear=True):
        home = Path(tmp)
        state = home/'cache'
        assert local_usage.collect(home, state) == ({},{},[])
        assert not state.exists()
        cp = home/'.claude/projects/proj/session.jsonl'
        first = claude(private_id, input_tokens=100, output_tokens=5, cache_read_input_tokens=30, cache_creation_input_tokens=20,
                       cache_creation={'ephemeral_5m_input_tokens':20})
        later = claude(private_id, input_tokens=100, output_tokens=8, cache_read_input_tokens=30, cache_creation_input_tokens=20)
        first['requestId'] = 'fixture-req'
        early = claude('early', input_tokens=3)
        early['timestamp'] = '2026-04-01T15:59:59.999Z'
        write_jsonl(cp, [first, later, early, claude('broken',input_tokens=-1,output_tokens=True),
                         {'type':'user', 'content':private_text}, {'message':'not a usage record'}])
        nested = cp.parent/'session/subagents/agent-fixture.jsonl'
        write_jsonl(nested, [first,claude('subagent',input_tokens=1,cache_creation={'ephemeral_5m_input_tokens':2,'ephemeral_1h_input_tokens':3})])
        chats = home/'.gemini/tmp/proj/chats'
        chats.mkdir(parents=True)
        gp = chats/'session-fixture.json'
        g1 = gemini('ab000000-0000-4000-8000-000000000001',input=21,cached=6,output=8,thoughts=4,tool=2,total=35)
        gp.write_text(json.dumps({'sessionId':'session-a','messages':[g1, {'type':'user','tokens':{'total':900}}]}))
        gl = chats/'session-fixture.jsonl'
        header = {'sessionId':'session-a','projectHash':'fixture','startTime':stamp}
        g2 = gemini('m2',input=10,cached=7,output=2,thoughts=3,tool=1)
        write_jsonl(gl, [header, {'$set': {'messages':[g1,g2]}}, g1, {'$patch': {'id':'m2','content':'private'}}, {'$rewindTo':'m1'}])
        sub = chats/'parent-session'/'non-prefixed-uuid.jsonl'
        write_jsonl(sub,[dict(header,sessionId='subsession'), gemini('m3',total=2),
                         {'$set':{'messages':[g1]}}])
        # Matching suffix alone outside chats/<parent> does not establish a native subagent.
        write_jsonl(chats.parent/'scratch/unrelated.jsonl', [header,gemini('noise',total=12)])
        expected = {'claude':{'2026-04-01':{'claude-sonnet':3},day:{'claude-sonnet':164}},
                    'gemini':{day:{'gemini-pro':53}}}
        configured = {'claude':[cp.parent, home/'.claude'], 'gemini':[chats, home]}
        totals,evidence,issues = local_usage.collect(home,state,configured)
        assert (totals,issues) == (expected,[]), (totals,issues)
        assert set(evidence) == {'claude','gemini'}
        with patch.object(local_usage,'update_file',side_effect=AssertionError('unchanged files reparsed')):
            assert local_usage.collect(home,state,configured)[0] == expected
        # Same request repeated without requestId, malformed tail completed, same Gemini
        # message reissued with corrected total; two "snapshots" do not duplicate it.
        with cp.open('ab') as f:
            f.write(json.dumps(claude('late',input_tokens=7)).encode()[:-2])
        assert local_usage.collect(home,state)[0] == expected
        with cp.open('ab') as f:
            f.write(b'}}\n')
        write_jsonl(gl,[{'$set':{'lastUpdated':stamp}},gemini('m2',total=12),gemini('m2',total=12)],append=True)
        expected['claude'][day]['claude-sonnet'] += 7
        expected['gemini'][day]['gemini-pro'] -= 4
        starts = []
        parser = local_usage.jsonl
        def traced(stream, start, provider, session):
            starts.append((provider,start))
            return parser(stream,start,provider,session)
        with patch.object(local_usage,'jsonl',side_effect=traced):
            assert local_usage.collect(home,state)[0] == expected
        assert {p for p,start in starts if start>0} == {'claude','gemini'}
        # Broken monolithic JSON must keep old counters and retry after a full write.
        before = gp.read_bytes()
        gp.write_bytes(b'{"messages":[')
        totals,_,issues = local_usage.collect(home,state)
        assert totals == expected and issues
        gp.write_bytes(before)
        assert local_usage.collect(home,state)[0] == expected
        # Old files disappear under the CLI retention policy. A copy/move still
        # deduplicates IDs measured before and after the log purge.
        gp.unlink()
        moved = chats/'session-relocated.jsonl'
        gl.rename(moved)
        nested.unlink()
        assert local_usage.collect(home,state)[0] == expected
        # Rotation at the same path adds the new requests while retaining billed history.
        write_jsonl(moved, [dict(header,sessionId='new-session'),gemini('fresh', total=9)])
        expected['gemini'][day]['gemini-pro'] += 9
        assert local_usage.collect(home,state)[0] == expected
        # Environment roots and explicit custom roots may overlap each other (and defaults).
        alt = home/'altClaude'
        other = home/'altGemini'
        write_jsonl(alt/'projects/project/third.jsonl',[first,claude('alt',input_tokens=1)])
        write_jsonl(other/'.gemini/tmp/dir/chats/session-env.jsonl',[header,g1])
        with patch.dict(os.environ, {'CLAUDE_CONFIG_DIR':str(alt),'GEMINI_CLI_HOME':str(other)}):
            expected['claude'][day]['claude-sonnet'] += 1
            assert local_usage.collect(home,state,{'claude':[alt], 'gemini':[other]})[0] == expected
        raw = (state/local_usage.CACHE).read_bytes()
        assert private_text.encode() not in raw and private_id.encode() not in raw and str(home).encode() not in raw
        assert (state/local_usage.CACHE).stat().st_mode & 0o077 == 0
        with sqlite3.connect(state/local_usage.CACHE) as db:
            assert db.execute('PRAGMA integrity_check').fetchone() == ('ok',)
        shutil.rmtree(cp.parents[2]); shutil.rmtree(chats.parent)
        retained, evidence, issues = local_usage.collect(home,state)
        assert retained == expected and evidence == {} and issues == []
        written = chats/'session-malformed.json'
        written.parent.mkdir(parents=True)
        written.write_text('{')
        totals, _, issues = local_usage.collect(home,home/'empty-index')
        assert not totals and issues
    print('Claude + Gemini CLI verified: local and alternate roots, UTC+8, token overlap, '
          'JSON/JSONL snapshots and rewrites, native subagents, incremental reads, deduplication, '
          'partial writes, transcript retention and cache privacy.')


def activity_checks():
    with tempfile.TemporaryDirectory() as tmp, patch.dict(os.environ, {}, clear=True):
        home = Path(tmp)
        state = home/'state'
        cp = home/'.claude/projects/p/chat.jsonl'
        gd = home/'.gemini/tmp/p/chats'
        gj = gd/'session-chat.json'
        gl = gd/'session-chat.jsonl'
        gd.mkdir(parents=True)

        def read():
            active = {}
            totals, _, issues = local_usage.collect(home, state, activity_days=active)
            assert not issues, issues
            return active, totals

        def user(stamp, content, **flags):
            return dict(type='user', timestamp=stamp, message={'role':'user', 'content':content}, **flags)

        observed = '2026-04-01T16:01:00Z'
        newer = '2026-04-07T16:01:00Z'
        write_jsonl(cp, [
            {'type':'system','timestamp':newer,'message':{'role':'user','content':private_text}},
            user(newer, [{'type':'tool_result','content':private_text}]),
            user(newer, '<local-command-stdout>not a conversation</local-command-stdout>'),
            user(newer, private_text, isMeta=True),
            user(newer, private_text, isCompactSummary=True),
            user('2026-04-30T18:00:00', private_text),
            {'type':'assistant','timestamp':newer,'message':{'role':'assistant','model':'<synthetic>','content':private_text}}])
        write_jsonl(gl, [
            {'sessionId':'test','startTime':newer,'lastUpdated':newer},
            {'$set':{'lastUpdated':newer,'summary':private_text}}, {'$patch':{'id':'x','content':private_text}},
            {'id':'tool','timestamp':newer,'type':'user','content':[{'functionResponse':{'name':'demo'}}]},
            {'id':'notice','type':'info','timestamp':newer,'content':private_text}])
        # Readable transcripts, filesystem metadata and maintenance/role shims
        # alone do not create a date or an artificial zero-token usage bucket.
        assert read() == ({}, {})
        write_jsonl(cp, [user(observed, [{'type':'text','text':private_text}])], append=True)
        gj.write_text(json.dumps({'sessionId':'g','lastUpdated':newer,'messages':[
            {'id':'g1','type':'user','timestamp':observed,'content':[{'text':private_text}]}]}))
        assert read() == ({'claude':day,'gemini':day}, {})
        write_jsonl(cp, [{'type':'assistant','timestamp':newer,'message':{'role':'assistant','id':'r',
                         'model':'claude-fixture','content':private_text}}], append=True)
        write_jsonl(gl,[{'$set':{'messages':[{'id':'a','type':'gemini','timestamp':newer,'content':[],
                                               'model':'gemini-fixture','tokens':{'total':0}}]} }],append=True)
        last = {'claude':'2026-04-08','gemini':'2026-04-08'}
        assert read() == (last,{})
        write_jsonl(cp,[user('2099-01-01T00:00:00Z', private_text)],append=True)
        assert read() == (last,{})
        with patch.object(local_usage, 'update_file', side_effect=AssertionError('warm files reread')):
            assert read() == (last,{})

        # Simulate a token-only release that already marked these three files as read.
        # The next collection must backfill dated interactions even at identical mtimes.
        with sqlite3.connect(state/local_usage.CACHE) as db:
            db.execute('ALTER TABLE files RENAME TO before_activity')
            db.execute('''CREATE TABLE files(file BLOB PRIMARY KEY,provider TEXT,device INTEGER,inode INTEGER,
                       size INTEGER,mtime INTEGER,offset INTEGER,anchor BLOB,scope TEXT)''')
            db.execute('''INSERT INTO files SELECT file,provider,device,inode,size,mtime,offset,anchor,scope
                       FROM before_activity''')
            db.execute('DROP TABLE before_activity')
            db.execute("INSERT INTO summary VALUES ('claude','2026-03-01','claude-fixture',5)")
        with patch.object(local_usage, 'store_event', side_effect=AssertionError('old token counters replayed')):
            assert read() == (last,{'claude':{'2026-03-01':{'claude-fixture':5}}})
        for p in (cp,gj,gl):
            p.unlink()
        assert read() == (last,{'claude':{'2026-03-01':{'claude-fixture':5}}})
        assert private_text.encode() not in (state/local_usage.CACHE).read_bytes()


if __name__ == '__main__':
    tests()
    activity_checks()
    print('Verified dated native interactions independent of tokens, cache migration and retained history.')
