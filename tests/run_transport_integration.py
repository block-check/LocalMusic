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
import tempfile
import threading
import time

ROOT = Path(__file__).resolve().parents[1]
HOST = ROOT / 'toolchain/host'
BIN = ROOT / 'toolchain/linux/iphone/bin'


def build():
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
    (directory / 'extensions').write_text('subjectAltName=DNS:api.music.yandex.net,DNS:oauth.yandex.ru,DNS:fixture.storage.yandex.net,DNS:avatars.yandex.net\n'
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
                if path in ['/device/code', '/token']:
                    if b'return_redirect=1' in request[header_end:]:
                        secured.sendall(b'HTTP/1.1 302 Found\r\nLocation: https://evil.example/\r\nContent-Length: 0\r\n\r\n')
                    elif b'oversized_response=1' in request[header_end:]:
                        secured.sendall(b'HTTP/1.1 200 OK\r\nContent-Length: 65537\r\n\r\n')
                    else:
                        body = b'{"error":"authorization_pending"}' if path == '/token' else b'{"user_code":"fixture"}'
                        status = b'400 Bad Request' if path == '/token' else b'200 OK'
                        secured.sendall(b'HTTP/1.1 ' + status + b'\r\nContent-Type: application/json\r\nContent-Length: ' + str(len(body)).encode() + b'\r\n\r\n' + body)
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
            def invoke(path, **options):
                options.setdefault('url', 'https://api.music.yandex.net' + path)
                result = subprocess.run([str(binary), json.dumps(options)], env=env,
                                        check=False, capture_output=True, text=True, timeout=25)
                if result.returncode:
                    raise RuntimeError('Harness failed: ' + result.stderr)
                return json.loads(result.stdout)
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
