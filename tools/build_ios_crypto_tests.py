#!/usr/bin/env python3
"""Build an ARMv7 runtime check of the same crypto library as the application."""
import hashlib
import json
from pathlib import Path
import subprocess

ROOT = Path(__file__).resolve().parents[1]
from mbedtls_config import config_flags, require_library, sha256 as tls_sha256, HEADER as TLS_CONFIG_HEADER
BIN = ROOT / 'toolchain/linux/iphone/bin'
SDK = ROOT / 'toolchain/iPhoneOS6.1.sdk'


def main():
    out = ROOT / 'build/ios-crypto-tests'
    out.mkdir(parents=True, exist_ok=True)
    obj = out / 'CryptoRuntimeTests.o'
    library = ROOT / 'toolchain/mbedtls-armv7/libmbedtls-all.a'
    require_library(library, 'armv7-apple-ios6.0')
    subprocess.run([str(BIN / 'clang'), '-target', 'armv7-apple-ios6.0', '-isysroot', str(SDK),
                    '-mthumb', '-Os', '-Wall', '-Wextra', '-DMBEDTLS_PLATFORM_MS_TIME_ALT', *config_flags(),
                    '-I' + str(ROOT / 'toolchain/mbedtls-3.6.8/include'), '-c',
                    str(ROOT / 'tests/ios/CryptoRuntimeTests.c'), '-o', str(obj)], check=True)
    exe = out / 'LocalMusicCryptoTests'
    subprocess.run([str(BIN / 'ld'), '-arch', 'armv7', '-iphoneos_version_min', '6.0',
                    '-syslibroot', str(SDK), '-dead_strip', '-o', str(exe), str(obj), str(library), '-lSystem'], check=True)
    exe.chmod(0o755)
    subprocess.run([str(BIN / 'ldid'), '-S', str(exe)], check=True)
    (out / 'manifest.json').write_text(json.dumps({'status': 'BUILT_NOT_RUN_ON_IOS',
        'executable': str(exe.relative_to(ROOT)), 'sha256': hashlib.sha256(exe.read_bytes()).hexdigest(),
        'library_sha256': hashlib.sha256(library.read_bytes()).hexdigest(),
        'mbedtls_config_sha256': tls_sha256(TLS_CONFIG_HEADER)}, indent=2) + '\n')
    print('Built, NOT RUN:', exe)


if __name__ == '__main__':
    main()
