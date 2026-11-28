#!/usr/bin/env python3
"""Actual production Search request/TLS/API/parser/model on GNUstep, no UIKit."""
from pathlib import Path
import hashlib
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
from urllib.parse import parse_qs, urlsplit

ROOT = Path(__file__).resolve().parents[1]
HOST = ROOT / 'toolchain/host'
BIN = ROOT / 'toolchain/linux/iphone/bin'

def module(name, path):
    spec = importlib.util.spec_from_file_location(name, path)
    value = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(value)
    return value

def build():
    sys.path.insert(0, str(ROOT / 'tools'))
    builder = module('search_host_mbedtls', ROOT / 'tools/build_host_mbedtls.py')
    library = builder.build()
    sources = [ROOT / 'App' / name for name in ['LMHTTPTransport.m', 'LMTransportRules.c', 'LMAPIClient.m', 'LMDiagnosticReport.m', 'LMSearchJSON.m', 'LMSearchResults.m']]
    sources += [ROOT / 'tests/host/SearchIntegrationTests.m']
    tracked = sources + [Path(__file__).resolve(), ROOT / 'tests/run_transport_integration.py', ROOT / 'tools/build_host_mbedtls.py', ROOT / 'tests/search/include/dispatch/dispatch.h'] + list((ROOT / 'App').glob('*.h'))
    hashes = {str(path.relative_to(ROOT)): hashlib.sha256(path.read_bytes()).hexdigest() for path in tracked}
    env = dict(os.environ)
    env['LD_LIBRARY_PATH'] = ':'.join([str(HOST / 'usr/lib/x86_64-linux-gnu'), str(HOST / 'usr/lib')])
    output = ROOT / 'build/host/SearchIntegrationTests'
    output.parent.mkdir(parents=True, exist_ok=True)
    command = [str(BIN / 'clang'), '-target', 'x86_64-linux-gnu', '-g', '-rdynamic', '-fobjc-runtime=gcc', '-fblocks', '-fconstant-string-class=NSConstantString', '-fobjc-exceptions', '-fexceptions', '-pthread', *builder.config_flags(), '--gcc-toolchain=' + str(HOST / 'usr'), '-fuse-ld=' + str(HOST / 'usr/bin/x86_64-linux-gnu-ld.bfd')]
    command += ['-I' + str(path) for path in [ROOT / 'tests/search/include', ROOT / 'tests/host/include', HOST / 'include', HOST / 'usr/include', HOST / 'usr/include/GNUstep', HOST / 'usr/lib/gcc/x86_64-linux-gnu/13/include', ROOT / 'App', ROOT / 'toolchain/mbedtls-3.6.8/include']]
    command += ['-L' + str(HOST / 'usr/lib'), '-L' + str(HOST / 'usr/lib/x86_64-linux-gnu'), *map(str, sources), str(library), '-Wl,--wrap=getaddrinfo', '-Wl,--wrap=NSSearchPathForDirectoriesInDomains', '-lBlocksRuntime', '-lgnustep-base', '-lobjc', '-l:libcrypto.so.3', '-ldl', '-o', str(output)]
    subprocess.run(command, env=env, check=True)
    if any(hashlib.sha256((ROOT / path).read_bytes()).hexdigest() != digest for path, digest in hashes.items()):
        raise RuntimeError('Production source changed during build; rerun after freeze')
    return output, env, hashes

class SearchFixture:
    def __init__(self, directory):
        self.context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        self.context.load_cert_chain(directory / 'server.pem', directory / 'server.key')
        self.socket = socket.socket()
        self.socket.bind(('127.0.0.1', 0)); self.socket.listen(16); self.socket.settimeout(.2)
        self.port = self.socket.getsockname()[1]
        self.fast_ack = directory / 'fast-ack'
        self.stop = threading.Event(); self.requests = []; self.errors = []; self.thread = threading.Thread(target=self.serve, daemon=True); self.thread.start()
    def serve(self):
        while not self.stop.is_set():
            try: connection, _ = self.socket.accept()
            except socket.timeout: continue
            except OSError: return
            threading.Thread(target=self.handle, args=(connection,), daemon=True).start()
    @staticmethod
    def body(query, kind):
        title = 'Русский 🎵 café "quoted" \n slash/ backslash\\ 😀'
        track = {'id': 123, 'title': title, 'artists': [{'id': 1, 'name': 'Artist Юникод'}], 'albums': [{'id': 2, 'title': 'Album', 'coverUri': 'avatars.yandex.net/get/%%'}], 'durationMs': 123000}
        item = {'tracks': track, 'artists': {'id': 1, 'name': title}, 'albums': {'id': 2, 'title': title, 'artists': track['artists']}, 'playlists': {'kind': 1000, 'title': title, 'owner': {'uid': 456}}}[kind]
        rows = [] if query == 'empty' else ([dict(track, id=i+1) for i in range(100)] if query in ['large', 'chunked'] else [item])
        envelope = {'result': {kind: {'results': rows, 'total': len(rows)}}}
        if query in ['large', 'chunked']:
            envelope['padding'] = ''
            raw = json.dumps(envelope, ensure_ascii=False, separators=(',', ':')).encode()
            envelope['padding'] = 'p' * (78698 - len(raw))
        return json.dumps(envelope, ensure_ascii=False, separators=(',', ':')).encode()
    def handle(self, connection):
        try:
            connection.settimeout(5)
            with self.context.wrap_socket(connection, server_side=True) as secured:
                request = bytearray()
                while b'\r\n\r\n' not in request and len(request) < 16384:
                    data = secured.recv(4096)
                    if not data: return
                    request.extend(data)
                lines = bytes(request).split(b'\r\n'); parts = lines[0].split(b' ')
                fields = {key.lower(): value.strip() for key, value in (line.split(b':', 1) for line in lines[1:] if b':' in line)}
                target = urlsplit(parts[1].decode('ascii')); params = parse_qs(target.query)
                query = params.get('text', [''])[0]; kind = {'track': 'tracks', 'artist': 'artists', 'album': 'albums', 'playlist': 'playlists'}.get(params.get('type', [''])[0], '')
                self.requests.append({'receivedAt': time.time(), 'path': target.path, 'query': query, 'kind': kind, 'authorizationCorrect': fields.get(b'authorization') == b'OAuth search-local-fixture-token', 'cookieAbsent': b'cookie' not in fields, 'internalLaneAbsent': b'localmusic.playbackpreparation' not in fields})
                if query == 'slow':
                    deadline = time.monotonic() + 8
                    while not self.fast_ack.exists() and time.monotonic() < deadline: time.sleep(.005)
                    if not self.fast_ack.exists(): self.errors.append('fast callback did not acknowledge before slow fixture deadline')
                if query == 'oversized':
                    secured.sendall(b'HTTP/1.1 200 OK\r\nContent-Length: 1048577\r\n\r\n'); return
                status = b'401 Unauthorized' if query == 'http-error' else b'200 OK'
                if query == 'api-error': body = b'{"error":{"name":"fixture-error","message":"fixture"}}'
                elif query == 'malformed': body = b'{"result":{"tracks":'
                elif query == 'bad-utf8': body = b'{"result":{"tracks":{"results":[],"x":"\xff"}}}'
                elif query == 'duplicate': body = b'{"result":{},"result":{}}'
                elif query in ['html', 'html-mislabeled', 'html-missing-mime']: body = b'<!doctype html><html><title>Local fixture</title></html>'
                elif query == 'duplicate-albums': body = self.body(query, kind).replace(b'"albums":[', b'"albums":[{"id":999,"title":"obsolete first member"}],"albums":[', 1)
                elif query == 'wrong-items': body = b'{"result":{"tracks":{"results":{"bad":1}}}}'
                else: body = self.body(query, kind)
                mime = b'text/html' if query == 'html' else (b'text/plain' if query == 'plain-json' else (b'application/octet-stream' if query == 'octet-json' else b'application/json'))
                content_type = b'' if query in ['missing-mime', 'html-missing-mime'] else b'Content-Type: ' + mime + b'\r\n'
                if query == 'chunked':
                    secured.sendall(b'HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nTransfer-Encoding: chunked\r\n\r\n')
                    for start in range(0, len(body), 4093):
                        chunk = body[start:start+4093]; secured.sendall(('%x\r\n' % len(chunk)).encode() + chunk + b'\r\n')
                    secured.sendall(b'0\r\n\r\n')
                else: secured.sendall(b'HTTP/1.1 ' + status + b'\r\n' + content_type + b'Content-Length: ' + str(len(body)).encode() + b'\r\n\r\n' + body)
        except (ssl.SSLError, ConnectionError, OSError):
            pass  # Deliberate early rejection/cancel can close a local test socket.
        except Exception as error:
            self.errors.append(type(error).__name__ + ': ' + str(error))
    def close(self):
        self.stop.set(); self.socket.close(); self.thread.join(1)

def main():
    output, env, sources = build()
    fixture_module = module('search_certificates', ROOT / 'tests/run_transport_integration.py')
    results = []; checks = 0
    def check(condition, message):
        nonlocal checks
        checks += 1
        if not condition: raise AssertionError(message + '; last result=' + json.dumps(results[-1] if results else {}) + '; server=' + json.dumps(fixture.requests) + '; fixture-errors=' + repr(fixture.errors))
    with tempfile.TemporaryDirectory(prefix='localmusic-search-') as name:
        directory = Path(name); fixture_module.certificates(directory); fixture = SearchFixture(directory)
        env.update(LMTEST_CA=str(directory / 'ca.pem'), LMTEST_PORT=str(fixture.port), LMTEST_DOCUMENTS=str(directory), LMTEST_FAST_ACK=str(directory / 'fast-ack'))
        try:
            cases = [('large', 'tracks', 100), ('chunked', 'tracks', 100), ('utf8 Русский & + /?🎵', 'tracks', 1), ('utf8', 'artists', 1), ('utf8', 'albums', 1), ('utf8', 'playlists', 1), ('empty', 'tracks', 0), ('slow', 'tracks', 1), ('duplicate-albums', 'tracks', 1), ('missing-mime', 'tracks', 1), ('octet-json', 'tracks', 1)]
            cases += [(query, 'tracks', None) for query in ['http-error', 'api-error', 'malformed', 'bad-utf8', 'duplicate', 'oversized', 'wrong-items', 'html', 'html-mislabeled', 'plain-json', 'html-missing-mime']]
            if os.environ.get('LMSEARCH_ONLY_CASE'): cases = [case for case in cases if case[0] == os.environ['LMSEARCH_ONLY_CASE']]
            for query, kind, count in cases:
                completed = subprocess.run([str(output), query, kind], env=env, check=True, capture_output=True, text=True, timeout=30)
                if os.environ.get('LMSEARCH_DEBUG'): print(completed.stderr, flush=True)
                report = json.loads(completed.stdout); results.append({'case': query, 'type': kind, **report})
                check(report['done'] and report['callbacks'] == 1, query + ': completion exactly once')
                check(report['deferredStart'] and report['callbacksOnMainThread'], query + ': real queued main callback')
                check(report['capturedObjectLifetimePassed'], query + ': captured ObjC lifetime across pool drain')
                check(report['workerCallbacksQueued'] > 0 and report['workerCallbacksQueued'] == report['workerPoolsDrainedBeforeCallback'], query + ': worker autoreleasepool drained before parsing callback')
                check(report['pendingMainBlocks'] == 0, query + ': no abandoned queued blocks')
                check(report['foundationJSONParseCalls'] == 0, query + ': Search bypasses Foundation JSON decoder')
                if count is None:
                    check(report['errorCode'] != 0, query + ': malformed/API/HTTP/oversized response fails safely')
                else:
                    check(report['errorCode'] == 0 and report['itemsArray'] and report['itemsCount'] == count, query + ': actual normalized model count')
                    if count:
                        check(report['firstTitle'] == 'Русский 🎵 café "quoted" \n slash/ backslash\\ 😀', query + ': UTF8/escapes survive complete path')
                if query == 'duplicate-albums': check(report['firstAlbumID'] == '2', 'repeated albums field preserves final member through TLS/parser/API/model')
                if query == 'duplicate': check(report['errorDomain'] == 'LocalMusic.SearchResults', 'duplicate root result is decoded last-wins then rejected for missing model shape')
                if query in ['html', 'html-mislabeled', 'plain-json', 'html-missing-mime']: check(report['errorCode'] == 18, 'actual Search MIME/prefix gate rejects non-JSON response')
                if query == 'slow':
                    check(report['hostQueueWarmupPassed'] and report['productionQueueLimit'] == 2, 'host compatibility warmup restores actual production queue limit')
                    check(report['newerRequestCompletedFirst'], 'distinct asynchronous requests complete independently out of order')
            check(not fixture.errors, 'fixture server has no unexpected exceptions')
            check(len(fixture.requests) == len(cases) + int(any(case[0] == 'slow' for case in cases)), 'all expected requests traversed actual TLS')
            for request in fixture.requests:
                check(request['path'] == '/search' and request['authorizationCorrect'] and request['cookieAbsent'] and request['internalLaneAbsent'], 'real request stays API-bound without cookies/internal HTTP metadata')
            check(len(SearchFixture.body('large', 'tracks')) == 78698, 'large fixture matches reported device response size')
            if any(hashlib.sha256((ROOT / path).read_bytes()).hexdigest() != digest for path, digest in sources.items()):
                raise RuntimeError('Production source changed during execution; rerun after freeze')
            artifact = ROOT / 'build/search-integration-report.json'
            artifact.write_text(json.dumps({'checks': checks, 'failures': 0, 'selection': os.environ.get('LMSEARCH_ONLY_CASE', 'all'), 'scope': 'HOST_GNUSTEP_QUEUED_REAL_TLS_API_SEARCH_MODEL_NO_UIKIT', 'source_sha256': sources, 'cases': results}, indent=2, ensure_ascii=False) + '\n')
            print('Search integration: %d checks, 0 failures; %d cases; actual TLS + queued main callbacks' % (checks, len(cases)))
        finally: fixture.close()

if __name__ == '__main__': main()
