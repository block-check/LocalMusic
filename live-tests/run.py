#!/usr/bin/env python3
"""Read-only authenticated production checks; tokens travel only on private pipes."""
from pathlib import Path
import argparse
from datetime import datetime, timezone
import hashlib
import importlib.util
import json
import os
import resource
import struct
import subprocess
import sys
import threading
from config import load_token, save_token, TokenConfigError
ROOT=Path(__file__).resolve().parents[1]
HOST=ROOT/'toolchain/host';BIN=ROOT/'toolchain/linux/iphone/bin'

def emit(value): print(json.dumps(value),flush=True)
def build():
    sys.path.insert(0,str(ROOT/'tools'))
    spec=importlib.util.spec_from_file_location('live_mbedtls',ROOT/'tools/build_host_mbedtls.py');builder=importlib.util.module_from_spec(spec);spec.loader.exec_module(builder);library=builder.build()
    names=['LMStreamProxy.m','LMHTTPRules.c','LMHTTPTransport.m','LMTransportRules.c','LMAPIClient.m','LMSearchJSON.m','LMSearchResults.m','LMContentClient.m','LMDiskCache.m','LMCatalogClient.m','LMOAuthClient.m','LMDiagnosticReport.m']
    sources=[ROOT/'App'/name for name in names]+[ROOT/'live-tests/LiveClient.m',ROOT/'live-tests/QueuedMain.m']
    helper=ROOT/'live-tests/ReadOnlyChecks.m'
    if helper.exists():sources.append(helper)
    inputs=sources+[Path(__file__).resolve(),ROOT/'live-tests/config.py']+list((ROOT/'App').glob('*.h'))+[ROOT/'App/cacert.pem',ROOT/'live-tests/include/dispatch/dispatch.h',ROOT/'live-tests/LiveSupport.h']
    hashes={str(path.relative_to(ROOT)):hashlib.sha256(path.read_bytes()).hexdigest() for path in inputs}
    output=ROOT/'build/live-tests/LiveClient';output.parent.mkdir(parents=True,exist_ok=True)
    env=dict(os.environ);env.pop('YANDEX_MUSIC_TOKEN',None);env['LD_LIBRARY_PATH']=':'.join([str(HOST/'usr/lib/x86_64-linux-gnu'),str(HOST/'usr/lib')])
    command=[str(BIN/'clang'),'-target','x86_64-linux-gnu','-g','-rdynamic','-fobjc-runtime=gcc','-fblocks','-fconstant-string-class=NSConstantString','-fobjc-exceptions','-fexceptions','-pthread',*builder.config_flags(),'-DLM_APP_CA_PATH="'+str(ROOT/'App/cacert.pem')+'"','--gcc-toolchain='+str(HOST/'usr'),'-fuse-ld='+str(HOST/'usr/bin/x86_64-linux-gnu-ld.bfd')]
    command+=['-I'+str(path) for path in [ROOT/'live-tests/include',ROOT/'tests/oauth/include',ROOT/'tests/host/include',HOST/'include',HOST/'usr/include',HOST/'usr/include/GNUstep',HOST/'usr/lib/gcc/x86_64-linux-gnu/13/include',ROOT/'App',ROOT/'live-tests',ROOT/'toolchain/mbedtls-3.6.8/include']]
    command+=['-L'+str(HOST/'usr/lib'),'-L'+str(HOST/'usr/lib/x86_64-linux-gnu'),*map(str,sources),str(library),'-lBlocksRuntime','-lgnustep-base','-lobjc','-l:libcrypto.so.3','-ldl','-o',str(output)]
    subprocess.run(command,env=env,check=True)
    if any(hashlib.sha256((ROOT/path).read_bytes()).hexdigest()!=value for path,value in hashes.items()):raise RuntimeError('Source changed during build; retry after freeze')
    manifest={'source_sha256':hashes,'ca_sha256':hashes['App/cacert.pem'],'tls_library_sha256':hashlib.sha256(library.read_bytes()).hexdigest(),'executable_sha256':hashlib.sha256(output.read_bytes()).hexdigest()}
    (output.parent/'manifest.json').write_text(json.dumps(manifest,indent=2)+'\n')
    return output,env

def read_exact(fd,count):
    data=bytearray()
    while len(data)<count:
        chunk=os.read(fd,count-len(data))
        if not chunk:return None
        data.extend(chunk)
    return bytes(data)

def execute(output,env,mode,token,track_id=None):
    initial_read,initial_write=os.pipe();store_read,store_write=os.pipe();ack_read,ack_write=os.pipe()
    child_env=dict(env);child_env.pop('YANDEX_MUSIC_TOKEN',None)
    child_env.update(LM_LIVE_INPUT_FD=str(initial_read),LM_LIVE_STORE_FD=str(store_write),LM_LIVE_ACK_FD=str(ack_read))
    process=subprocess.Popen([str(output),mode,*([track_id] if track_id else [])],env=child_env,pass_fds=(initial_read,store_write,ack_read),stdout=subprocess.PIPE,stderr=subprocess.DEVNULL,text=True)
    os.close(initial_read);os.close(store_write);os.close(ack_read)
    encoded=token.encode() if token else b''
    payload=memoryview(struct.pack('>I',len(encoded))+encoded)
    while payload:payload=payload[os.write(initial_write,payload):]
    os.close(initial_write)
    def writer():
        try:
            while True:
                size=read_exact(store_read,4)
                if size is None:return
                count=struct.unpack('>I',size)[0]
                if not 0<count<=8192:return
                data=read_exact(store_read,count)
                if data is None:return
                accepted=False
                try:save_token(data.decode('utf-8'));accepted=True
                except (TokenConfigError,UnicodeError):pass
                os.write(ack_write,b'\1' if accepted else b'\0')
        finally:os.close(store_read);os.close(ack_write)
    thread=threading.Thread(target=writer,daemon=True);thread.start()
    reports=[]
    started=datetime.now(timezone.utc).isoformat()
    manifest=json.loads((output.parent/'manifest.json').read_text())
    for line in process.stdout:
        try:report=json.loads(line)
        except (ValueError,TypeError):report={'status':'FAIL','reason':'Unexpected native output redacted'}
        if not isinstance(report,dict):report={'status':'FAIL','reason':'Unexpected native output redacted'}
        reports.append(report);emit(report)
        directory=ROOT/'build/live-tests';directory.mkdir(parents=True,exist_ok=True)
        (directory/'report.json').write_text(json.dumps({'scope':'LIVE_AUTHENTICATED_READ_ONLY_PRODUCTION_TRANSPORT_NO_UIKIT','started_utc':started,'source_manifest':manifest,'reports':reports},indent=2)+'\n')
    code=process.wait();thread.join(2)
    return code

def main():
    resource.setrlimit(resource.RLIMIT_CORE,(0,0))
    parser=argparse.ArgumentParser(description=__doc__);parser.add_argument('--login',action='store_true');parser.add_argument('--build-only',action='store_true');parser.add_argument('--test',action='store_true');parser.add_argument('--track-id')
    args=parser.parse_args()
    try:token=None if args.build_only else load_token()
    except TokenConfigError:emit({'status':'FAIL','reason':'Private token configuration is unsafe or invalid'});return 2
    if not token and not args.login and not args.build_only:
        for component in ['account','search','liked-tracks','liked-albums','playlists','artist','album','cover','stream','lyrics']:emit({'component':component,'status':'SKIP','reason':'YANDEX_MUSIC_TOKEN is absent'})
        return 0
    output,env=build()
    if args.build_only:emit({'event':'built','ca_sha256':hashlib.sha256((ROOT/'App/cacert.pem').read_bytes()).hexdigest()});return 0
    # The user may have placed the private token while compilation ran.
    try:token=load_token()
    except TokenConfigError:emit({'status':'FAIL','reason':'Private token configuration is unsafe or invalid'});return 2
    if not token and not args.login:
        emit({'status':'SKIP','reason':'YANDEX_MUSIC_TOKEN is absent'});return 0
    if not token:
        # The native App default authorization profile is deliberately NOT used.
        # This explicitly requested bootstrap sends only music:content music:read.
        result=subprocess.run([sys.executable,str(ROOT/'live-tests/login.py')])
        if result.returncode:return result.returncode
        try:token=load_token()
        except TokenConfigError:return 2
        if not token:emit({'status':'SKIP','reason':'YANDEX_MUSIC_TOKEN is absent'});return 0
    return execute(output,env,'test',token,args.track_id)
if __name__=='__main__':raise SystemExit(main())
