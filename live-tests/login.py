#!/usr/bin/env python3
"""Authorize the local live-test account without exposing its token.

Bootstrap only: stdlib HTTPS uses App/cacert.pem and the OAuth profile read
from App/LMOAuthClient.m. Actual live checks use production mbedTLS transport.
"""
import json
from pathlib import Path
import re
import secrets
import ssl
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
from config import load_token, save_token

ROOT = Path(__file__).resolve().parents[1]
# Explicit subset: omitting scope requests ALL rights registered for the profile.
# https://www.yandex.ru/dev/id/doc/ru/codes/screen-code-oauth
READ_ONLY_SCOPES = ('music:content', 'music:read')

def device_fields(client_id):
    return {'client_id': client_id, 'device_id': secrets.token_hex(16),
            'device_name': 'LocalMusic live-tests',
            'scope': ' '.join(READ_ONLY_SCOPES)}

def validate_token_scope(value):
    # Yandex may omit scope. When supplied, reject any unexpected authority.
    if 'scope' in value:
        scope = value['scope']
        if not isinstance(scope, str) or set(scope.split()) != set(READ_ONLY_SCOPES):
            raise RuntimeError('OAuth did not return the requested read-only rights.')

class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None

def main():
    if load_token():
        print('Token already configured; login skipped.', flush=True)
        return 0
    source = (ROOT / 'App/LMOAuthClient.m').read_text()
    profile = {}
    for name in ('LMClientID', 'LMClientCredential'):
        match = re.search(r'\b' + name + r'\s*=\s*@"([A-Za-z0-9]+)"', source)
        if not match:
            raise RuntimeError('Application OAuth profile was not found.')
        profile[name] = match.group(1)
    context = ssl.create_default_context(cafile=str(ROOT / 'App/cacert.pem'))
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}), urllib.request.HTTPSHandler(context=context), NoRedirect())
    def post(path, fields):
        request = urllib.request.Request('https://oauth.yandex.ru' + path,
            data=urllib.parse.urlencode(fields).encode('ascii'),
            headers={'Content-Type': 'application/x-www-form-urlencoded', 'Accept': 'application/json'}, method='POST')
        try:
            response = opener.open(request, timeout=25)
        except urllib.error.HTTPError as failure:
            response = failure
        with response:
            if 300 <= response.code < 400:
                raise RuntimeError('OAuth redirect rejected.')
            raw = response.read(65537)
            if len(raw) > 65536:
                raise RuntimeError('OAuth response exceeds the limit.')
        try:
            value = json.loads(raw)
        except (ValueError, UnicodeError):
            raise RuntimeError('OAuth response is not valid JSON.') from None
        if not isinstance(value, dict):
            raise RuntimeError('Unexpected OAuth response shape.')
        return value
    result = post('/device/code', device_fields(profile['LMClientID']))
    uri = result.get('verification_url')
    user = result.get('user_code')
    device = result.get('device_code')
    if uri not in ('https://ya.ru/device', 'https://oauth.yandex.ru/device', 'https://oauth.yandex.com/device') or not isinstance(user, str) or not re.fullmatch(r'[A-Za-z0-9-]{4,32}', user) or not isinstance(device, str) or not 1 <= len(device) <= 4096:
        raise RuntimeError('Unexpected OAuth device-code response.')
    expires = result.get('expires_in', 0)
    interval = result.get('interval', 5)
    if type(expires) not in (int, float) or not 0 < expires <= 86400 or type(interval) not in (int, float) or not 0 < interval <= 300:
        raise RuntimeError('Unexpected OAuth timing values.')
    deadline = time.monotonic() + expires
    print(json.dumps({'verification_url': uri, 'user_code': user, 'expires_in': expires}), flush=True)
    while time.monotonic() < deadline:
        time.sleep(max(1, interval))
        value = post('/token', {'grant_type': 'device_code', 'code': device, 'client_id': profile['LMClientID'], 'client_secret': profile['LMClientCredential']})
        if value.get('error') == 'authorization_pending':
            continue
        if value.get('error') == 'slow_down':
            interval = min(300, interval + 5)
            continue
        if value.get('error'):
            raise RuntimeError('Yandex did not approve this login or its code expired.')
        token = value.get('access_token')
        if not isinstance(token, str) or str(value.get('token_type', '')).lower() != 'bearer':
            raise RuntimeError('Unexpected OAuth token response.')
        validate_token_scope(value)
        save_token(token)
        print('Login complete. Token saved privately to .env.local; value is not displayed.', flush=True)
        return 0
    raise RuntimeError('The device code expired.')

if __name__ == '__main__':
    try:
        raise SystemExit(main())
    except KeyboardInterrupt:
        print('Login cancelled.', file=sys.stderr)
        raise SystemExit(130)
    except Exception:
        # Never echo exceptions from network bodies, environment values or files.
        print('Login failed; no token or response content was displayed.', file=sys.stderr)
        raise SystemExit(1)
