#!/usr/bin/env python3
"""Build the pinned upstream mbedTLS source for local Linux transport tests."""
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import hashlib
import fcntl
import sys
import subprocess

ROOT = Path(__file__).resolve().parents[1]
if str(ROOT / 'tools') not in sys.path:
    sys.path.insert(0, str(ROOT / 'tools'))
from mbedtls_config import config_flags, inputs, cached, save_manifest
BIN = ROOT / 'toolchain/linux/iphone/bin'
SOURCE = ROOT / 'toolchain/mbedtls-3.6.8'
OUT = ROOT / 'toolchain/host-mbedtls'


def build_locked():
    archive = ROOT / 'toolchain/downloads/mbedtls-3.6.8.tar.bz2'
    if hashlib.sha256(archive.read_bytes()).hexdigest() != 'bc54b818e87f49c0b3281dd85d24adaede0e63b4e822e3fbd49c005a38b9595b':
        raise ValueError('Pinned mbedTLS archive checksum mismatch')
    OUT.mkdir(parents=True, exist_ok=True)
    target = OUT / 'libmbedtls-all.a'
    sources = sorted((SOURCE / 'library').glob('*.c'))
    flags = ['-target', 'x86_64-linux-gnu', '-Os', '-fPIC', '-pthread', *config_flags(), '-I' + str(SOURCE / 'include'), '-I' + str(SOURCE / 'library')]
    record = inputs('x86_64-linux-gnu', flags)
    if cached(target, record):
        return target
    objects = [OUT / (p.stem + '.o') for p in sources]
    def compile_one(pair):
        source, output = pair
        subprocess.run([str(BIN / 'clang'), *flags, '-c', str(source), '-o', str(output)], check=True)
    with ThreadPoolExecutor(max_workers=2) as pool:
        list(pool.map(compile_one, zip(sources, objects)))
    temporary = target.with_suffix('.a.tmp')
    if temporary.exists(): temporary.unlink()
    subprocess.run([str(BIN / 'llvm-ar'), 'rcs', str(temporary), *map(str, objects)], check=True)
    if inputs('x86_64-linux-gnu', flags) != record:
        raise RuntimeError('mbedTLS inputs changed during host build')
    temporary.replace(target)
    save_manifest(target, record)
    return target


def build():
    OUT.mkdir(parents=True, exist_ok=True)
    with (OUT / '.build.lock').open('w') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        return build_locked()


if __name__ == '__main__':
    print(build())
