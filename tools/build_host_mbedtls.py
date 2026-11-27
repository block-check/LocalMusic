#!/usr/bin/env python3
"""Build the pinned upstream mbedTLS source for local Linux transport tests."""
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import hashlib
import subprocess

ROOT = Path(__file__).resolve().parents[1]
BIN = ROOT / 'toolchain/linux/iphone/bin'
SOURCE = ROOT / 'toolchain/mbedtls-3.6.8'
OUT = ROOT / 'toolchain/host-mbedtls'


def build():
    archive = ROOT / 'toolchain/downloads/mbedtls-3.6.8.tar.bz2'
    if hashlib.sha256(archive.read_bytes()).hexdigest() != 'bc54b818e87f49c0b3281dd85d24adaede0e63b4e822e3fbd49c005a38b9595b':
        raise ValueError('Pinned mbedTLS archive checksum mismatch')
    OUT.mkdir(parents=True, exist_ok=True)
    target = OUT / 'libmbedtls-all.a'
    sources = sorted((SOURCE / 'library').glob('*.c'))
    if target.exists() and target.stat().st_mtime > max(p.stat().st_mtime for p in sources):
        return target
    objects = [OUT / (p.stem + '.o') for p in sources]
    def compile_one(pair):
        source, output = pair
        subprocess.run([str(BIN / 'clang'), '-target', 'x86_64-linux-gnu', '-Os', '-fPIC',
                        '-I' + str(SOURCE / 'include'), '-I' + str(SOURCE / 'library'),
                        '-c', str(source), '-o', str(output)], check=True)
    with ThreadPoolExecutor(max_workers=4) as pool:
        list(pool.map(compile_one, zip(sources, objects)))
    subprocess.run([str(BIN / 'llvm-ar'), 'rcs', str(target), *map(str, objects)], check=True)
    return target


if __name__ == '__main__':
    print(build())
