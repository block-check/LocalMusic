#!/usr/bin/env python3
"""Exercise authoritative liked membership and real queue/session behavior offline."""
from pathlib import Path
import os
import subprocess

ROOT=Path(__file__).resolve().parents[1]
HOST=ROOT/'toolchain/host'
BIN=ROOT/'toolchain/linux/iphone/bin'


def main():
    output=ROOT/'build/host/LikedTracksContractTests';output.parent.mkdir(parents=True,exist_ok=True)
    env=dict(os.environ);env['LD_LIBRARY_PATH']=':'.join([str(HOST/'usr/lib/x86_64-linux-gnu'),str(HOST/'usr/lib')])
    command=[str(BIN/'clang'),'-target','x86_64-linux-gnu','-fobjc-runtime=gcc','-fblocks','-fconstant-string-class=NSConstantString','-fobjc-exceptions','-fexceptions','-pthread',
             '--gcc-toolchain='+str(HOST/'usr'),'-fuse-ld='+str(HOST/'usr/bin/x86_64-linux-gnu-ld.bfd')]
    command+=['-I'+str(p) for p in (ROOT/'tests/host/include',HOST/'usr/include',HOST/'usr/include/GNUstep',HOST/'usr/lib/gcc/x86_64-linux-gnu/13/include',ROOT/'App')]
    command+=['-L'+str(HOST/'usr/lib'),'-L'+str(HOST/'usr/lib/x86_64-linux-gnu')]
    command+=[str(ROOT/p) for p in ('App/LMLikedTracks.m','App/LMPlaybackQueue.m','App/LMPlaybackSession.m','tests/host/LikedTracksContractTests.m')]
    command+=['-lBlocksRuntime','-lgnustep-base','-lobjc','-l:libcrypto.so.3','-o',str(output)]
    subprocess.run(command,env=env,check=True)
    subprocess.run([str(output)],env=env,check=True)


if __name__=='__main__':main()
