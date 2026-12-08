#!/usr/bin/env python3
"""Capture and compare only the local qBittorrent state needed for cutover."""
import argparse
import hashlib
import http.cookiejar
import json
import os
from pathlib import Path
import urllib.parse
import urllib.request

HOME = Path.home()
BASE = 'http://127.0.0.1:8080'
AUTH = HOME / '.config/book-worker/qbittorrent-admin-password'
DATA = HOME / '.local/share/book-worker-native/data'
REQUIRED = ['hash','name','size','total_size','save_path','content_path','progress',
    'amount_left','category','tags','auto_tmm','added_on','completion_on','state',
    'uploaded','downloaded','seeding_time','time_active','ratio','ratio_limit',
    'seeding_time_limit','inactive_seeding_time_limit']
SEED_STATES = {'uploading','stalledUP','queuedUP','forcedUP','checkingUP'}
FIXED = ['hash','name','size','total_size','category','tags','auto_tmm','added_on',
    'completion_on','ratio_limit','seeding_time_limit','inactive_seeding_time_limit']
COUNT = ['uploaded','downloaded','seeding_time','time_active']
PREFS = ['web_ui_address','web_ui_port','web_ui_local_auth','web_ui_csrf_protection_enabled',
    'web_ui_host_header_validation_enabled','listen_port','upnp','dht','pex','lsd',
    'max_active_downloads','max_active_torrents','max_active_uploads',
    'max_ratio_enabled','max_seeding_time_enabled','max_inactive_seeding_time_enabled']


def capture():
    op = urllib.request.build_opener(urllib.request.ProxyHandler({}),
        urllib.request.HTTPCookieProcessor(http.cookiejar.CookieJar()))
    def req(path, form=None):
        body = urllib.parse.urlencode(form).encode() if form is not None else None
        request = urllib.request.Request(BASE + '/api/v2/' + path, data=body,
            headers={'Origin': BASE, 'Referer': BASE+'/'})
        with op.open(request, timeout=6) as response:
            return response.read()
    login = req('auth/login', {'username':'admin','password':AUTH.read_text().strip()})
    if login.strip() not in (b'Ok.', b''):
        raise RuntimeError('local qBittorrent authentication rejected')
    prefs = json.loads(req('app/preferences'))
    torrents = {}
    for original in json.loads(req('torrents/info')):
        h = original['hash']
        row = {k:original.get(k) for k in REQUIRED}
        # Query tracker state through the local client; retain no announce URL,
        # token, hostname, passkey, error body, or remote endpoint.
        row['working_tracker'] = any(t.get('status')==2 and
            urllib.parse.urlsplit(t['url']).hostname=='t.myanonamouse.net'
            for t in json.loads(req('torrents/trackers?hash='+h)))
        files = json.loads(req('torrents/files?hash='+h))
        row['files'] = sorted((f['name'], f['size'], f['priority']) for f in files)
        torrents[h] = row
    return {'preferences':{k:prefs.get(k) for k in PREFS},
        'torrents':torrents, 'hash_set_sha256':hashlib.sha256('\n'.join(sorted(torrents)).encode()).hexdigest()}


def verify_ready(snapshot):
    torrents = snapshot['torrents']
    if len(torrents)!=16:
        raise RuntimeError('expected 16 torrents, inventory differs from planned batch')
    if any(x['progress']<1 or x['amount_left'] or x['state'] not in SEED_STATES
            or not x['working_tracker'] for x in torrents.values()):
        raise RuntimeError('at least one seed is incomplete, inactive, or tracker is not yet working')
    return len(torrents)


def translate(value):
    if value == '/data' or value.startswith('/data/'):
        return str(DATA) + value[5:]
    raise ValueError('unexpected pre-cutover path')


def compare(before, after):
    if set(before['torrents']) != set(after['torrents']):
        raise RuntimeError('native torrent hash set differs')
    for h, old in before['torrents'].items():
        new = after['torrents'][h]
        for k in FIXED+['files']:
            if old[k]!=new[k]:
                raise RuntimeError('torrent '+h[:7]+' differs in '+k)
        for k in COUNT:
            if old[k] is not None and (new[k] is None or new[k] < old[k]):
                raise RuntimeError('torrent '+h[:7]+' lost '+k)
        for k in ('save_path','content_path'):
            if new[k]!=translate(old[k]):
                raise RuntimeError('torrent '+h[:7]+' has unexpected '+k)
    bp, ap = before['preferences'],after['preferences']
    for k in set(PREFS)-{'web_ui_address'}:
        if bp[k] is not None and ap[k] != bp[k]:
            raise RuntimeError('preference changed: '+k)
    if ap['web_ui_address']!='127.0.0.1' or ap['listen_port']!=51413:
        raise RuntimeError('network preferences differ from the approved migration')


def main():
    argv=argparse.ArgumentParser(description=__doc__)
    argv.add_argument('command', choices=('capture','compare'))
    argv.add_argument('file',type=Path)
    args=argv.parse_args()
    snap=capture()
    n=verify_ready(snap)
    if args.command=='capture':
        fd=os.open(args.file,os.O_WRONLY|os.O_CREAT|os.O_EXCL,0o600)
        with os.fdopen(fd,'w') as handle:
            json.dump(snap,handle,sort_keys=True)
        print(f'Private baseline saved. {n} complete active seeds; tracker accepted all.')
    else:
        compare(json.loads(args.file.read_text()),snap)
        print(f'{n} seeds verified: same hashes, progress, counters, categories, paths and tracker.')


if __name__=='__main__':
    main()
