"""Exercise usage accounting in an isolated home with synthetic sessions."""
import argparse
import json
import sys
import tempfile
from pathlib import Path

work = Path(__file__).resolve().parent
sys.path.insert(0, str(work / 'src'))
import collect as c

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--scanner', type=Path, default=work / 'build/token-scan')
scan = parser.parse_args().scanner.resolve()
if not scan.is_file():
    parser.error('Build the scanner with python3 work/deploy.py or pass --scanner.')
with tempfile.TemporaryDirectory() as td:
 p=Path(td); logroot=p/'cx';logroot.mkdir();ag=p/'ag';ag.mkdir();cli=p/'cli';cli.mkdir(); arc=p/'arc';arc.mkdir()
 c.ROOTS=[('codex',logroot),('codex',arc),('app',ag),('cli',cli)]
 c.REPORT_DIR=p/'report';c.HOME=p
 # macOS system Python lacks os.getxattr. An unrelated downloaded CSV must never stop collection.
 downloads=p/'Downloads';downloads.mkdir()
 (downloads/'unrelated.csv').write_text('name,value\nexample,1\n')
 f=logroot/'rollout-2026-12-02T23-00-00-aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa.jsonl';db=p/'state'
 def event(stamp,total,last):
  v={'timestamp':stamp,'type':'event_msg','payload':{'type':'token_count','info':{'total_token_usage':{'total_tokens':total},'last_token_usage':{'total_tokens':last}}}}
  return (json.dumps(v)+'\n').encode()
 def result():
  c.collect(db,scan)
  return json.loads((db/'summary.json').read_text())['days']
 # Parent replay is before fork. First new event includes an inherited running counter.
 first=event('2026-12-02T14:00:00Z',600,600)
 a=event('2026-12-02T15:59:59Z',670,70)
 b=event('2026-12-02T16:00:01Z',700,30)
 f.write_bytes(first+a+a+b[:-1]);assert result()=={'2026-12-02':[70,0]}
 with f.open('ab') as fp:fp.write(b'\n'+b)
 assert result()=={'2026-12-02':[70,0],'2026-12-03':[30,0]}
 f.rename(arc/f.name)
 assert result()=={'2026-12-02':[70,0],'2026-12-03':[30,0]}
 ad=ag/'transcript.jsonl';ad.write_text(json.dumps(dict(type='PLANNER_RESPONSE',created_at='2026-12-02T16:00:10Z',input_tokens=5,cache_read_tokens=3,output_tokens=2))+'\n')
 assert result()['2026-12-03']==[30,10]
 assert result()['2026-12-03']==[30,10]
 print('passed midnight / inherited counters / replay / partial lines / archive move / source summation / idempotence')
