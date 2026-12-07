"""Run the collector on removable native databases, reports and full-snapshot exports."""
import datetime as dt
import json
import os
import shutil
import sqlite3
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent/'src'))
import collect
import providers

EARLY, DAY, LATE = '2025-05-11','2025-05-12','2025-05-13'


def save(path, data):
    path.parent.mkdir(parents=True,exist_ok=True)
    path.write_text(json.dumps(data))


def export(path, provider, days):
    save(path, {'version':1,'provider':provider,'days':days})


def report(path, days, hour=12, date=DAY):
    obj={'generated_at':f'{date} {hour}:00:00 UTC+8', 'daily':[{'date':day,'total':n} for day,n in days.items()]}
    path.parent.mkdir(parents=True,exist_ok=True)
    path.write_text('const DATA = '+json.dumps(obj)+';')


def transcript(path, stamp, n):
    path.parent.mkdir(parents=True,exist_ok=True)
    with path.open('a') as file:
        file.write(json.dumps({'type':'PLANNER_RESPONSE','created_at':stamp,'model':'native',
                               'input_tokens':n,'cache_read_tokens':0,'output_tokens':0})+'\n')


def bubble(path, ident, n, day=DAY):
    path.parent.mkdir(parents=True,exist_ok=True)
    with sqlite3.connect(path) as db:
        db.execute('CREATE TABLE IF NOT EXISTS cursorDiskKV (key TEXT PRIMARY KEY, value TEXT NOT NULL)')
        row={'type':2,'createdAt':day+'T04:00:00Z','modelCallId':ident,'modelInfo':{'modelName':'native'},
             'tokenCount':{'inputTokens':n,'outputTokens':0},'text':'sample text not to cache'}
        db.execute('INSERT OR REPLACE INTO cursorDiskKV VALUES(?,?)',('bubbleId:'+ident,json.dumps(row)))


class Retention(unittest.TestCase):
    def setUp(self):
        tmp=tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.home=Path(tmp.name)
        self.state=self.home/'state'
        self.roots=[]
        setup=patch.multiple(collect, HOME=self.home, ROOTS=self.roots, REPORT_DIR=self.home/'reports')
        setup.start()
        self.addCleanup(setup.stop)
        environment=patch.dict(os.environ,{'CODEX_HOME':str(self.home/'unused')})
        environment.start()
        self.addCleanup(environment.stop)

    def read(self):
        collect.collect(self.state,self.home/'unused-scanner',local_only=True)
        return json.loads((self.state/'summary.json').read_text())

    def locations(self, **sources):
        save(self.state/'source-paths.json',{p:list(map(str,paths)) for p,paths in sources.items()})

    def test_full_snapshot_and_malformed_or_missing_source(self):
        p=self.home/'portable/qwen.json'
        self.locations(qwen=[p])
        export(p,'qwen',{EARLY:{'A':9},DAY:{'B':80}})
        s=self.read()
        self.assertEqual(s['lastActivityDays']['qwen'],DAY)
        p.unlink()
        self.locations()
        self.assertEqual(self.read()['extraDays']['qwen'],s['extraDays']['qwen'])
        self.locations(qwen=[p])
        export(p,'qwen',{EARLY:{'A':3}})
        reduced=self.read()
        self.assertEqual(reduced['extraDays']['qwen'],{EARLY:{'A':3}})
        self.assertEqual(reduced['lastActivityDays']['qwen'],EARLY)
        p.write_text('{"version":')
        self.assertEqual(self.read()['extraDays']['qwen'],{EARLY:{'A':3}})
        export(p,'qwen',{DAY:{'bad':'oops'}})
        self.assertEqual(self.read()['extraDays']['qwen'],{EARLY:{'A':3}})
        export(p,'qwen',{})
        self.assertNotIn('qwen',self.read()['lastActivityDays'])
        p.unlink()
        self.assertNotIn('qwen',self.read()['extraDays'])

    def test_anti_baseline_keeps_cutoff_and_can_be_corrected(self):
        p=self.home/'reports/index.html'
        log=self.home/'app/brain/s/transcript.jsonl'
        self.roots.append(('app',self.home/'app/brain'))
        report(p,{EARLY:90,DAY:100})
        transcript(log, DAY+'T02:00:00Z',20)
        transcript(log, DAY+'T05:00:00Z',11)
        self.assertEqual(self.read()['days'],{EARLY:[0,90],DAY:[0,111]})
        p.unlink()
        transcript(log, DAY+'T06:00:00Z',5)
        transcript(log, LATE+'T06:00:00Z',0)
        transcript(log, '2099-01-01T04:00:00Z',0)
        s=self.read()
        self.assertEqual(s['days'],{EARLY:[0,90],DAY:[0,116]})
        self.assertEqual(s['lastActivityDays']['anti'],LATE)
        self.assertEqual(s['reportAt'],dt.datetime.fromisoformat(DAY+'T12:00:00+08:00').timestamp())
        stale=self.home/'other.html'
        report(stale,{EARLY:2,DAY:2},10)
        self.locations(anti=[stale])
        self.assertEqual(self.read()['days'],s['days'])
        stale.unlink()
        report(p,{DAY:50},16)
        self.assertEqual(self.read()['days'],{DAY:[0,50]})
        shutil.rmtree(log.parent)
        p.unlink()
        s=self.read()
        self.assertEqual(s['days'],{DAY:[0,50]})
        self.assertEqual(s['lastActivityDays']['anti'],LATE)

    def test_new_report_origin_retains_independent_dates_and_live_tails(self):
        jan,feb='2025-01-12','2025-02-20'
        old,new=self.home/'old.html',self.home/'new.html'
        log=self.home/'ag/brain/s/transcript.jsonl'
        self.roots.append(('app',self.home/'ag/brain'))
        self.locations(anti=[old])
        report(old,{jan:27},12,jan)
        transcript(log,jan+'T06:00:00Z',3)
        self.assertEqual(self.read()['days'],{jan:[0,30]})
        old.unlink()
        self.locations(anti=[new])
        report(new,{feb:13},12,feb)
        transcript(log,feb+'T06:00:00Z',2)
        self.assertEqual(self.read()['days'],{jan:[0,30],feb:[0,15]})
        # A later report with authoritative overlap includes earlier live events.
        report(new,{jan:28,feb:13},12,feb)
        self.assertEqual(self.read()['days'],{jan:[0,28],feb:[0,15]})
        new.unlink()
        self.assertEqual(self.read()['days'],{jan:[0,28],feb:[0,15]})

    def test_cursor_offline_profile_and_official_export(self):
        a=self.home/'profile-a/state.vscdb'
        b=self.home/'profile-b/state.vscdb'
        official=self.home/'portable/cursor.json'
        self.locations(cursor=[a,b,official])
        for path,ident,n in [(a,'shared',30),(b,'shared',30),(a,'a',4),(b,'b',10)]:
            bubble(path,ident,n)
        bubble(a,'seen',0,LATE)
        self.assertEqual(self.read()['extraDays']['cursor'],{DAY:{'native':44}})
        moved=self.home/'archive'
        a.rename(moved)
        bubble(b,'c',5)
        self.assertEqual(self.read()['extraDays']['cursor'],{DAY:{'native':49}})
        export(official,'cursor',{DAY:{'official':21},EARLY:{'official':6}})
        self.assertEqual(self.read()['extraDays']['cursor'],{DAY:{'official':21},EARLY:{'official':6}})
        official.unlink()
        b.unlink()
        obj=self.read()
        self.assertEqual(obj['extraDays']['cursor'][DAY],{'official':21})
        self.assertEqual(obj['lastActivityDays']['cursor'],LATE)
        export(official,'cursor',{EARLY:{'corrected':3}})
        moved.rename(a)
        obj=self.read()
        self.assertEqual(obj['extraDays']['cursor'],{DAY:{'native':49},EARLY:{'corrected':3}})
        self.assertEqual(obj['sourceMetrics']['cursorMeteredCalls'],4)
        self.assertNotIn(b'sample text not to cache',(self.state/'cursor-measurements.sqlite').read_bytes())

    def test_legacy_unmounted_and_replaced(self):
        cursor={DAY:{'old':14}}
        save(self.state/'cursor-local-cache.json',{'days':cursor,'metrics':{'cursorAssistantRows':1,
             'cursorMeteredCalls':1,'cursorActiveDates':[DAY]}})
        q=self.home/'history/qwen.json'
        r=self.home/'reports/index.html'
        cutoff=dt.datetime.fromisoformat(DAY+'T12:00:00+08:00').timestamp()
        save(self.state/'summary.json',{'remaining':0,'updated':cutoff,'reportAt':cutoff,'days':{DAY:[0,37]},
             'extraDays':{'qwen':{EARLY:{'import':8}}},'sourceDiscovery':{
             'qwen':{'paths':[str(q)]},'anti':{'paths':[str(r)]}}})
        self.locations(qwen=[q])
        s=self.read()
        self.assertEqual(s['extraDays'],{'cursor':cursor,'qwen':{EARLY:{'import':8}}})
        self.assertEqual(s['days'],{DAY:[0,37]})
        export(q,'qwen',{})
        report(r,{DAY:20})
        self.assertNotIn('qwen',self.read()['extraDays'])
        self.assertEqual(self.read()['days'],{DAY:[0,20]})


if __name__=='__main__':
    unittest.main(verbosity=2)
