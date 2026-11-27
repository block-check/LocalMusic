#!/usr/bin/env python3
"""Download pinned local tools/SDK archives; never install system packages.

The SDK archive is third-party hosted Apple SDK material. Public availability
is not a license grant. Users must ensure they have appropriate SDK rights.
"""
import hashlib
from pathlib import Path, PurePosixPath
import subprocess
import tarfile
import zipfile

ROOT = Path(__file__).resolve().parents[1]
BASE = ROOT / 'toolchain'
DOWNLOADS = BASE / 'downloads'
ASSETS = [
    ('cacert.pem',
     'https://curl.se/ca/cacert-2026-11-05.pem',
     '427c064216761a1e72a8b30f0d954d08cb6e4435a82091fb865afd20c8497285'),
    ('mbedtls-3.6.8.tar.bz2',
     'https://github.com/Mbed-TLS/mbedtls/releases/download/mbedtls-3.6.8/mbedtls-3.6.8.tar.bz2',
     'bc54b818e87f49c0b3281dd85d24adaede0e63b4e822e3fbd49c005a38b9595b'),
    ('iOSToolchain-x86_64.tar.xz',
     'https://github.com/L1ghtmann/llvm-project/releases/download/test-210562a/iOSToolchain-x86_64.tar.xz',
     'a72a7a577e2fbe2838b6b5e9c72034fa7d114af96f0e1d4b016f18730ce4056e'),
    ('iPhoneOS6.1.sdk.zip',
     'https://github.com/growtopiajaw/iPhoneOS-SDK/releases/download/v1.0/iPhoneOS6.1.sdk.zip',
     '2696df17fc48e1b6ea3f7acd346b5f2356fb5c6cc60b0f3aaca0c24522d761de'),
]


def digest(path):
    value = hashlib.sha256()
    with path.open('rb') as source:
        for block in iter(lambda: source.read(1024 * 1024), b''):
            value.update(block)
    return value.hexdigest()


def main():
    DOWNLOADS.mkdir(parents=True, exist_ok=True)
    for name, url, expected in ASSETS:
        target = DOWNLOADS / name
        if not target.exists():
            partial = target.with_suffix(target.suffix + '.part')
            subprocess.run(['curl', '--fail', '--location', '--connect-timeout', '15',
                            '--max-time', '900', url, '--output', str(partial)], check=True)
            if digest(partial) != expected:
                raise ValueError('Checksum mismatch: ' + str(partial))
            partial.rename(target)
        if digest(target) != expected:
            raise ValueError('Checksum mismatch: ' + str(target))
        print('Verified', name, expected, flush=True)
        if name.endswith('.tar.bz2'):
            if not (BASE / 'mbedtls-3.6.8/include/mbedtls/ssl.h').is_file():
                with tarfile.open(target) as archive:
                    archive.extractall(BASE, filter='data')
        elif name.endswith('.tar.xz'):
            if not (BASE / 'linux/iphone/bin/clang').is_file():
                with tarfile.open(target) as archive:
                    archive.extractall(BASE, filter='data')
        elif name.endswith('.zip'):
            if not (BASE / 'iPhoneOS6.1.sdk/usr/include/objc/objc.h').is_file():
                with zipfile.ZipFile(target) as archive:
                    for entry in archive.infolist():
                        path = PurePosixPath(entry.filename)
                        if (path.is_absolute() or '..' in path.parts or not path.parts or
                                path.parts[0] != 'iPhoneOS6.1.sdk' or '\\' in entry.filename or
                                (entry.external_attr >> 16) & 0o170000 == 0o120000):
                            raise ValueError('Unsafe SDK archive path: ' + entry.filename)
                    archive.extractall(BASE)
    print('Local compiler:', BASE / 'linux/iphone/bin/clang')
    print('Local SDK:', BASE / 'iPhoneOS6.1.sdk')


if __name__ == '__main__':
    main()
