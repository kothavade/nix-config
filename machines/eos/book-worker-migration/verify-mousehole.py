#!/usr/bin/env python3
"""Verify the local authenticated service; do not trigger an upstream update."""
from pathlib import Path
import http.cookiejar
import json
import sys
import urllib.request

base='http://127.0.0.1:39842'
pwfile=Path.home()/'.local/share/book-worker-native/mousehole/webui-password'
client=urllib.request.build_opener(urllib.request.ProxyHandler({}),
    urllib.request.HTTPCookieProcessor(http.cookiejar.CookieJar()))
try:
    login=urllib.request.Request(base+'/login',
        json.dumps({'password':pwfile.read_text().strip()}).encode(),
        {'Origin':base,'Content-Type':'application/json'})
    with client.open(login,timeout=4) as r:
        if not json.load(r).get('ok'):
            raise RuntimeError('authentication failed')
    with client.open(base+'/state',timeout=4) as r:
        state=json.load(r)
    contact=state.get('lastMamContact',{})
    if not (state.get('hasAuth') and state.get('hasCookie') and
        contact.get('reached') is True and contact.get('ipUpdate',{}).get('success') is True):
        raise RuntimeError('session has not reported a successful registration')
except (OSError, ValueError, RuntimeError):
    print('Mousehole local authenticated registration not yet verified.',file=sys.stderr)
    sys.exit(1)
print('Mousehole authenticated local status verified without exposing any credentials.')
