#!/usr/bin/env python3
"""Run actual loopback proxy sockets on GNUstep with fixture-only upstream TLS."""
from pathlib import Path
import argparse
import os
import subprocess

ROOT = Path(__file__).resolve().parents[1]
HOST = ROOT / 'toolchain/host'
BIN = ROOT / 'toolchain/linux/iphone/bin'


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--build-only', action='store_true')
    args = parser.parse_args()
    output = ROOT / 'build/host/ProxyIntegrationTests'
    output.parent.mkdir(parents=True, exist_ok=True)
    host_env = dict(os.environ)
    host_env['LD_LIBRARY_PATH'] = ':'.join([str(HOST / 'usr/lib/x86_64-linux-gnu'), str(HOST / 'usr/lib')])
    command = [str(BIN / 'clang'), '-target', 'x86_64-linux-gnu', '-g', '-rdynamic',
               '-fobjc-runtime=gcc', '-fblocks', '-fconstant-string-class=NSConstantString',
               '-fobjc-exceptions', '-fexceptions', '-pthread',
               '--gcc-toolchain=' + str(HOST / 'usr'),
               '-fuse-ld=' + str(HOST / 'usr/bin/x86_64-linux-gnu-ld.bfd'),
               '-I' + str(ROOT / 'tests/host/include'), '-I' + str(HOST / 'include'),
               '-I' + str(HOST / 'usr/include'), '-I' + str(HOST / 'usr/include/GNUstep'),
               '-I' + str(HOST / 'usr/lib/gcc/x86_64-linux-gnu/13/include'), '-I' + str(ROOT / 'App'),
               '-L' + str(HOST / 'usr/lib'), '-L' + str(HOST / 'usr/lib/x86_64-linux-gnu'),
               str(ROOT / 'App/LMStreamProxy.m'), str(ROOT / 'App/LMDiskCache.m'), str(ROOT / 'App/LMHTTPRules.c'),
               str(ROOT / 'App/LMTransportRules.c'), str(ROOT / 'tests/host/ProxyIntegrationTests.m'),
               '-l:libcrypto.so.3', '-lBlocksRuntime', '-lgnustep-base', '-lobjc', '-o', str(output)]
    subprocess.run(command, env=host_env, check=True)
    if not args.build_only:
        subprocess.run([str(output)], env=host_env, check=True, timeout=60)


if __name__ == '__main__':
    main()
