#!/usr/bin/env python3
"""Check package metadata and ldid CodeDirectory page hashes, not device trust."""
import argparse
import hashlib
from pathlib import Path
import plistlib
import struct
import zipfile
from audit_ipa import macho, region, unpack
from import_legacy_assets import png_dimensions


def verify_code_directory(binary, directory):
    magic, length, version, flags, hash_offset, identifier, special, slots, limit = unpack(directory, 0, '>9I')
    if magic != 0xfade0c02 or length != len(directory):
        raise ValueError('Invalid CodeDirectory')
    hash_size, hash_type, platform, page_power = unpack(directory, 36, '>4B')
    algorithms = {1: ('sha1', 20), 2: ('sha256', 32), 3: ('sha256', 20), 4: ('sha384', 48)}
    if hash_type not in algorithms or page_power > 20 or page_power < 1:
        raise ValueError('Unsupported CodeDirectory hash/page size')
    algorithm, expected_size = algorithms[hash_type]
    if hash_size != expected_size or limit > len(binary):
        raise ValueError('Invalid CodeDirectory code limit/hash size')
    page_size = 1 << page_power
    if slots != (limit + page_size - 1) // page_size:
        raise ValueError('Invalid CodeDirectory page count')
    region(directory, hash_offset - special * hash_size, (special + slots) * hash_size)
    if identifier >= len(directory) or b'\0' not in directory[identifier:]:
        raise ValueError('Invalid CodeDirectory identifier')
    for index in range(slots):
        page = region(binary, index * page_size, min(page_size, limit - index * page_size))
        actual = hashlib.new(algorithm, page).digest()[:hash_size]
        expected = region(directory, hash_offset + index * hash_size, hash_size)
        if actual != expected:
            raise ValueError('CodeDirectory page hash mismatch at page %d' % index)
    return '%s:%d pages' % (algorithm, slots)


def verify_signature(binary):
    if binary[:4] != b'\xce\xfa\xed\xfe':
        raise ValueError('Expected thin little-endian 32-bit Mach-O')
    count, = unpack(binary, 16, '<I')
    cursor = 28
    signatures = []
    minimum = None
    for _ in range(count):
        command, size = unpack(binary, cursor, '<2I')
        if size < 8:
            raise ValueError('Invalid load command')
        region(binary, cursor, size)
        if command == 0x25:
            minimum, sdk = unpack(binary, cursor + 8, '<2I')
        if command == 0x1d:
            offset, length = unpack(binary, cursor + 8, '<2I')
            blob = region(binary, offset, length)
            magic, blob_length, entries = unpack(blob, 0, '>3I')
            if magic != 0xfade0cc0 or blob_length > len(blob) or entries > 64:
                raise ValueError('Invalid signature superblob')
            for index in range(entries):
                kind, start = unpack(blob, 12 + 8 * index, '>2I')
                slot_magic, slot_length = unpack(blob, start, '>2I')
                if slot_magic == 0xfade0c02:
                    signatures.append(verify_code_directory(binary, region(blob, start, slot_length)))
        cursor += size
    if minimum is None or minimum > 0x060106:
        raise ValueError('Mach-O minimum OS is newer than iOS 6.1.6 or missing')
    if not signatures:
        raise ValueError('No verified CodeDirectory')
    return signatures


def verify_package(path):
    with zipfile.ZipFile(path) as archive:
        base = 'Payload/LocalMusic.app/'
        info = plistlib.loads(archive.read(base + 'Info.plist'))
        if info.get('CFBundleExecutable') != 'LocalMusic' or info.get('CFBundleIdentifier') != 'org.localmusic.legacy':
            raise ValueError('Unexpected application identity')
        if info.get('MinimumOSVersion') != '6.0':
            raise ValueError('Unexpected deployment target')
        binary = archive.read(base + 'LocalMusic')
        slices = macho(binary)
        if len(slices) != 1 or slices[0]['architecture'] != 'armv7' or slices[0]['encrypted']:
            raise ValueError('Expected unencrypted ARMv7 application')
        mode = archive.getinfo(base + 'LocalMusic').external_attr >> 16
        if not mode & 0o111:
            raise ValueError('Executable permission missing')
        if b'-----BEGIN CERTIFICATE-----' not in archive.read(base + 'cacert.pem'):
            raise ValueError('Missing CA certificates')
        for name, size in [('Icon.png', 57), ('Icon@2x.png', 114)]:
            icon = archive.read(base + name)
            if png_dimensions(icon) != (size, size):
                raise ValueError('Invalid application icon')
        for name in ['player_play.png', 'player_pause.png', 'player_prev.png', 'player_next.png', 'cover_placeholder.png']:
            png_dimensions(archive.read(base + 'Assets/' + name))
        for name in ['mbedtls-LICENSE', 'mbedtls-NOTICE.txt', 'CA_README.md', 'MPL-2.0.txt']:
            archive.getinfo(base + 'Licenses/' + name)
        print('Verified ARMv7 iOS6 package; page hashes:', ', '.join(verify_signature(binary)))
        print('No installation, Apple trust, Keychain or playback claim is made by this check.')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('ipa', type=Path)
    verify_package(parser.parse_args().ipa)
