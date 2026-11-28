#!/usr/bin/env python3
"""Execute real API code on GNUstep; network/credentials/dispatch are test doubles."""
from pathlib import Path
import os
import subprocess

ROOT = Path(__file__).resolve().parents[1]
HOST = ROOT / 'toolchain/host'
BIN = ROOT / 'toolchain/linux/iphone/bin'


def main():
    output = ROOT / 'build/host/APIContractTests'
    output.parent.mkdir(parents=True, exist_ok=True)
    host_env = dict(os.environ)
    host_env['LD_LIBRARY_PATH'] = ':'.join([str(HOST / 'usr/lib/x86_64-linux-gnu'),
                                          str(HOST / 'usr/lib')])
    command = [str(BIN / 'clang'), '-target', 'x86_64-linux-gnu',
               '-fobjc-runtime=gcc', '-fblocks', '-fconstant-string-class=NSConstantString',
               '-fobjc-exceptions', '-fexceptions', '-pthread',
               '--gcc-toolchain=' + str(HOST / 'usr'),
               '-fuse-ld=' + str(HOST / 'usr/bin/x86_64-linux-gnu-ld.bfd'),
               '-I' + str(ROOT / 'tests/host/include'), '-I' + str(HOST / 'include'),
               '-I' + str(HOST / 'usr/include'), '-I' + str(HOST / 'usr/include/GNUstep'),
               '-I' + str(HOST / 'usr/lib/gcc/x86_64-linux-gnu/13/include'),
               '-I' + str(ROOT / 'App'),
               '-L' + str(HOST / 'usr/lib'), '-L' + str(HOST / 'usr/lib/x86_64-linux-gnu'),
               str(ROOT / 'App/LMAPIClient.m'), str(ROOT / 'App/LMSearchJSON.m'), str(ROOT / 'App/LMSearchResults.m'), str(ROOT / 'App/LMDiagnosticReport.m'), str(ROOT / 'App/LMTransportRules.c'),
               str(ROOT / 'tests/host/APIContractTests.m'),
               '-lBlocksRuntime', '-lgnustep-base', '-lobjc', '-l:libcrypto.so.3',
               '-o', str(output)]
    subprocess.run(command, env=host_env, check=True)
    subprocess.run([str(output)], env=host_env, check=True)


if __name__ == '__main__':
    main()
