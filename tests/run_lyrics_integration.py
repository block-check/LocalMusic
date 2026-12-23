#!/usr/bin/env python3
"""Actual lyrics client -> verified local TLS metadata/CDN -> parser/cache."""
from pathlib import Path
import base64
import hashlib
import hmac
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
ROOT=Path(__file__).resolve().parents[1]
HOST=ROOT/'toolchain/host';BIN=ROOT/'toolchain/linux/iphone/bin'
def module(name,path):
    spec=importlib.util.spec_from_file_location(name,path);value=importlib.util.module_from_spec(spec);spec.loader.exec_module(value);return value

def build():
    sys.path.insert(0,str(ROOT/'tools'));builder=module('lyrics_mbedtls',ROOT/'tools/build_host_mbedtls.py');library=builder.build()
    names=['LMHTTPTransport.m','LMTransportRules.c','LMContentClient.m','LMDiskCache.m','LMAPIClient.m','LMSearchJSON.m','LMSearchResults.m','LMDiagnosticReport.m']
    sources=[ROOT/'App'/name for name in names]+[ROOT/'tests/host/LyricsIntegrationTests.m']
    tracked=sources+[ROOT/'tests/host/SearchIntegrationTests.m',ROOT/'tests/search/include/dispatch/dispatch.h',Path(__file__).resolve()]+list((ROOT/'App').glob('*.h'))
    hashes={str(path.relative_to(ROOT)):hashlib.sha256(path.read_bytes()).hexdigest() for path in tracked}
    output=ROOT/'build/host/LyricsIntegrationTests';output.parent.mkdir(parents=True,exist_ok=True)
    env=dict(os.environ);env['LD_LIBRARY_PATH']=':'.join([str(HOST/'usr/lib/x86_64-linux-gnu'),str(HOST/'usr/lib')])
    command=[str(BIN/'clang'),'-target','x86_64-linux-gnu','-g','-rdynamic','-fobjc-runtime=gcc','-fblocks','-fconstant-string-class=NSConstantString','-fobjc-exceptions','-fexceptions','-pthread',*builder.config_flags(),'--gcc-toolchain='+str(HOST/'usr'),'-fuse-ld='+str(HOST/'usr/bin/x86_64-linux-gnu-ld.bfd')]
    command+=['-I'+str(path) for path in [ROOT/'tests/search/include',ROOT/'tests/host/include',HOST/'include',HOST/'usr/include',HOST/'usr/include/GNUstep',HOST/'usr/lib/gcc/x86_64-linux-gnu/13/include',ROOT/'App',ROOT/'toolchain/mbedtls-3.6.8/include']]
    command+=['-L'+str(HOST/'usr/lib'),'-L'+str(HOST/'usr/lib/x86_64-linux-gnu'),*map(str,sources),str(library),'-Wl,--wrap=getaddrinfo','-Wl,--wrap=NSSearchPathForDirectoriesInDomains','-lBlocksRuntime','-lgnustep-base','-lobjc','-l:libcrypto.so.3','-ldl','-o',str(output)]
    subprocess.run(command,env=env,check=True)
    if any(hashlib.sha256((ROOT/path).read_bytes()).hexdigest()!=value for path,value in hashes.items()):raise RuntimeError('Source changed during build')
    return output,env,hashes

class Fixture:
    def __init__(self,directory):
        self.directory=directory;self.scenario='';self.requests=[];self.errors=[];self.stop=threading.Event()
        self.context=ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER);self.context.load_cert_chain(directory/'server.pem',directory/'server.key')
        self.socket=socket.socket();self.socket.bind(('127.0.0.1',0));self.socket.listen(16);self.socket.settimeout(.2);self.port=self.socket.getsockname()[1]
        self.thread=threading.Thread(target=self.serve,daemon=True);self.thread.start()
    def serve(self):
        while not self.stop.is_set():
            try:connection,_=self.socket.accept()
            except socket.timeout:continue
            except OSError:return
            threading.Thread(target=self.handle,args=(connection,),daemon=True).start()
    def handle(self,connection):
        try:
            connection.settimeout(5)
            with self.context.wrap_socket(connection,server_side=True) as secured:
                data=bytearray()
                while b'\r\n\r\n' not in data and len(data)<16384:
                    chunk=secured.recv(4096)
                    if not chunk:return
                    data.extend(chunk)
                lines=bytes(data).split(b'\r\n');target=urlsplit(lines[0].split(b' ')[1].decode());headers={key.lower():value.strip() for key,value in (line.split(b':',1) for line in lines[1:] if b':' in line)}
                params=parse_qs(target.query);scenario=self.scenario;metadata=headers.get(b'host')==b'api.music.yandex.net';kind=params.get('format',[''])[0] if metadata else target.path.rsplit('/',1)[-1]
                signature_ok=True
                if metadata:
                    stamp=params.get('timeStamp',[''])[0];sign=params.get('sign',[''])[0]
                    expected=base64.b64encode(hmac.new(b'p93jhgh689SBReK6ghtw62',('123'+stamp).encode(),hashlib.sha256).digest()).decode()
                    signature_ok=stamp.isdigit() and abs(int(stamp)-time.time())<120 and hmac.compare_digest(sign,expected)
                self.requests.append({'metadata':metadata,'format':kind,'signatureOK':signature_ok,'authorization':headers.get(b'authorization',b'').decode(),'clientHeader':headers.get(b'x-yandex-music-client',b'').decode(),'accept':headers.get(b'accept',b'').decode(),'host':headers.get(b'host',b'').decode()})
                if (scenario in ['account-switch-metadata','cancel-metadata'] and metadata) or (scenario in ['account-switch-download','purge-inflight','cancel-download'] and not metadata):
                    (self.directory/'ready').write_text('ready');deadline=time.monotonic()+6
                    while not (self.directory/'changed').exists() and time.monotonic()<deadline:time.sleep(.005)
                    if not (self.directory/'changed').exists():self.errors.append('mutation barrier timed out')
                status=200;mime=b'application/json' if metadata else b'text/plain; charset=utf-8';extra=b''
                if metadata:
                    body=json.dumps({'result':{'downloadUrl':'https://music-lyrics.s3-private.mds.yandex.net/payload/'+kind}}).encode()
                    if scenario in ['alias-mds', 'alias-storage', 'observed-singular']:
                        host={'alias-mds':'music-lyrics.s3.mds.yandex.net','alias-storage':'storage.mds.yandex.net','observed-singular':'music-lyric.s3-private.mds.yandex.net'}[scenario]
                        body=json.dumps({'result':{'downloadUrl':'https://'+host+'/payload/'+kind+'?fixture_signed=not-account-data'}}).encode()
                    if scenario in ['metadata403','error-not-cached']:status=403;body=b'{"error":{"name":"forbidden"}}'
                    elif scenario=='metadata401':status=401;body=b'{"error":{"name":"unauthorized"}}'
                    elif scenario=='fallback404' and kind=='LRC':status=404;body=b'{}'
                    elif scenario=='both-missing':body=b'{"result":null}'
                    elif scenario=='metadata-html':body=b'<html>fixture</html>';mime=b'text/html'
                    elif scenario=='metadata-malformed':body=b'{"result":'
                    elif scenario=='metadata-redirect':status=302;extra=b'Location: https://untrusted.example/\r\n';body=b''
                    elif scenario=='hostile-url':body=b'{"result":{"downloadUrl":"https://untrusted.example/lyrics"}}'
                else:
                    body=b'[00:01.25]Fixture line\n[00:03]Second line' if kind=='LRC' else b'Fixture plain words'
                    if scenario=='download403':status=403;body=b'Expired'
                    elif scenario=='download404' and kind=='LRC':status=404;body=b''
                    elif scenario=='download-html':body=b'<html>fixture</html>';mime=b'text/plain'
                    elif scenario=='download-json':body=b'{"text":"not raw lyrics"}';mime=b'application/json'
                    elif scenario=='download-redirect':status=302;extra=b'Location: https://untrusted.example/\r\n';body=b''
                    elif scenario=='download-oversized':body=b'a'*(1024*1024+1)
                    elif scenario=='bom':body=b'\xef\xbb\xbf'+body
                secured.sendall(b'HTTP/1.1 '+str(status).encode()+b' Fixture\r\nContent-Type: '+mime+b'\r\nContent-Length: '+str(len(body)).encode()+b'\r\n'+extra+b'\r\n'+body)
        except (ssl.SSLError,OSError,ConnectionError):pass
        except Exception as error:self.errors.append(type(error).__name__+': '+str(error))
    def close(self):self.stop.set();self.socket.close();self.thread.join(1)

def main():
    output,env,sources=build();transport=module('lyrics_tls_certs',ROOT/'tests/run_transport_integration.py');checks=0;results=[]
    def check(value,message):
        nonlocal checks
        checks+=1
        if not value:raise AssertionError(message+' '+repr(results[-1] if results else None))
    with tempfile.TemporaryDirectory(prefix='localmusic-lyrics-') as name:
        directory=Path(name);transport.certificates(directory);fixture=Fixture(directory)
        env.update(LMTEST_CA=str(directory/'ca.pem'),LMTEST_PORT=str(fixture.port),LMTEST_DOCUMENTS=str(directory),LMLYRICS_READY=str(directory/'ready'),LMLYRICS_CHANGED=str(directory/'changed'))
        cases=[('success',0,'LRC',2),('bom',0,'LRC',2),('cache-hit',0,'LRC',2),('cache-account-change',0,'LRC',4),('purge-inflight',0,'LRC',4),('fallback404',0,'TEXT',3),('download404',0,'TEXT',4),('metadata403',403,'',1),('metadata401',401,'',1),('error-not-cached',403,'',2),('download403',403,'',2),('both-missing',404,'',2),('metadata-html',4,'',1),('metadata-malformed',None,'',1),('hostile-url',1,'',1),('metadata-redirect',302,'',1),('download-redirect',302,'',2),('download-html',4,'',2),('download-json',4,'',2),('download-oversized',4,'',2),('account-switch-metadata',401,'',1),('account-switch-download',401,'',2),('cancel-metadata',-999,'',3),('cancel-download',-999,'',4),('hint-text',0,'TEXT',2),('hint-both',0,'LRC',2),('hint-format-switch',0,'TEXT',4),('alias-mds',0,'LRC',2),('alias-storage',0,'LRC',2),('observed-singular',0,'LRC',2)]
        try:
            for scenario,code,kind,count in cases:
                fixture.scenario=scenario;fixture.requests=[];fixture.errors=[]
                case_cache=directory/(scenario+"-cache");case_cache.mkdir(mode=0o700);env["LMTEST_CACHES"]=str(case_cache)
                for file in [directory/'ready',directory/'changed']:
                    if file.exists():file.unlink()
                completed=subprocess.run([str(output),scenario],env=env,check=True,capture_output=True,text=True,timeout=25)
                report=json.loads(completed.stdout);results.append({'case':scenario,**report})
                check(report['done'] and report['callbacks']==1 and report['callbacksOnMain'],'one complete result on actual main thread')
                check(report['deferredStart'] and report['workerCallbacksQueued']==report['workerPoolsDrainedBeforeCallback'],'real network and drained worker pools before client callback')
                check(report['pendingMainBlocks']==0,'no queued completion left')
                check(len(fixture.requests)==count and not fixture.errors,'bounded expected HTTP stages and no fixture errors')
                check(report['errorCode']!=0 if code is None else report['errorCode']==code,'correct error classification')
                if not code and code is not None:
                    check(report['format']==kind and report['expectedFixtureText'],'real LRC/TEXT parser result')
                    if kind=='LRC':check(report['lines']==2 and report['firstTime']==1.25,'timed lines and position parsed')
                if scenario in ['alias-mds','alias-storage','observed-singular']:check(fixture.requests[-1]['host']=={'alias-mds':'music-lyrics.s3.mds.yandex.net','alias-storage':'storage.mds.yandex.net','observed-singular':'music-lyric.s3-private.mds.yandex.net'}[scenario],'API-selected existing trusted MDS alias receives actual verified TLS resource GET')
                if scenario=='hint-format-switch':check(report['secondNetworkCallbacks']==2 and report['secondFormat']=='LRC','TEXT preference cache does not suppress a later explicit legacy LRC request')
                if scenario=='hint-text':check(fixture.requests[0]['format']=='TEXT','valid text-only track metadata starts directly with TEXT')
                if scenario=='hint-both':check(fixture.requests[0]['format']=='LRC','available sync metadata preserves initial LRC')
                if scenario=='cache-hit':check(report['secondNetworkCallbacks']==0 and report['secondErrorCode']==0,'cache hit performs no HTTP')
                if scenario in ['cache-account-change','purge-inflight']:check(report['secondNetworkCallbacks']==2 and report['secondErrorCode']==0,'account/purge boundary refetches instead of reusing old cache')
                if scenario.startswith('cancel-'):check(report['secondNetworkCallbacks']==2 and report['secondErrorCode']==0 and report['secondFormat']=='LRC','real transport cancellation does not cache a failure or prevent retry')
                if scenario=='error-not-cached':check(report['secondNetworkCallbacks']==1 and report['secondErrorCode']==403,'failed lyrics are not cached or silently retried')
                if scenario in ['metadata403','metadata401','both-missing','metadata-html','hostile-url','metadata-redirect']:check(report['errorStage']=='metadata','metadata failures retain stage context')
                if scenario in ['download403','download-redirect']:check(report['errorStage']=='download','CDN failures distinguished from metadata authorization')
                for request in fixture.requests:
                    if request['metadata']:check(request['signatureOK'] and request['authorization'] in ['OAuth lyrics-local-fixture-A','OAuth lyrics-local-fixture-B'] and request['clientHeader']=='YandexMusicAndroid/24023621' and request['accept']=='application/json','actual signed metadata GET has correct auth/client headers')
                    else:check(not request['authorization'] and not request['clientHeader'],'signed CDN receives neither OAuth nor metadata client profile')
            if any(hashlib.sha256((ROOT/path).read_bytes()).hexdigest()!=value for path,value in sources.items()):raise RuntimeError('Source changed during execution')
            (ROOT/'build/lyrics-integration-report.json').write_text(json.dumps({'checks':checks,'failures':0,'scope':'HOST_QUEUED_REAL_TLS_CONTENT_PARSER_CACHE_NO_UIKIT','source_sha256':sources,'cases':results},indent=2)+'\n')
            print('Lyrics integration: %d checks, 0 failures; %d cases'%(checks,len(cases)))
        finally:fixture.close()
if __name__=='__main__':main()
