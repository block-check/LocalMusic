#!/usr/bin/env python3
"""Build a read-only signed process probe; never contacts a guest/device."""
import hashlib
import json
from pathlib import Path
import subprocess

ROOT = Path(__file__).resolve().parents[1]

def main():
    tools = ROOT / 'toolchain/linux/iphone/bin'
    sdk = ROOT / 'toolchain/iPhoneOS6.1.sdk'
    source = ROOT / 'tests/ios/GuestProcessProbe.c'
    output = ROOT / 'build/guest-process-probe'
    output.mkdir(parents=True, exist_ok=True)
    obj, exe = output / 'GuestProcessProbe.o', output / 'LocalMusicProcessProbe'
    subprocess.run([str(tools / 'clang'), '-target', 'armv7-apple-ios6.0', '-isysroot', str(sdk),
                    '-mthumb', '-Os', '-Wall', '-Wextra', '-Werror', '-c', str(source), '-o', str(obj)], check=True)
    subprocess.run([str(tools / 'ld'), '-arch', 'armv7', '-iphoneos_version_min', '6.0',
                    '-syslibroot', str(sdk), '-o', str(exe), str(obj), '-lSystem'], check=True)
    exe.chmod(0o755)
    subprocess.run([str(tools / 'ldid'), '-S', str(exe)], check=True)
    manifest = {'status': 'BUILT_NOT_RUN_ON_IOS', 'executable': str(exe.relative_to(ROOT)),
                'sha256': hashlib.sha256(exe.read_bytes()).hexdigest(), 'architecture': 'armv7', 'minimum_ios': '6.0',
                'source_sha256': {str(source.relative_to(ROOT)): hashlib.sha256(source.read_bytes()).hexdigest()},
                'limitations': ['Process layout is rejected unless our own PID/name is verified.',
                                'No runtime process state is established until the helper executes.']}
    (output / 'manifest.json').write_text(json.dumps(manifest, indent=2) + '\n')
    print(json.dumps({'executable': str(exe), 'sha256': manifest['sha256'], 'status': manifest['status']}))

if __name__ == '__main__':
    main()
