#!/usr/bin/env python3
"""Build/sign the VM-only installer diagnostic; never connects to a guest."""
import hashlib
import json
import os
from pathlib import Path
import subprocess

ROOT = Path(__file__).resolve().parents[1]
BIN = ROOT / 'toolchain/linux/iphone/bin'

def main():
    sdk = Path(os.environ.get('SDKROOT', ROOT / 'toolchain/iPhoneOS6.1.sdk'))
    out = ROOT / 'build/guest-installer'
    out.mkdir(parents=True, exist_ok=True)
    source = ROOT / 'tests/ios/GuestIPAInstaller.m'
    entitlement = ROOT / 'tests/ios/GuestIPAInstaller.entitlements.plist'
    obj = out / 'GuestIPAInstaller.o'
    exe = out / 'LocalMusicGuestInstaller'
    subprocess.run([str(BIN/'clang'), '-target','armv7-apple-ios6.0','-isysroot',str(sdk),
                    '-mthumb','-fno-objc-arc','-Os','-Wall','-Wextra','-Werror',
                    '-c',str(source),'-o',str(obj)],check=True)
    subprocess.run([str(BIN/'ld'),'-arch','armv7','-iphoneos_version_min','6.0',
                    '-syslibroot',str(sdk),'-o',str(exe),str(obj),'-lSystem','-lobjc',
                    '-framework','Foundation','-framework','CoreFoundation'],check=True)
    exe.chmod(0o755)
    subprocess.run([str(BIN/'ldid'),'-S'+str(entitlement),str(exe)],check=True)
    manifest = {'status':'BUILT_NOT_RUN_ON_IOS','sha256':hashlib.sha256(exe.read_bytes()).hexdigest(),
        'sources':{str(p.relative_to(ROOT)):hashlib.sha256(p.read_bytes()).hexdigest()
                   for p in (source,entitlement,Path(__file__))},
        'architecture':'armv7','minimum_ios':'6.0','guest_timeout_seconds':45,
        'abi_sources':['https://github.com/akemin-dayo/AppSync/blob/master/appinst/appinst.m',
                       'https://github.com/davidmurray/ios-reversed-headers/blob/master/MobileInstallation/MobileInstallation.h'],
        'limitations':['Private API presence/permission/installation not validated on guest.',
                       'Zero API return is not verified bundle installation; driver must independently check.',
                       'MobileInstallation may consume/delete uploaded IPA.']}
    (out/'manifest.json').write_text(json.dumps(manifest,indent=2)+'\n')
    print(json.dumps({'executable':str(exe),'sha256':manifest['sha256'],'status':manifest['status']}))

if __name__=='__main__':
    main()
