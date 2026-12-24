#!/usr/bin/env python3
"""Execute real lyrics/cover parser and client with fixture transport."""
from pathlib import Path
import os
import subprocess

ROOT = Path(__file__).resolve().parents[1]
HOST = ROOT / 'toolchain/host'
BIN = ROOT / 'toolchain/linux/iphone/bin'


def main():
    output = ROOT / 'build/host/ContentContractTests'
    output.parent.mkdir(parents=True, exist_ok=True)
    host_env = dict(os.environ)
    host_env['LD_LIBRARY_PATH'] = ':'.join([str(HOST / 'usr/lib/x86_64-linux-gnu'),
                                          str(HOST / 'usr/lib')])
    command = [str(BIN / 'clang'), '-target', 'x86_64-linux-gnu',
               '-g', '-O0', '-fobjc-runtime=gcc', '-fblocks', '-fconstant-string-class=NSConstantString',
               '-fobjc-exceptions', '-fexceptions', '-pthread',
               '--gcc-toolchain=' + str(HOST / 'usr'),
               '-fuse-ld=' + str(HOST / 'usr/bin/x86_64-linux-gnu-ld.bfd'),
               '-I' + str(ROOT / 'tests/host/include'), '-I' + str(HOST / 'include'),
               '-I' + str(HOST / 'usr/include'), '-I' + str(HOST / 'usr/include/GNUstep'),
               '-I' + str(HOST / 'usr/lib/gcc/x86_64-linux-gnu/13/include'),
               '-I' + str(ROOT / 'App'),
               '-L' + str(HOST / 'usr/lib'), '-L' + str(HOST / 'usr/lib/x86_64-linux-gnu'),
               str(ROOT / 'App/LMContentClient.m'), str(ROOT / 'App/LMArtworkLoader.m'), str(ROOT / 'App/LMPlaybackSelection.m'), str(ROOT / 'App/LMPlaybackQueue.m'), str(ROOT / 'App/LMDiskCache.m'), str(ROOT / 'App/LMTransportRules.c'),
               str(ROOT / 'tests/host/ContentContractTests.m'),
               '-lBlocksRuntime', '-lgnustep-base', '-lobjc', '-l:libcrypto.so.3', '-ldl',
               '-o', str(output)]
    subprocess.run(command, env=host_env, check=True)
    subprocess.run([str(output)], env=host_env, check=True)


if __name__ == '__main__':
    main()
