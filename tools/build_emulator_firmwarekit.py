#!/usr/bin/env python3
"""Build pinned firmwarekit with a longer host deadline; no guest readiness checks change."""
import difflib,hashlib,json,os,shlex,shutil,subprocess,tarfile
from pathlib import Path
from bootstrap_emulator import ROOT,BASE,SOURCE,ASSETS,digest,environment

def main():
    archive=BASE/'downloads'/ASSETS[1][0]
    if digest(archive)!=ASSETS[1][1]: raise RuntimeError('Pinned source archive hash mismatch')
    with tarfile.open(archive) as bundle:
        for item in bundle.getmembers():
            if item.isfile():
                relative=Path(item.name).relative_to('LightTouch-v0.0.15')
                if (SOURCE/relative).read_bytes()!=bundle.extractfile(item).read():
                    raise RuntimeError('Original extracted source differs from pinned archive: '+str(relative))
    rust=BASE/'rust'; downloads=BASE/'rust-downloads'; downloads.mkdir(exist_ok=True)
    for item in json.loads((ROOT/'tools/emulator_rust_packages.json').read_text()):
        deb=downloads/item['file']
        if not deb.exists(): subprocess.run(['apt-get','download',item['name']+'='+item['version']],cwd=downloads,check=True)
        if digest(deb)!=item['sha256']: raise RuntimeError('Ubuntu package hash mismatch: '+str(deb))
        subprocess.run(['dpkg-deb','-x',str(deb),str(rust)],check=True)
    source=BASE/'source-build/LightTouch-v0.0.15'
    if not source.exists(): shutil.copytree(SOURCE,source)
    rel='crates/lighttouch-firmware/src/k48_recipe.rs'
    original=(SOURCE/rel).read_text(); expected=original.replace('oneshot_timeout: 900.0','oneshot_timeout: 3600.0')
    assert original.count('oneshot_timeout: 900.0')==1
    patch=''.join(difflib.unified_diff(original.splitlines(True),expected.splitlines(True),fromfile='a/'+rel,tofile='b/'+rel))
    if patch!=(ROOT/'tools/patches/lighttouch-v0.0.15-seal-deadline.patch').read_text():
        raise RuntimeError('Documented patch does not match the compiled source delta')
    (source/rel).write_text(expected)
    # Check all other source bytes against the pinned original, without generated target/.
    for f in SOURCE.rglob('*'):
        if f.is_file() and f.relative_to(SOURCE).as_posix()!=rel:
            if digest(f)!=digest(source/f.relative_to(SOURCE)): raise RuntimeError('Unexpected source change: '+str(f))
    host=ROOT/'toolchain/host'; clang=ROOT/'toolchain/linux/iphone/bin/clang'
    wrapper=BASE/'rust-cc'; wrapper.write_text('#!/bin/sh\nexec '+shlex.quote(str(clang))+' -target x86_64-linux-gnu --gcc-toolchain='+shlex.quote(str(host/'usr'))+' -fuse-ld='+shlex.quote(str(host/'usr/bin/x86_64-linux-gnu-ld.bfd'))+' "$@"\n'); wrapper.chmod(0o755)
    rbase=rust/'usr/lib/rust-1.91'; env=dict(os.environ)
    env.update(CARGO_HOME=str(BASE/'rust-cargo'),RUSTC=str(rbase/'bin/rustc'),CC=str(wrapper),AR=str(clang.parent/'llvm-ar'),CARGO_TARGET_X86_64_UNKNOWN_LINUX_GNU_LINKER=str(wrapper),CARGO_BUILD_JOBS='1',CARGO_TARGET_DIR=str(source/'target'),CARGO_PROFILE_RELEASE_LTO='false',CARGO_PROFILE_RELEASE_CODEGEN_UNITS='4')
    env['LD_LIBRARY_PATH']=':'.join(map(str,[rbase/'lib',rust/'usr/lib/x86_64-linux-gnu',host/'usr/lib/x86_64-linux-gnu',host/'usr/lib']))
    env['PATH']=str(rbase/'bin')+':'+env['PATH']
    versions={}
    for tool in ['rustc','cargo']:
        versions[tool]=subprocess.check_output([str(rbase/'bin'/tool),'--version'],env=env,text=True).strip()
        print(versions[tool],flush=True)
    subprocess.run([str(rbase/'bin/cargo'),'build','--release','--locked','-p','lighttouch-firmware'],cwd=source,env=env,check=True)
    built=source/'target/release/firmwarekit'; dest=BASE/'firmwarekit-timeout3600';shutil.copy2(built,dest)
    metadata={'version':'0.0.15','source_sha256':ASSETS[1][1],'patch':'tools/patches/lighttouch-v0.0.15-seal-deadline.patch','patch_sha256':digest(ROOT/'tools/patches/lighttouch-v0.0.15-seal-deadline.patch'),'firmwarekit_sha256':digest(dest),'deadline_seconds':3600,'guest_readiness_checks':'UNCHANGED','profile':'release, lto=false, codegen-units=4, jobs=1'}
    metadata['compiler_versions']=versions
    metadata['cargo_lock_sha256']=digest(source/'Cargo.lock')
    metadata['original_release_binary_sha256']=digest(BASE/'appimage-0.0.15/usr/lib/lighttouch/firmwarekit')
    probe=subprocess.check_output([str(dest),'oneshot','{"mode":{"machines":{}}}'],env=environment(),text=True)
    (BASE/'sourcebuild-machines.json').write_text(probe)
    metadata['machine_loader_probe']='PASS (enumeration only; no guest boot)'
    (BASE/'firmwarekit-timeout3600.json').write_text(json.dumps(metadata,indent=2)+'\n');print(json.dumps(metadata),flush=True)
if __name__=='__main__':main()
