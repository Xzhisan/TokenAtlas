"""Optional daily leaderboard. Python 3.9+, standard library only."""
import argparse
import contextlib
import datetime as dt
import fcntl
import hashlib
import json
import os
import re
import secrets
import sqlite3
import sys
import tempfile
import time
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path
from wsgiref.simple_server import make_server

ZONE = dt.timezone(dt.timedelta(hours=8))
CONFIG = 'leaderboard-private.json'
STATUS = 'leaderboard-status.json'

def today():
    return dt.datetime.now(ZONE).date().isoformat()

def read(path):
    try:
        return json.loads(path.read_bytes())
    except FileNotFoundError:
        return {}

def write(path, obj):
    with tempfile.NamedTemporaryFile(mode='w', dir=path.parent, delete=False) as f:
        json.dump(obj, f, ensure_ascii=False)
    os.replace(f.name, path)

def nickname(value):
    if not isinstance(value, str) or not 1 <= len(value.strip()) <= 32 or not value.isprintable():
        raise ValueError('昵称需要 1 到 32 个可显示字符')
    return value.strip()

def endpoint(value):
    u = urllib.parse.urlsplit(value.strip())
    local = u.scheme == 'http' and u.hostname in ('localhost','127.0.0.1','::1')
    if not (local or u.scheme == 'https') or not u.hostname or u.username or u.password or u.query or u.fragment:
        raise ValueError('地址需要使用 HTTPS，本机服务可使用 HTTP')
    return u.geturl().rstrip('/')

def serve_api(dbpath):
    def app(env, start):
        def reply(code, data):
            raw = json.dumps(data).encode()
            start(code, [('Content-Type','application/json'),('Cache-Control','no-store'),('Content-Length',str(len(raw)))])
            return [raw]
        try:
            method = env['REQUEST_METHOD']
            if env['PATH_INFO'] != '/v1/score' or method not in ('PUT','DELETE'):
                return reply('404 Not Found', {})
            header = env.get('HTTP_AUTHORIZATION','')
            if not re.fullmatch(r'Bearer [a-zA-Z0-9_-]{40,90}',header):
                return reply('401 Unauthorized', {})
            identity = hashlib.sha256(header.encode()).hexdigest()
            day = today()
            if method == 'PUT':
                size = int(env.get('CONTENT_LENGTH') or '0')
                if not 1 <= size <= 2048:
                    return reply('400 Bad Request', {})
                data = json.loads(env['wsgi.input'].read(size))
                alias = nickname(data['nickname'])
                count = data['total']
                if type(count) is not int or not 0 <= count <= 10**15 or data.get('day') != day:
                    return reply('400 Bad Request', {})
            with contextlib.closing(sqlite3.connect(dbpath, timeout=8)) as db, db:
                db.execute('CREATE TABLE IF NOT EXISTS scores (id TEXT PRIMARY KEY, day TEXT, nickname TEXT, total INTEGER)')
                db.execute('CREATE TABLE IF NOT EXISTS revoked (id TEXT PRIMARY KEY)')
                db.execute('BEGIN IMMEDIATE')
                if method == 'DELETE':
                    db.execute('DELETE FROM scores WHERE id=?',(identity,))
                    db.execute('INSERT OR IGNORE INTO revoked VALUES(?)',(identity,))
                    return reply('200 OK',{'removed':True})
                if db.execute('SELECT 1 FROM revoked WHERE id=?',(identity,)).fetchone():
                    return reply('403 Forbidden',{})
                db.execute('INSERT OR REPLACE INTO scores VALUES(?,?,?,?)',(identity,day,alias,count))
                rank = 1 + db.execute('SELECT count(*) FROM scores WHERE day=? AND total>?',(day,count)).fetchone()[0]
                rows = db.execute('SELECT nickname,total FROM scores WHERE day=? ORDER BY total DESC,id LIMIT 10',(day,)).fetchall()
                entries=[]
                for i,(name,value) in enumerate(rows):
                    place = entries[-1]['rank'] if i and value==rows[i-1][1] else i+1
                    entries.append({'rank':place,'nickname':name,'total':value})
                return reply('200 OK',{'day':day,'rank':rank,'entries':entries})
        except (ValueError,KeyError,TypeError,AttributeError,UnicodeError):
            return reply('400 Bad Request',{})
        except sqlite3.Error:
            return reply('503 Service Unavailable',{})
    return app

class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *args):
        return None

def request(config, method, body=None):
    url = endpoint(config['endpoint']) + '/v1/score'
    req = urllib.request.Request(url, method=method, data=json.dumps(body).encode() if body else None,
        headers={'Content-Type':'application/json','Authorization':'Bearer '+config['key']})
    with urllib.request.build_opener(NoRedirect).open(req, timeout=5) as result:
        return json.loads(result.read(48000))

def sync_locked(base, config, force=False):
    day=today()
    prev=read(base/STATUS)
    if not config or (not force and prev.get('day')==day and time.time()-prev.get('checked',0)<900):
        return
    status={'checked':time.time(),'day':day,'enabled':not config.get('withdraw'), 'alias':config['alias'],'endpoint':config['endpoint']}
    try:
        if config.get('withdraw'):
            request(config,'DELETE')
            (base/CONFIG).unlink()
            write(base/STATUS,{})
            return
        snap=read(base/'summary.json')
        if 'days' not in snap or snap.get('remaining') or snap.get('issues'):
            raise ValueError('incomplete')
        total=sum(snap['days'].get(day,[]))+sum(sum(source.get(day,{}).values()) for source in (snap.get('extraDays') or {}).values())
        result=request(config,'PUT',{'nickname':config['alias'],'day':day,'total':total})
        if result.get('day')!=day or type(result.get('rank')) is not int:raise ValueError('invalid rank')
        entries=result['entries']
        if not isinstance(entries,list) or len(entries)>10:raise ValueError('invalid entries')
        for row in entries:
            nickname(row['nickname'])
            if type(row['total']) is not int or row['total']<0 or type(row['rank']) is not int or row['rank']<1:raise ValueError('invalid row')
        status.update(board=result,message='已同步')
    except (ValueError,OSError,KeyError,TypeError,AttributeError):
        if config.get('withdraw'):
            status.update(pending=True,message='已停止分享，等待服务器确认撤回')
        else:
            status['message']='等待同步，请检查服务地址、网络和本机采集状态'
            if prev.get('day')==day and prev.get('board'):status['board']=prev['board']
    write(base/STATUS,status)

def client(base, action='sync', url='', alias=''):
    if action=='sync' and not (base/CONFIG).is_file():return
    base.mkdir(parents=True, exist_ok=True, mode=0o700)
    with (base/'leaderboard.lock').open('a') as lock:
        fcntl.flock(lock,fcntl.LOCK_EX)
        cfg=read(base/CONFIG)
        if action=='join':
            if cfg:raise ValueError('请先退出原榜单')
            cfg={'endpoint':endpoint(url),'alias':nickname(alias),'key':secrets.token_urlsafe(32)}
            write(base/CONFIG,cfg)
        elif action=='leave' and cfg:
            cfg['withdraw']=True
            write(base/CONFIG,cfg)
            write(base/STATUS,{'pending':True,'enabled':False})
        sync_locked(base,cfg,force=action!='sync')

if __name__=='__main__':
    p=argparse.ArgumentParser()
    sub=p.add_subparsers(dest='action',required=True)
    server=sub.add_parser('serve')
    server.add_argument('--db',default='leaderboard.sqlite3')
    server.add_argument('--port',type=int,default=8790)
    for action in ('join','leave','sync','refresh'):
        opt=sub.add_parser(action)
        opt.add_argument('state',type=Path)
        if action=='join':
            opt.add_argument('endpoint')
            opt.add_argument('alias')
    args=p.parse_args()
    try:
        if args.action=='serve':
            with make_server('127.0.0.1',args.port,serve_api(args.db)) as httpd:httpd.serve_forever()
        else:client(args.state,args.action,getattr(args,'endpoint',''),getattr(args,'alias',''))
    except (OSError,ValueError):
        sys.exit(1)
