#!/usr/bin/env python3
"""Build upstream mbedTLS 3.6.8 as a static ARMv7 archive for iOS 6."""
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import hashlib
import json
import fcntl
from mbedtls_config import config_flags, inputs, cached, save_manifest
import subprocess
import tarfile

ROOT = Path(__file__).resolve().parents[1]
ARCHIVE = ROOT / 'toolchain/downloads/mbedtls-3.6.8.tar.bz2'
SOURCE = ROOT / 'toolchain/mbedtls-3.6.8'
OUT = ROOT / 'toolchain/mbedtls-armv7'
BIN = ROOT / 'toolchain/linux/iphone/bin'
SDK = ROOT / 'toolchain/iPhoneOS6.1.sdk'
EXPECTED = 'bc54b818e87f49c0b3281dd85d24adaede0e63b4e822e3fbd49c005a38b9595b'


def build_locked():
    if hashlib.sha256(ARCHIVE.read_bytes()).hexdigest() != EXPECTED:
        raise ValueError('Upstream mbedTLS archive checksum mismatch')
    if not SOURCE.is_dir():
        with tarfile.open(ARCHIVE) as archive:
            archive.extractall(ROOT / 'toolchain', filter='data')
    OUT.mkdir(parents=True, exist_ok=True)
    sources = sorted((SOURCE / 'library').glob('*.c')) + [ROOT / 'tools/mbedtls_ios6_time.c']
    flags = ['-target', 'armv7-apple-ios6.0', '-isysroot', str(SDK), '-mthumb', '-Os', '-fPIC', '-ffunction-sections', '-fdata-sections', '-D_FILE_OFFSET_BITS=64', '-DMBEDTLS_PLATFORM_MS_TIME_ALT', *config_flags(), '-I' + str(SOURCE / 'include'), '-I' + str(SOURCE / 'library')]
    record = inputs('armv7-apple-ios6.0', flags, [ROOT / 'tools/mbedtls_ios6_time.c'])
    target = OUT / 'libmbedtls-all.a'
    if cached(target, record):
        print('Verified cached library', target, flush=True); return target
    objects = [OUT / (p.stem + '.o') for p in sources]
    def compile_one(pair):
        source, output = pair
        command = [str(BIN / 'clang'), *flags, '-c', str(source), '-o', str(output)]
        result = subprocess.run(command, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        if result.returncode:
            raise RuntimeError(source.name + '\n' + result.stdout)
        return source.name
    with ThreadPoolExecutor(max_workers=2) as pool:
        for name in pool.map(compile_one, zip(sources, objects)):
            print('Compiled', name, flush=True)
    target = OUT / 'libmbedtls-all.a'
    temporary = target.with_suffix('.a.tmp')
    if temporary.exists():
        temporary.unlink()
    subprocess.run([str(BIN / 'llvm-ar'), 'rcs', str(temporary), *map(str, objects)], check=True)
    if inputs('armv7-apple-ios6.0', flags, [ROOT / 'tools/mbedtls_ios6_time.c']) != record:
        raise RuntimeError('mbedTLS inputs changed during ARM build')
    temporary.replace(target)
    manifest = save_manifest(target, record)
    print('Library SHA256', manifest['library_sha256'], flush=True)
    print('Created', target)


def main():
    OUT.mkdir(parents=True, exist_ok=True)
    with (OUT / '.build.lock').open('w') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        return build_locked()


if __name__ == '__main__':
    main()
