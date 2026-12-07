"""Offline end-to-end checks for collect.py, its summary and the Mac dashboard reader."""
import json
import os
import platform
import plistlib
import shlex
import shutil
from pathlib import Path
import sqlite3
import subprocess
import sys
import tempfile
import time
import unittest

WORK = Path(__file__).resolve().parent
DAY = '2026-03-07'
PREVIOUS = '2026-03-06'
STAMP = '2026-03-06T16:10:00Z'  # Saturday in the dashboard's UTC+8 zone.

# Compile the actual Mac dashboard's data reader once; consume the published summary
# and return the totals that the header, heatmap, bar chart and model breakdown use.
SWIFT_READER = """
import Foundation
@main enum ReadFixture {
    static func main() throws {
        let arguments = CommandLine.arguments
        guard let snapshot = Snapshot.read(URL(fileURLWithPath: arguments[1])),
              let day = Calendar8.iso.date(from: arguments[2]) else { exit(2) }
        if arguments.count == 4 {
            let history = Calendar8.iso.date(from: arguments[3])!
            let chart = snapshot.chart(ending: day, weeks: 26)
            var rows: [String: [String:Any]] = [:]
            let classified = snapshot.sourceActivity(asOf: day)
            for item in classified {
                rows[item.provider.rawValue] = [
                    "group": String(describing: item.group),
                    "last": item.lastUsedDay.map { $0 as Any } ?? NSNull(),
                    "recentTokens": item.recentTokens, "totalTokens": item.totalTokens
                ]
            }
            let output: [String:Any] = [
                "rows": rows, "order": classified.map { $0.provider.rawValue },
                "lifetime": snapshot.lifetime, "day": snapshot.total(history),
                "heat":chart.index(of: history).map { chart.heatTotals[$0] } as Any,
                "shares":snapshot.shareData(on: history).sources.map(\\.amount).reduce(0,+)
            ]
            FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: output))
            return
        }
        let chart = snapshot.chart(ending: day, weeks: 2)
        let summary: [String: Any] = [
            "daily": snapshot.total(day), "lifetime": snapshot.lifetime,
            "heat": chart.heatTotals[chart.todayIndex], "bar": chart.bars.last!.amounts.reduce(0,+),
            "shares": snapshot.shareData(on: day).sources.map(\\.amount).reduce(0,+),
            "partial": snapshot.partial(day),
            "todaySources": snapshot.sources(on: day).map(\\.rawValue),
            "allTimeSources": snapshot.lifetimeSources.map(\\.rawValue),
            "detected": snapshot.detectedSources.map(\\.rawValue)
        ]
        FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: summary))
    }
}
"""


def save(path, obj):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(obj), encoding='utf-8')


def claude_event(id_, output=4):
    return {'type': 'assistant', 'timestamp': STAMP, 'requestId': 'req_' + id_,
            'message': {'id': 'msg_' + id_, 'role': 'assistant', 'model': 'claude-test',
                        'usage': {'input_tokens': 1, 'cache_creation_input_tokens': 2,
                                  'cache_read_input_tokens': 3, 'output_tokens': output}}}


def append_event(path, event):
    path.parent.mkdir(parents=True, exist_ok=True)
    with path.open('a', encoding='utf-8') as stream:
        stream.write(json.dumps(event) + '\n')


def gemini_chat():
    return {'sessionId': 'test-session', 'messages': [
        {'id': 'response-one', 'type': 'gemini', 'timestamp': STAMP, 'model': 'gemini-test',
         'tokens': {'input': 10, 'output': 5, 'cached': 3, 'total': 15}}]}


class DiscoveryTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.reader = None
        if sys.platform != 'darwin':
            return
        build = tempfile.TemporaryDirectory()
        cls.addClassCleanup(build.cleanup)
        root = Path(build.name)
        probe = root / 'ReadFixture.swift'
        probe.write_text(SWIFT_READER, encoding='utf-8')
        cls.reader = root / 'read-summary'
        sources = [WORK / 'src' / (v + '.swift') for v in ('Model','Shares','Balances','AccountTiers','UsagePanel','Dashboard')]
        sources += [WORK / 'phone' / (v + '.swift') for v in ('UsageInsights','UsageRarity','PhoneSync','SharePosterData','SharePosterRenderer','SharePosterExport')]
        subprocess.run(['xcrun','--sdk','macosx','swiftc','-target',platform.machine()+'-apple-macos14.0',
                        '-module-cache-path',root/'cache', *shlex.split(os.environ.get('SWIFTFLAGS', '')),
                        *sources, probe,'-o', cls.reader], check=True)

    def setUp(self):
        files = tempfile.TemporaryDirectory()
        self.addCleanup(files.cleanup)
        root = Path(files.name)
        self.home, self.state = root/'home', root/'state'
        self.home.mkdir()
        # These fixtures use no Codex rollouts, so every subprocess and network
        # call from the collector would be an unexpected external probe.
        guard = root/'guard'
        guard.mkdir()
        (guard/'sitecustomize.py').write_text(
            "import os, sys\n"
            "def guard(event, args):\n"
            "    if event in ('subprocess.Popen', 'os.system', 'socket.connect', 'socket.getaddrinfo'):\n"
            "        open(os.environ['FIXTURE_EXTERNAL_PROBE'], 'a').write(event + '\\n')\n"
            "        raise RuntimeError('unexpected external probe: ' + event)\n"
            "sys.addaudithook(guard)\n"
            "if 'FIXTURE_CLOCK' in os.environ:\n"
            "    import datetime, time\n"
            "    fixed = datetime.datetime.fromisoformat(os.environ['FIXTURE_CLOCK']).timestamp()\n"
            "    class Clock(datetime.datetime):\n"
            "        @classmethod\n"
            "        def now(cls, tz=None): return cls.fromtimestamp(fixed, tz)\n"
            "    datetime.datetime = Clock\n"
            "    time.time = lambda: fixed\n", encoding='utf-8')
        self.probe_log = root/'external-probes'
        self.env = {'HOME': str(self.home), 'PATH': str(root/'empty-bin'), 'PYTHONPATH': str(guard),
                    'PYTHONDONTWRITEBYTECODE': '1', 'FIXTURE_EXTERNAL_PROBE': str(self.probe_log)}

    def collect(self):
        cmd = [sys.executable, WORK/'src/collect.py', '--local-only', '--wait',
               '--state', self.state, '--scanner', self.home/'unused-scanner']
        result = subprocess.run(cmd, cwd=self.home, env=self.env, capture_output=True, text=True, timeout=30)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertFalse(self.probe_log.exists(), 'an external probe was attempted')
        self.summary = self.state/'summary.json'
        obj = json.loads(self.summary.read_bytes())
        self.assertEqual(obj['remaining'], 0)
        self.assertEqual(obj['issues'], [])
        self.assertEqual(obj.get('adapterIssues', []), [])
        return obj

    def assert_totals(self, obj, daily, lifetime=None, *, today_order=None, lifetime_order=None):
        lifetime = daily if lifetime is None else lifetime
        totals = {date: sum(values) for date, values in obj['days'].items()}
        for records in obj['extraDays'].values():
            for date, models in records.items():
                totals[date] = totals.get(date, 0) + sum(models.values())
        self.assertEqual(totals.get(DAY, 0), daily)
        self.assertEqual(sum(totals.values()), lifetime)
        if self.reader:
            result = subprocess.check_output([self.reader, self.summary, DAY], timeout=15)
            metrics = json.loads(result)
            self.assertEqual(set(metrics.pop('detected')), set(obj['sourceDiscovery']))
            today_sources, all_sources = metrics.pop('todaySources'), metrics.pop('allTimeSources')
            if today_order is not None:
                self.assertEqual(today_sources, today_order)
            if lifetime_order is not None:
                self.assertEqual(all_sources, lifetime_order)
            self.assertEqual(metrics, {'daily': daily, 'lifetime': lifetime, 'heat': daily,
                                       'bar': daily, 'shares': daily, 'partial': False})

    def assert_discovery(self, obj, measured=(), balances=()):
        entries = obj['sourceDiscovery']
        self.assertEqual({k for k,v in entries.items() if v['hasUsage']}, set(measured))
        self.assertEqual({k for k,v in entries.items() if v['hasBalance']}, set(balances))
        for key in set(measured) | set(balances):
            self.assertIn(key, entries)
            self.assertIsInstance(entries[key]['paths'], list)

    def provider_import(self, name, days=None, balances=()):
        data = {'version': 1, 'provider': name, 'days': days or {}, 'balances': list(balances)}
        export = self.home/(name + '.json')
        save(export, data)
        subprocess.run([sys.executable, WORK/'src/providers.py', export, self.state], cwd=self.home,
                       env=self.env, capture_output=True, check=True, timeout=15)

    def activity(self, as_of, selected=None):
        if self.reader is None:
            self.skipTest('The production Swift dashboard reader requires macOS.')
        data = subprocess.check_output([self.reader, self.summary, as_of, selected or as_of], timeout=15)
        return json.loads(data)

    def test_subscription_lifecycle_across_calendar_months(self):
        # January's app and logs disappear when the user switches to Gemini in February.
        info = self.home/'Applications/Claude.app/Contents/Info.plist'
        info.parent.mkdir(parents=True)
        info.write_bytes(plistlib.dumps({'CFBundleName':'Claude'}))
        old = dict(claude_event('january'), timestamp='2026-01-31T15:50:00Z')
        log = self.home/'.claude/projects/test/first.jsonl'
        append_event(log, old)
        self.collect()
        january = self.activity('2026-01-31')['rows']
        self.assertEqual(january['claude'], {'group':'recent', 'last':'2026-01-31',
                                             'recentTokens':10, 'totalTokens':10})

        shutil.rmtree(self.home/'Applications/Claude.app')
        shutil.rmtree(self.home/'.claude')
        chat = gemini_chat()
        chat['messages'][0]['timestamp'] = '2026-02-27T16:01:00Z'
        save(self.home/'.gemini/tmp/test/chats/session-switch.json', chat)
        obj = self.collect()
        self.assertEqual(obj['extraDays']['claude']['2026-01-31'], {'claude-test':10})
        self.assertEqual(obj['lastActivityDays']['claude'], '2026-01-31')
        february = self.activity('2026-02-28', '2026-01-31')
        self.assertEqual(february['rows']['gemini']['last'], '2026-02-28')
        self.assertEqual(february['rows']['claude']['group'], 'recent')
        march = self.activity('2026-03-31', '2026-01-31')
        for provider in ('claude','gemini'):
            self.assertEqual(march['rows'][provider]['group'], 'historical')
            self.assertEqual(march['rows'][provider]['recentTokens'], 0)
        self.assertEqual((march['day'], march['heat'], march['shares'], march['lifetime']), (10,10,10,25))

        # Restoring the same session under another filename must reconcile its original
        # event and still add the new response when the January subscription returns.
        info.parent.mkdir(parents=True)
        info.write_bytes(plistlib.dumps({'CFBundleName':'Claude'}))
        restored = self.home/'.claude/projects/restored/session.jsonl'
        append_event(restored, old)
        append_event(restored, dict(claude_event('march', output=7), timestamp='2026-03-30T16:01:00Z'))
        for _ in range(2):
            self.collect()
            latest = self.activity('2026-03-31', '2026-01-31')
            self.assertEqual(latest['rows']['claude'], {'group':'recent', 'last':'2026-03-31',
                                                       'recentTokens':13, 'totalTokens':23})
            self.assertEqual(latest['rows']['gemini']['group'], 'historical')
            self.assertEqual((latest['day'],latest['heat'],latest['shares'],latest['lifetime']), (10,10,10,38))

    def test_reinstalled_anti_with_new_report_location(self):
        def publish(path, cutoff, days):
            data = {'generated_at':cutoff+' 13:00:00 UTC+8',
                    'daily':[{'date':day,'total':value} for day,value in days.items()]}
            path.write_text('const DATA = '+json.dumps(data), encoding='utf-8')
            save(self.state/'source-paths.json', {'anti':[str(path)]})
            return self.collect()

        old = self.home/'first-install.html'
        publish(old, '2026-01-31', {'2026-01-12':27,'2026-01-31':8})
        self.assertEqual(self.activity('2026-01-31')['lifetime'], 35)
        old.unlink()
        newer = self.home/'reinstalled.html'
        obj = publish(newer, '2026-02-28', {'2026-01-31':9,'2026-02-20':13})
        self.assertEqual(obj['days']['2026-01-31'], [0,9])
        for _ in range(2):
            summary = self.activity('2026-03-31', '2026-01-12')
            self.assertEqual((summary['lifetime'],summary['day'],summary['heat'],summary['shares']),
                             (49,27,27,27))
            self.assertEqual(summary['rows']['anti'], {'group':'historical','last':'2026-02-20',
                                                       'recentTokens':0,'totalTokens':49})
            self.collect()

    def test_activity_calendar_bounds_and_newly_imported_old_days(self):
        self.provider_import('openai', {'2026-03-02':{'a':12}, '2026-03-31':{'a':3}, '2026-04-01':{'a':1000}})
        self.provider_import('qwen', {'2026-03-01':{'q':8}})
        self.provider_import('kimi', {'2026-04-01':{'k':9}})
        self.collect()
        output = self.activity('2026-03-31')
        self.assertEqual(output['rows']['openai']['recentTokens'], 15)
        self.assertEqual(output['rows']['openai']['last'], '2026-03-31')
        self.assertEqual(output['rows']['qwen'], {'group':'historical', 'last':'2026-03-01',
                                                 'recentTokens':0, 'totalTokens':8})
        # Kimi's only measured day is in the future relative to the fixed reader clock.
        future = output['rows'].get('kimi')
        if future is not None:
            self.assertEqual((future['group'], future['recentTokens'], future['last']), ('unconfirmed', 0, None))
        following = self.activity('2026-04-01')['rows']
        self.assertEqual((following['openai']['recentTokens'], following['kimi']['recentTokens']), (1003,9))

    def test_future_events_cannot_displace_real_unmetered_activity(self):
        self.env['FIXTURE_CLOCK'] = '2026-03-31T12:00:00+08:00'
        anti = self.home/'.gemini/antigravity/brain/test/transcript.jsonl'
        for stamp in ('2026-03-29T16:10:00Z','2026-04-01T08:00:00Z'):
            append_event(anti, {'type':'PLANNER_RESPONSE','created_at':stamp,
                                'input_tokens':0,'cache_read_tokens':0,'output_tokens':0})
        append_event(self.home/'.claude/projects/test/s.jsonl',
                     {'type':'user','timestamp':'2026-03-29T16:10:00Z','uuid':'actual',
                      'message':{'role':'user','content':'synthetic'}})
        self.provider_import('claude', {'2026-04-01':{'clock-skew':32}})
        for _ in range(2):
            obj = self.collect()
            rows = self.activity('2026-03-31')['rows']
            for source in ('anti', 'claude'):
                self.assertEqual(obj['lastActivityDays'][source], '2026-03-30')
                self.assertEqual(rows[source], {'group':'recent', 'last':'2026-03-30',
                                                'recentTokens':0, 'totalTokens':0})

    def test_unmetered_activity_vs_account_and_installation_metadata(self):
        info = self.home/'Applications/Cursor.app/Contents/Info.plist'
        info.parent.mkdir(parents=True)
        info.write_bytes(plistlib.dumps({'CFBundleName':'Cursor'}))
        self.provider_import('deepseek', balances=[{'id':'api','title':'DeepSeek','unit':'CNY',
                                                     'remaining':0,'observedAt':time.time()-10}])
        append_event(self.home/'.claude/projects/test/s.jsonl',
                     {'type':'user','timestamp':'2026-03-01T16:00:00Z','uuid':'u',
                      'message':{'role':'user','content':'synthetic'}})
        chat = gemini_chat()
        chat['messages'][0].update(timestamp='2026-03-31T15:59:59Z',content=[{'text':'synthetic'}],tokens={'total':0})
        save(self.home/'.gemini/tmp/test/chats/session-zero.json', chat)
        obj = self.collect()
        self.assertEqual(obj['lastActivityDays']['claude'], '2026-03-02')
        self.assertEqual(obj['lastActivityDays']['gemini'], '2026-03-31')
        self.assertNotIn('cursor', obj['lastActivityDays'])
        self.assertNotIn('deepseek', obj['lastActivityDays'])
        result = self.activity('2026-03-31')
        for provider, day in [('claude','2026-03-02'), ('gemini','2026-03-31')]:
            self.assertEqual(result['rows'][provider], {'group':'recent', 'last':day, 'recentTokens':0,
                                                       'totalTokens':0})
        for provider in ('cursor','deepseek'):
            self.assertEqual(result['rows'][provider], {'group':'unconfirmed', 'last':None,
                                                       'recentTokens':0, 'totalTokens':0})
        self.assertEqual(result['order'], ['gemini','claude','cursor','deepseek'])
        self.assertEqual((result['day'],result['lifetime'],result['heat'],result['shares']), (0,0,0,0))
        self.assertEqual(self.activity('2026-04-01')['rows']['claude']['group'], 'historical')

        shutil.rmtree(self.home/'.claude')
        shutil.rmtree(self.home/'.gemini')
        self.collect()
        after_removal = self.activity('2026-04-30')
        for provider in ('claude','gemini'):
            self.assertEqual(after_removal['rows'][provider]['group'], 'historical')
            self.assertEqual(after_removal['rows'][provider]['totalTokens'], 0)

    def test_empty_machine(self):
        obj = self.collect()
        self.assert_discovery(obj)
        self.assertEqual(obj['sourceDiscovery'], {})
        self.assertEqual(obj['balances'], [])
        self.assert_totals(obj, 0)

    def test_installed_application_without_usage(self):
        app = self.home/'Applications/Claude.app'
        info = app/'Contents/Info.plist'
        info.parent.mkdir(parents=True)
        info.write_bytes(plistlib.dumps({'CFBundleName':'Claude'}))
        obj = self.collect()
        self.assert_discovery(obj)
        self.assertIn(str(app), obj['sourceDiscovery']['claude']['paths'])
        self.assert_totals(obj, 0)

    def test_claude_only_then_new_records(self):
        path = self.home/'.claude/projects/example/session.jsonl'
        append_event(path, claude_event('first'))
        obj = self.collect()
        self.assert_discovery(obj, ['claude'])
        self.assertEqual(obj['extraDays']['claude'], {DAY: {'claude-test':10}})
        self.assert_totals(obj, 10)
        self.assert_totals(self.collect(), 10)
        append_event(path, claude_event('first'))
        append_event(path, claude_event('second', output=7))
        obj = self.collect()
        self.assert_totals(obj, 23)

    def test_gemini_only(self):
        path = self.home/'.gemini/tmp/example/chats/session-fixture.json'
        save(path, gemini_chat())
        obj = self.collect()
        self.assert_discovery(obj, ['gemini'])
        self.assertEqual(obj['extraDays']['gemini'], {DAY:{'gemini-test':15}})
        self.assert_totals(obj, 15)
        self.assert_totals(self.collect(), 15)

    def test_anti_only(self):
        path = self.home/'.gemini/antigravity/brain/example/transcript.jsonl'
        append_event(path, {'type':'PLANNER_RESPONSE', 'created_at':STAMP, 'model':'anti-test',
                            'input_tokens':8,'cache_read_tokens':2,'output_tokens':3})
        obj = self.collect()
        self.assert_discovery(obj, ['anti'])
        self.assertEqual(obj['days'][DAY], [0,13])
        self.assert_totals(obj, 13)

    def test_quota_only(self):
        self.provider_import('deepseek', balances=[{'id':'api','title':'DeepSeek','unit':'CNY',
                             'remaining':0, 'observedAt':time.time()-10}])
        obj = self.collect()
        self.assert_discovery(obj, balances=['deepseek'])
        self.assertEqual([(v['provider'],v['value']) for v in obj['balances']], [('deepseek',0)])
        self.assert_totals(obj, 0)

    def test_import_only_and_replacement(self):
        self.provider_import('qwen', {DAY:{'qwen-test':37}})
        obj = self.collect()
        self.assert_discovery(obj, ['qwen'])
        self.assert_totals(obj, 37)
        self.provider_import('qwen', {DAY:{'qwen-test':41}})
        self.assert_totals(self.collect(), 41)

    def test_cursor_official_export_and_custom_local_database(self):
        database = self.home/'alternative IDE profile/User/globalStorage/state.vscdb'
        database.parent.mkdir(parents=True)
        with sqlite3.connect(database) as index:
            index.execute('CREATE TABLE cursorDiskKV (key TEXT PRIMARY KEY, value TEXT)')
            for i, stamp in enumerate((STAMP, '2026-03-06T05:00:00Z')):
                message = {'type':2, 'createdAt':stamp, 'tokenCount':{'inputTokens':5,'outputTokens':2},
                           'modelCallId':f'call-{i}', 'modelInfo':{'modelName':'local'}}
                index.execute('INSERT INTO cursorDiskKV VALUES (?, ?)',(f'bubbleId:{i}', json.dumps(message)))
        save(self.state/'source-paths.json', {'cursor':[str(database)]})
        self.assert_totals(self.collect(), 7, 14)
        export = self.home/'export.csv'
        export.write_text(f'Date,Model,Total Tokens\n{STAMP},official,21\n', encoding='utf-8')
        subprocess.run([sys.executable, WORK/'src/providers.py', export, self.state], cwd=self.home,
                       env=self.env, capture_output=True, check=True, timeout=15)
        obj = self.collect()
        self.assert_discovery(obj, ['cursor'])
        self.assertEqual(obj['extraDays']['cursor'], {DAY:{'official':21}, PREVIOUS:{'local':7}})
        self.assert_totals(obj, 21, 28)

    def test_custom_paths_and_native_import_overlap(self):
        claude, gemini = self.home/'alternate claude', self.home/'alternate gemini'
        append_event(claude/'projects/example/s.jsonl', claude_event('one'))
        save(gemini/'tmp/example/chats/session-fixture.json', gemini_chat())
        save(self.state/'source-paths.json', {'claude':[str(claude)], 'gemini':[str(gemini)]})
        self.provider_import('claude', {DAY:{'same-billing-day':1000}, PREVIOUS:{'import':11}})
        obj = self.collect()
        self.assert_discovery(obj, ['claude','gemini'])
        self.assertEqual(obj['extraDays']['claude'], {DAY:{'claude-test':10}, PREVIOUS:{'import':11}})
        self.assert_totals(obj, 25, 36, today_order=['gemini','claude'], lifetime_order=['claude','gemini'])
        self.assert_totals(self.collect(), 25, 36)

    def test_official_environment_paths(self):
        claude, gemini = self.home/'claude alt', self.home/'gemini home'
        self.env.update(CLAUDE_CONFIG_DIR=str(claude), GEMINI_CLI_HOME=str(gemini))
        append_event(claude/'projects/one/a.jsonl', claude_event('one'))
        save(gemini/'.gemini/tmp/one/chats/session-fixture.json', gemini_chat())
        obj = self.collect()
        self.assert_discovery(obj,['claude','gemini'])
        self.assert_totals(obj,25)


if __name__ == '__main__':
    unittest.main(verbosity=2)
