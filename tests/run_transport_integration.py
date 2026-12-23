#!/usr/bin/env python3
"""Run real GNUstep/mbedTLS production transport against local TLS fixtures only.

No public service, real credentials or production trust bypass is used. The test
executable wraps DNS and selects a temporary test CA; neither hook ships in IPA.
"""
from pathlib import Path
import importlib.util
import json
import os
import socket
import ssl
import subprocess
import sys
import tempfile
import threading
import time

ROOT = Path(__file__).resolve().parents[1]
HOST = ROOT / 'toolchain/host'
BIN = ROOT / 'toolchain/linux/iphone/bin'


def build():
    sys.path.insert(0, str(ROOT / 'tools'))
    spec = importlib.util.spec_from_file_location('host_mbedtls', ROOT / 'tools/build_host_mbedtls.py')
    builder = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(builder)
    library = builder.build()
    output = ROOT / 'build/host/TransportIntegrationTests'
    output.parent.mkdir(parents=True, exist_ok=True)
    env = dict(os.environ)
    env['LD_LIBRARY_PATH'] = ':'.join([str(HOST / 'usr/lib/x86_64-linux-gnu'), str(HOST / 'usr/lib')])
    command = [str(BIN / 'clang'), '-target', 'x86_64-linux-gnu', '-g', '-rdynamic', '-fobjc-runtime=gcc', '-fblocks',
               '-fconstant-string-class=NSConstantString', '-fobjc-exceptions', '-fexceptions', '-pthread',
               *builder.config_flags(),
               '--gcc-toolchain=' + str(HOST / 'usr'),
               '-fuse-ld=' + str(HOST / 'usr/bin/x86_64-linux-gnu-ld.bfd'),
               '-I' + str(ROOT / 'tests/host/include'), '-I' + str(HOST / 'include'),
               '-I' + str(HOST / 'usr/include'), '-I' + str(HOST / 'usr/include/GNUstep'),
               '-I' + str(HOST / 'usr/lib/gcc/x86_64-linux-gnu/13/include'),
               '-I' + str(ROOT / 'App'), '-I' + str(ROOT / 'toolchain/mbedtls-3.6.8/include'),
               '-L' + str(HOST / 'usr/lib'), '-L' + str(HOST / 'usr/lib/x86_64-linux-gnu'),
               str(ROOT / 'App/LMHTTPTransport.m'), str(ROOT / 'App/LMTransportRules.c'),
               str(ROOT / 'tests/host/TransportIntegrationTests.m'), str(library),
               '-Wl,--wrap=getaddrinfo', '-lBlocksRuntime', '-lgnustep-base', '-lobjc', '-o', str(output)]
    subprocess.run(command, env=env, check=True)
    return output, env


def certificates(directory):
    def openssl(*args):
        subprocess.run(['openssl', *map(str, args)], cwd=directory, check=True,
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    for name in ['ca', 'untrusted']:
        openssl('req', '-x509', '-newkey', 'rsa:2048', '-nodes', '-days', '1',
                '-keyout', name + '.key', '-out', name + '.pem', '-subj', '/CN=LocalMusic Fixture ' + name,
                '-addext', 'basicConstraints=critical,CA:TRUE', '-addext', 'keyUsage=critical,keyCertSign,cRLSign')
    openssl('req', '-new', '-newkey', 'rsa:2048', '-nodes', '-keyout', 'server.key',
            '-out', 'server.csr', '-subj', '/CN=api.music.yandex.net')
    (directory / 'extensions').write_text('subjectAltName=DNS:api.music.yandex.net,DNS:oauth.yandex.ru,DNS:fixture.storage.yandex.net,DNS:alias.storage.yandex.net,DNS:avatars.yandex.net,DNS:music-lyrics.s3-private.mds.yandex.net,DNS:music-lyric.s3-private.mds.yandex.net,DNS:music-lyrics.s3.mds.yandex.net,DNS:storage.mds.yandex.net\n'
                                        'basicConstraints=critical,CA:FALSE\nkeyUsage=digitalSignature,keyEncipherment\n'
                                        'extendedKeyUsage=serverAuth\n')
    openssl('x509', '-req', '-in', 'server.csr', '-CA', 'ca.pem', '-CAkey', 'ca.key', '-CAcreateserial',
            '-out', 'server.pem', '-days', '1', '-extfile', 'extensions')


class Fixture:
    def __init__(self, directory):
        self.context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        self.context.load_cert_chain(directory / 'server.pem', directory / 'server.key')
        self.socket = socket.socket()
        self.socket.bind(('127.0.0.1', 0))
        self.socket.listen(16)
        self.socket.settimeout(.2)
        self.port = self.socket.getsockname()[1]
        self.requests = []
        self.lane_ready = directory / 'lane-ready'
        self.lane_lock = threading.Lock()
        self.lane_count = 0
        self.stop = threading.Event()
        self.thread = threading.Thread(target=self.serve, daemon=True)
        self.thread.start()

    def serve(self):
        while not self.stop.is_set():
            try:
                connection, _ = self.socket.accept()
            except socket.timeout:
                continue
            except OSError:
                return
            threading.Thread(target=self.handle, args=(connection,), daemon=True).start()

    def handle(self, connection):
        try:
            connection.settimeout(4)
            with self.context.wrap_socket(connection, server_side=True) as secured:
                request = bytearray()
                while b'\r\n\r\n' not in request and len(request) < 65536:
                    data = secured.recv(4096)
                    if not data:
                        return
                    request.extend(data)
                header_end = request.index(b'\r\n\r\n') + 4
                fields = dict(line.split(b':', 1) for line in bytes(request[:header_end - 4]).split(b'\r\n')[1:])
                length = int(next((value.strip() for key, value in fields.items() if key.lower() == b'content-length'), b'0'))
                while len(request) < header_end + length:
                    data = secured.recv(min(4096, header_end + length - len(request)))
                    if not data:
                        return
                    request.extend(data)
                self.requests.append(bytes(request))
                path = bytes(request).split(b' ', 2)[1].decode()
                fixtures = {
                    '/length': b'HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\nhello',
                    '/chunked': b'HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n2\r\nhe\r\n3;ext=value\r\nllo\r\n0\r\nX-Trailer: okay\r\n\r\n',
                    '/eof': b'HTTP/1.0 200 OK\r\n\r\nhello',
                    '/truncated': b'HTTP/1.1 200 OK\r\nContent-Length: 9\r\n\r\nhello',
                    '/duplicate': b'HTTP/1.1 200 OK\r\nContent-Length: 5\r\nContent-Length: 5\r\n\r\nhello',
                    '/te-cl': b'HTTP/1.1 200 OK\r\nContent-Length: 5\r\nTransfer-Encoding: chunked\r\n\r\n0\r\n\r\n',
                    '/gzip': b'HTTP/1.1 200 OK\r\nContent-Encoding: gzip\r\nContent-Length: 5\r\n\r\nhello',
                    '/redirect': b'HTTP/1.1 302 Found\r\nLocation: https://evil.example/\r\nContent-Length: 0\r\n\r\n',
                    '/partial': b'HTTP/1.1 206 Partial Content\r\nContent-Range: bytes 0-4/100\r\nContent-Length: 5\r\n\r\nhello',
                    '/unsatisfiable': b'HTTP/1.1 416 Range Not Satisfiable\r\nContent-Range: bytes */100\r\nContent-Length: 0\r\n\r\n',
                    '/bad-chunk': b'HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\nz\r\nhello',
                    '/chunk-overflow': b'HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\nfffffffffffffffff\r\n',
                    '/oversized': b'HTTP/1.1 200 OK\r\nContent-Length: 104857601\r\n\r\n',
                    '/empty': b'HTTP/1.1 200 OK\r\nContent-Length: 0\r\n\r\n',
                    '/bad-status': b'HTTP/2 200 OK\r\nContent-Length: 0\r\n\r\n',
                    '/bad-header': b'HTTP/1.1 200 OK\r\nBad Name: value\r\nContent-Length: 0\r\n\r\n',
                }
                if path.startswith('/get-mp3/'):
                    secured.sendall(b'HTTP/1.1 308 Redirect\r\nLocation: https://alias.storage.yandex.net/partial\r\nContent-Length: 0\r\n\r\n')
                elif path.startswith('/media-redirect/'):
                    mode = path.rsplit('/', 1)[-1]
                    targets = {
                        '307-relative': (307, '/partial'),
                        '308-relative': (308, '/partial'),
                        '308-alias': (308, 'https://alias.storage.yandex.net/partial'),
                        'http': (308, 'http://fixture.storage.yandex.net/partial'),
                        'userinfo': (308, 'https://private:fixture_secret@fixture.storage.yandex.net/partial'),
                        'fragment': (308, 'https://fixture.storage.yandex.net/partial#fixture_secret'),
                        'port': (308, 'https://fixture.storage.yandex.net:444/partial'),
                        'api': (308, 'https://api.music.yandex.net/partial'),
                        'oauth': (308, 'https://oauth.yandex.ru/token'),
                        'evil': (308, 'https://fixture.storage.yandex.net.evil.example/partial'),
                        'bad-cert': (308, 'https://wrong.music.yandex.net/partial'),
                        '302': (302, '/partial'),
                        'loop': (308, '/media-redirect/loop'),
                        'cancel': (308, '/cancel-read'),
                    }
                    code, location = targets.get(mode, (308, '/partial'))
                    fields = b'' if mode == 'missing' else b'Location: ' + location.encode() + b'\r\n'
                    if mode == 'duplicate':
                        fields += b'Location: /length\r\n'
                    # Even a redirect response with actual body bytes must never
                    # reach media response/data callbacks or the final byte count.
                    secured.sendall(f'HTTP/1.1 {code} Redirect\r\n'.encode() + fields + b'Content-Length: 8\r\nX-Intermediate: fixture_secret\r\n\r\nREDIRECT')
                elif path.startswith('/media-chain/'):
                    remaining = int(path.rsplit('/', 1)[-1])
                    target = '/partial' if remaining == 1 else f'/media-chain/{remaining-1}'
                    secured.sendall(b'HTTP/1.1 308 Redirect\r\nLocation: '+target.encode()+b'\r\nContent-Length: 8\r\n\r\nREDIRECT')
                elif path == '/tracks/123/lyrics?fixture=error-json':
                    body=b'{"error":{"name":"forbidden","message":"fixture-only"}}'
                    secured.sendall(b'HTTP/1.1 403 Forbidden\r\nContent-Type: application/json\r\nContent-Length: '+str(len(body)).encode()+b'\r\n\r\n'+body)
                elif path == '/tracks/123/lyrics?fixture=error-large':
                    secured.sendall(b'HTTP/1.1 403 Forbidden\r\nContent-Length: 65537\r\n\r\n')
                elif path == '/tracks/123/lyrics?fixture=redirect':
                    secured.sendall(b'HTTP/1.1 302 Found\r\nLocation: https://fixture.storage.yandex.net/file\r\nContent-Length: 0\r\n\r\n')
                elif path == '/search?fixture=oversized-length':
                    secured.sendall(b'HTTP/1.1 200 OK\r\nContent-Length: 1048577\r\n\r\n')
                elif path == '/search?fixture=oversized-chunk':
                    secured.sendall(b'HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n100001\r\n')
                elif path == '/ordinary-large':
                    body = b'a' * 1048577
                    secured.sendall(b'HTTP/1.1 200 OK\r\nContent-Length: 1048577\r\n\r\n' + body)
                elif path in ['/users/456/likes/tracks/add-multiple', '/users/456/likes/tracks/remove']:
                    body = b'{"result":{"revision":12}}'
                    secured.sendall(b'HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: ' + str(len(body)).encode() + b'\r\n\r\n' + body)
                elif path in ['/device/code', '/token']:
                    if b'return_redirect=1' in request[header_end:]:
                        secured.sendall(b'HTTP/1.1 302 Found\r\nLocation: https://evil.example/\r\nContent-Length: 0\r\n\r\n')
                    elif b'oversized_response=1' in request[header_end:]:
                        secured.sendall(b'HTTP/1.1 200 OK\r\nContent-Length: 65537\r\n\r\n')
                    else:
                        body = b'{"error":"authorization_pending"}' if path == '/token' else b'{"user_code":"fixture"}'
                        status = b'400 Bad Request' if path == '/token' else b'200 OK'
                        secured.sendall(b'HTTP/1.1 ' + status + b'\r\nContent-Type: application/json\r\nContent-Length: ' + str(len(body)).encode() + b'\r\n\r\n' + body)
                elif path in ['/cancel-read', '/lane-block']:
                    # Real TLS handshake/headers complete, then hold the next
                    # body byte well beyond the cancellation acceptance bound.
                    secured.sendall(b'HTTP/1.1 200 OK\r\nContent-Length: 10\r\n\r\nhello')
                    if path == '/lane-block':
                        with self.lane_lock:
                            self.lane_count += 1
                            if self.lane_count >= 2:
                                self.lane_ready.write_text('two TLS responses sent headers')
                    self.stop.wait(8)
                    secured.sendall(b'world')
                elif path == '/progressive':
                    secured.sendall(b'HTTP/1.1 200 OK\r\nContent-Length: 10\r\n\r\nhello')
                    time.sleep(1.0)
                    secured.sendall(b'world')
                else:
                    secured.sendall(fixtures.get(path, fixtures['/length']))
                try:
                    secured.unwrap()  # Send TLS close_notify, needed for close-delimited responses.
                except (OSError, ssl.SSLError):
                    pass
        except (OSError, ssl.SSLError):
            connection.close()

    def close(self):
        self.stop.set()
        self.socket.close()
        self.thread.join(timeout=2)


def run():
    binary, env = build()
    checks = 0
    def check(condition, message):
        nonlocal checks
        checks += 1
        if not condition:
            raise AssertionError(message)
    with tempfile.TemporaryDirectory(prefix='localmusic-tls-') as temporary:
        directory = Path(temporary)
        certificates(directory)
        fixture = Fixture(directory)
        try:
            env['LMTEST_PORT'] = str(fixture.port)
            env['LMTEST_CA'] = str(directory / 'ca.pem')
            env['LMTEST_LANE_READY'] = str(fixture.lane_ready)
            def invoke(path, **options):
                options.setdefault('url', 'https://api.music.yandex.net' + path)
                result = subprocess.run([str(binary), json.dumps(options)], env=env,
                                        check=False, capture_output=True, text=True, timeout=25)
                if result.returncode:
                    raise RuntimeError('Harness failed: ' + result.stderr)
                return json.loads(result.stdout)
            media = 'https://fixture.storage.yandex.net'
            media_headers = {'Range': 'bytes=0-4', 'If-Range': '"fixture-validator"',
                             'Accept': 'audio/mpeg', 'Cookie': 'fixture_secret',
                             'Referer': 'https://private.example/fixture_secret',
                             'X-Yandex-Music-Client': 'fixture_secret'}
            for mode in ['307-relative', '308-relative', '308-alias']:
                before = len(fixture.requests)
                report = invoke('', url=media+'/media-redirect/'+mode, mediaRedirects=True, headers=media_headers)
                check(report['success'] and report['status']==206 and report['responses']==1 and report['bytes']==5 and not report['intermediateHeader'],
                      ('opted-in media redirect exposes only final response/body', mode, report))
                wire = fixture.requests[before:]
                check(len(wire)==2 and b'GET /partial HTTP/1.1\r\n' in wire[-1], ('media redirect makes exactly one bounded follow-up', mode))
                check(all(b'range: bytes=0-4\r\n' in w.lower() and b'if-range: "fixture-validator"\r\n' in w.lower() and b'accept: audio/mpeg\r\n' in w.lower() for w in wire), 'Range If-Range Accept survive every media hop')
                check(all(b'authorization:' not in w.lower() and b'cookie:' not in w.lower() and b'x-yandex-music-client:' not in w.lower() and b'referer:' not in w.lower() and b'fixture_secret' not in w for w in wire), 'no credential client or referer headers appear on redirect wires')
                if mode=='308-alias':
                    check(b'host: alias.storage.yandex.net\r\n' in wire[-1].lower(), 'cross-alias redirect reissues correct Host')
            report=invoke('',url=media+'/media-redirect/308-relative',mediaRedirects=True,headers={'Range':'bytes=0-4'},abortHeaders=True)
            check(not report['success'] and report['responses']==1 and report['status']==206 and report['bytes']==0 and not report['intermediateHeader'], 'HEAD-style consumer abort occurs only at final redirected headers')
            before=len(fixture.requests)
            report=invoke('',url='https://api.music.yandex.net/get-mp3/fixture-signature/fixture-track',mediaRedirects=True,headers=media_headers)
            check(report['success'] and report['status']==206 and report['bytes']==5 and report['responses']==1,'observed API-host signed MP3 origin can hand off to trusted media CDN')
            wire=fixture.requests[before:]
            check(len(wire)==2 and b'host: alias.storage.yandex.net\r\n' in wire[-1].lower(),'API audio handoff reaches CDN with correct Host')
            check(all(b'range: bytes=0-4\r\n' in w.lower() and b'authorization:' not in w.lower() and b'cookie:' not in w.lower() and b'x-yandex-music-client:' not in w.lower() and b'referer:' not in w.lower() for w in wire),'API audio handoff retains Range without account headers')
            before=len(fixture.requests)
            report=invoke('',url='https://api.music.yandex.net/get-mp3/fixture-signature/fixture-track',mediaRedirects=True,headers={'Authorization':'OAuth fixture_secret'})
            check(not report['success'] and len(fixture.requests)==before,'marked API audio request rejects OAuth before first network request')
            before=len(fixture.requests)
            report=invoke('',url='https://api.music.yandex.net/get-mp3/fixture-signature/fixture-track')
            check(not report['success'] and len(fixture.requests)==before+1,'unmarked API audio handoff is never followed')
            for host in ['fixture.storage.yandex.net','api.music.yandex.net','avatars.yandex.net','music-lyrics.s3-private.mds.yandex.net']:
                before=len(fixture.requests)
                report=invoke('',url='https://'+host+'/media-redirect/308-relative')
                check(not report['success'] and len(fixture.requests)==before+1,('all unmarked media API cover and lyrics requests reject redirect',host,report))
            for host in ['api.music.yandex.net','avatars.yandex.net','music-lyrics.s3-private.mds.yandex.net']:
                # Explicit marking cannot turn another request category into a
                # media request: API is disallowed by origin, covers by host.
                # Lyrics lives inside a media family; production callers never
                # mark it. Its unmarked rejection is covered immediately above.
                if host.startswith('music-lyrics.'):
                    continue
                before=len(fixture.requests)
                report=invoke('',url='https://'+host+'/media-redirect/308-relative',mediaRedirects=True)
                check(not report['success'] and len(fixture.requests)<=before+1,('marker cannot opt API or cover into redirects',host,report))
            for mode in ['http','userinfo','fragment','port','api','oauth','evil','missing','duplicate','302','loop']:
                before=len(fixture.requests)
                report=invoke('',url=media+'/media-redirect/'+mode,mediaRedirects=True,headers={'Range':'bytes=0-4'})
                check(not report['success'] and report['bytes']==0 and report['responses']==0,
                      ('unsafe ambiguous unsupported or cyclic media redirect rejected without callbacks',mode,report))
                check(len(fixture.requests)==before+1,('unsafe redirect never reaches its target',mode))
            for hops in [3,4]:
                before=len(fixture.requests)
                report=invoke('',url=media+f'/media-chain/{hops}',mediaRedirects=True,headers={'Range':'bytes=0-4'})
                check(report['success']==(hops==3),('three redirects allowed and fourth rejected',hops,report))
                check(len(fixture.requests)-before==4,('redirect hop count bounded to initial plus three',hops))
                check(report['responses']==(1 if hops==3 else 0) and report['bytes']==(5 if hops==3 else 0),'intermediate hop bodies never reach consumer')
            report=invoke('',url=media+'/media-redirect/bad-cert',mediaRedirects=True)
            check(not report['success'] and report['bytes']==0 and report['responses']==0,'new TLS hostname verified on redirected hop')
            report=invoke('',url=media+'/media-redirect/cancel',mediaRedirects=True,cancelAfterElapsedMilliseconds=300)
            check(not report['success'] and report['errorCode']==-999,'cancellation remains effective in redirected media body')
            before=len(fixture.requests)
            report=invoke('',url=media+'/media-redirect/308-relative',mediaRedirects=True,cancelled=True)
            check(not report['success'] and len(fixture.requests)==before,'pre-cancelled marked media request never connects')
            before=len(fixture.requests)
            report=invoke('',url=media+'/media-redirect/308-relative',mediaRedirects=True,headers={'Authorization':'OAuth fixture_secret'})
            check(not report['success'] and len(fixture.requests)==before,'media OAuth injection rejected before redirect origin request')
            client_header = {'X-Yandex-Music-Client': 'YandexMusicAndroid/24023621'}
            for path in ['/tracks/123/lyrics', '/tracks/123/lyrics?format=LRC&timeStamp=1&sign=fixture']:
                report = invoke(path, headers=client_header)
                check(report['success'] and b'x-yandex-music-client: yandexmusicandroid/24023621\r\n' in fixture.requests[-1].lower(), ('exact API lyrics client header sent on real TLS wire', path))
            for path, changes in [('/length', {}), ('/tracks/0/lyrics', {}), ('/tracks/01/lyrics', {}), ('/tracks/%31/lyrics', {}), ('/tracks/123/lyrics/extra', {}), ('/tracks/123/lyrics', {'headers': {'X-Yandex-Music-Client': 'wrong-client'}}), ('/tracks/123/lyrics', {'url': 'https://fixture.storage.yandex.net/tracks/123/lyrics'})]:
                options = {'headers': client_header}; options.update(changes)
                report = invoke(path, **options)
                check(report['success'] and b'x-yandex-music-client:' not in fixture.requests[-1].lower(), ('lyrics client profile stripped outside exact allowed origin/path/value', path, changes))
            report = invoke('/tracks/123/lyrics?fixture=error-json', **{'async': True})
            check(not report['success'] and report['status'] == 403 and report['errorCode'] == 403 and 'forbidden' in report.get('body', ''), 'lyrics metadata retains <=64KiB error body while preserving HTTP failure')
            report = invoke('/tracks/123/lyrics?fixture=error-large', **{'async': True})
            check(not report['success'] and report['status'] == 403 and report['errorCode'] == 403 and report['bytes'] == 0, 'lyrics metadata oversized error body rejected before allocation')
            before = len(fixture.requests)
            report = invoke('/tracks/123/lyrics?fixture=redirect', headers=client_header, **{'async': True})
            check(not report['success'] and report['status'] == 302 and len(fixture.requests) == before + 1, 'lyrics metadata redirect never followed')
            headers = dict(client_header, **{'Content-Type': 'application/x-www-form-urlencoded'})
            report = invoke('/device/code', url='https://oauth.yandex.ru/device/code', method='POST', body='client_id=fixture', headers=headers, **{'async': True})
            check(report['success'] and b'x-yandex-music-client:' not in fixture.requests[-1].lower(), 'lyrics client profile never forwarded to OAuth')
            before_stress = len(fixture.requests)
            for cold_start in range(4):
                report = invoke('/unused', concurrentTLSScenario=True)
                check(report['successes'] == 16 and report['errors'] == 0, ('cold-start four-worker TLS stress', cold_start, report))
            check(len(fixture.requests) == before_stress + 64, '64 real TLS requests completed across four fresh crypto initialization processes')
            before_lane = len(fixture.requests)
            report = invoke('/unused', playbackLaneScenario=True)
            check(report['twoDefaultWorkersOccupied'] and report['blockerHeadersSeen'], ('two default requests occupied real TLS body readers', report, [wire.split(b' ', 2)[1].decode() for wire in fixture.requests[before_lane:]]))
            check(report['playbackSuccess'] and report['playbackElapsed'] < 3.0, ('reserved playback completes before eight-second blockers release', report))
            check(report['ordinaryWaited'] and report['ordinaryRecovered'], ('unmarked request waits for default queue capacity then recovers', report))
            lane_wire = fixture.requests[before_lane:]
            lane_paths = [wire.split(b' ', 2)[1] for wire in lane_wire]
            check(lane_paths[:2] == [b'/lane-block', b'/lane-block'] and lane_paths[2:] == [b'/lane-playback', b'/lane-unmarked'], ('actual TLS request ordering proves reservation', lane_paths))
            check(all(b'LocalMusic.PlaybackPreparation' not in wire for wire in lane_wire), 'private scheduling marker never appears on HTTP wire')
            for path in ['/search?fixture=oversized-length', '/search?fixture=oversized-chunk']:
                report = invoke(path, **{'async': True})
                check(not report['success'] and report['errorCode'] != 0, ('search1MiB wire limit rejects oversized framing before accumulation', path, report))
            report = invoke('/search?fixture=small', **{'async': True})
            check(report['success'] and report['bytes'] == 5, ('small search HTTP response accepted', report))
            report = invoke('/ordinary-large', **{'async': True})
            check(report['success'] and report['bytes'] == 1048577, ('ordinary API body remains allowed above1MiB', report.get('errorCode')))
            for path in ['/length', '/chunked', '/eof']:
                report = invoke(path)
                check(report['success'] and report['bytes'] == 5 and report['status'] == 200, (path, report))
            for path in ['/truncated', '/duplicate', '/te-cl', '/gzip', '/redirect', '/bad-chunk', '/chunk-overflow', '/oversized', '/bad-status', '/bad-header']:
                report = invoke(path)
                check(not report['success'] and report['errorCode'] != 0, (path, report))
            report = invoke('/partial', headers={'Range': 'bytes=0-4'})
            check(report['success'] and report['status'] == 206 and report['bytes'] == 5 and report['contentRange'], report)
            check(b'Range: bytes=0-4\r\n' in fixture.requests[-1], 'Range header forwarded')
            report = invoke('/unsatisfiable')
            check(report['success'] and report['status'] == 416 and report['bytes'] == 0, report)
            report = invoke('/empty')
            check(report['success'] and report['bytes'] == 0, report)
            report = invoke('/progressive')
            check(report['success'] and report['bytes'] == 10 and report['chunks'] >= 2, report)
            check(report['firstChunk'] >= 0 and report['elapsed'] - report['firstChunk'] >= .8, ('not progressive', report))
            report = invoke('/cancel-read', **{'async': True, 'cancelAfterMilliseconds': 500, 'recoveryRequests': 3})
            check(not report['success'] and report['errorCode'] == -999, ('active TLS read cancellation status', report))
            check(report['status'] == 200 and report['responses'] == 1, ('cancellation happened after TLS handshake and response headers', report))
            check(report['elapsed'] < 3.0, ('cancel must interrupt TLS read, not wait for fixture/15s read timeout', report))
            # Exercise new descriptors immediately after cancellation; a stale
            # cancelled operation must not shutdown a reused socket number.
            check(report['recoveryCount'] == 3, ('same-process requests after socket cancellation', report))
            report = invoke('/length', headers={'Authorization': 'OAuth dummy-fixture-token'})
            check(report['success'] and b'Authorization: OAuth dummy-fixture-token\r\n' in fixture.requests[-1], 'dummy API authorization')
            previous = len(fixture.requests)
            report = invoke('/length', url='https://fixture.storage.yandex.net/length', headers={'Authorization': 'OAuth dummy-fixture-token'})
            check(not report['success'] and len(fixture.requests) == previous, 'media OAuth rejected before connection')
            report = invoke('/length', url='https://avatars.yandex.net/length')
            check(report['success'] and report['bytes'] == 5, ('cover resource host allowed', report))
            previous = len(fixture.requests)
            report = invoke('/length', url='https://avatars.yandex.net/length', headers={'Authorization': 'OAuth dummy-fixture-token'})
            check(not report['success'] and len(fixture.requests) == previous, 'cover resource OAuth rejected before connection')
            for url in ['http://api.music.yandex.net/length', 'https://api.music.yandex.net:444/length',
                        'https://user:pass@api.music.yandex.net/length', 'https://untrusted.example.org/length']:
                report = invoke('/length', url=url)
                check(not report['success'] and report['responses'] == 0, (url, report))
            report = invoke('/length', url='https://wrong.music.yandex.net/length')
            check(not report['success'] and report['responses'] == 0, ('hostname mismatch', report))
            env['LMTEST_CA'] = str(directory / 'untrusted.pem')
            report = invoke('/length')
            check(not report['success'] and report['responses'] == 0, ('untrusted CA', report))
            env['LMTEST_CA'] = str(directory / 'missing.pem')
            report = invoke('/length')
            check(not report['success'] and report['responses'] == 0, ('missing CA', report))
            env['LMTEST_CA'] = str(directory / 'ca.pem')
            for options in [{'cancelled': True}, {'abortHeaders': True}, {'abortData': True}]:
                report = invoke('/length', **options)
                check(not report['success'] and report['errorCode'] != 0, (options, report))
            report = invoke('/length', method='POST')
            check(not report['success'] and report['responses'] == 0, ('POST blocked', report))
            like_headers = {'Content-Type': 'application/x-www-form-urlencoded', 'Authorization': 'OAuth fixture-only-token'}
            for action in ['add-multiple', 'remove']:
                report = invoke('/users/456/likes/tracks/' + action, method='POST', body='track-ids=123', headers=like_headers, **{'async': True})
                check(report['success'] and 'revision' in report.get('body', ''), ('Like real TLS POST result', action, report))
                wire = fixture.requests[-1]
                check(wire.startswith(('POST /users/456/likes/tracks/' + action + ' HTTP/1.1\r\n').encode()) and wire.endswith(b'track-ids=123') and b'Authorization: OAuth fixture-only-token\r\n' in wire, 'Like exact route/form/account header on wire')
            for changes in [
                {'url': 'https://fixture.storage.yandex.net/users/456/likes/tracks/add-multiple'},
                {'url': 'https://api.music.yandex.net/users/456/likes/tracks/other'},
                {'url': 'https://api.music.yandex.net/users/%34%35%36/likes/tracks/add-multiple'},
                {'url': 'https://api.music.yandex.net/users/456/likes/tracks/add-multiple?x=1'},
                {'url': 'https://api.music.yandex.net/users/456/likes/tracks/add-multiple#x'},
                {'body': 'track-ids=123&extra=1'}, {'body': 'track-ids=123&track-ids=456'},
                {'body': 'track-ids=0'}, {'body': 'track-ids=%31'}, {'body': 'track-ids=1,2'},
                {'headers': {'Content-Type': 'application/x-www-form-urlencoded'}},
                {'headers': {**like_headers, 'Cookie': 'x'}}, {'headers': {**like_headers, 'Range': 'bytes=0-1'}},
                {'headers': {**like_headers, 'Content-Type': 'application/json'}},
            ]:
                options = {'url': 'https://api.music.yandex.net/users/456/likes/tracks/add-multiple', 'method': 'POST', 'body': 'track-ids=123', 'headers': like_headers, 'async': True}
                options.update(changes); previous = len(fixture.requests)
                report = invoke('/unused', **options)
                check(not report['success'] and len(fixture.requests) == previous, ('Like policy rejects before network', changes, report))
            form = {'Content-Type': 'application/x-www-form-urlencoded', 'Accept': 'application/json'}
            body = 'grant_type=device_code&code=fixture&client_id=public-fixture&client_secret=public-fixture-credential'
            report = invoke('/token', url='https://oauth.yandex.ru/token', method='POST', body=body, headers=form, **{'async': True})
            check(report['success'] and report['status'] == 400 and 'authorization_pending' in report.get('body', ''), ('OAuth JSON errors are returned to state machine', report))
            wire = fixture.requests[-1]
            check(wire.startswith(b'POST /token HTTP/1.1\r\n') and wire.endswith(body.encode()), 'actual TLS form body and POST request target')
            check(b'Content-Length: ' + str(len(body)).encode() + b'\r\n' in wire and b'Authorization:' not in wire and b'Cookie:' not in wire, 'OAuth body framing and no account header/cookie')
            report = invoke('/device/code', url='https://oauth.yandex.ru/device/code', method='POST', body='client_id=public-fixture', headers=form, **{'async': True})
            check(report['success'] and report['status'] == 200 and 'user_code' in report.get('body', ''), ('OAuth code endpoint POST works', report))
            for changes in [
                {'url': 'https://oauth.yandex.ru/other'}, {'url': 'https://oauth.yandex.ru/token?extra=1'},
                {'url': 'https://oauth.yandex.ru/%74oken'}, {'url': 'https://oauth.yandex.ru/token#fragment'},
                {'url': 'https://api.music.yandex.net/token'}, {'url': 'https://fixture.storage.yandex.net/token'},
                {'headers': {**form, 'Authorization': 'OAuth fixture-account-token'}},
                {'headers': {**form, 'Cookie': 'fixture-cookie'}}, {'headers': {**form, 'Range': 'bytes=0-1'}},
                {'headers': {'Content-Type': 'application/json'}}, {'body': ''}, {'body': 'x' * 65537}, {'method': 'GET'},
            ]:
                options = {'url': 'https://oauth.yandex.ru/token', 'method': 'POST', 'body': body, 'headers': form, 'async': True}
                options.update(changes)
                previous = len(fixture.requests)
                report = invoke('/token', **options)
                check(not report['success'] and len(fixture.requests) == previous, ('OAuth policy rejects before connection', changes.keys(), report))
            for body in ['return_redirect=1', 'oversized_response=1']:
                previous = len(fixture.requests)
                report = invoke('/token', url='https://oauth.yandex.ru/token', method='POST', body=body, headers=form, **{'async': True})
                check(not report['success'] and len(fixture.requests) == previous + 1, ('OAuth redirect/oversized body rejected', report))
        finally:
            fixture.close()
    print('Transport integration checks:', checks, 'failures: 0')


if __name__ == '__main__':
    run()
