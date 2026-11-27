#!/usr/bin/env python3
"""Read-only IPA inventory. Does not execute code or establish data flow."""
import argparse
import hashlib
import json
import plistlib
from pathlib import Path, PurePosixPath
import re
import struct
import sys
import zipfile

MAX_MEMBER = 256 * 1024 * 1024
MAX_TOTAL = 1024 * 1024 * 1024


class AuditError(ValueError):
    pass


def region(data, offset, size):
    if offset < 0 or size < 0 or offset > len(data) or size > len(data) - offset:
        raise AuditError('Mach-O range outside file')
    return data[offset:offset + size]


def unpack(data, offset, fmt):
    return struct.unpack(fmt, region(data, offset, struct.calcsize(fmt)))


def cstring(data):
    return data.split(b'\0', 1)[0].decode('utf-8', 'replace')


def strings(data):
    return sorted(set(s.decode('utf-8', 'replace') for s in data.split(b'\0') if len(s) >= 3))


def thin(data):
    magics = {b'\xce\xfa\xed\xfe': ('<', False), b'\xcf\xfa\xed\xfe': ('<', True),
              b'\xfe\xed\xfa\xce': ('>', False), b'\xfe\xed\xfa\xcf': ('>', True)}
    if bytes(data[:4]) not in magics:
        raise AuditError('Not a supported Mach-O slice')
    endian, wide = magics[bytes(data[:4])]
    header_size = 32 if wide else 28
    region(data, 0, header_size)
    cpu, subtype, filetype, ncmds, sizeofcmds, flags = unpack(data, 4, endian + '6I')
    commands_end = header_size + sizeofcmds
    region(data, header_size, sizeofcmds)
    if ncmds > sizeofcmds // 8:
        raise AuditError('Invalid Mach-O command count')
    arch = {7: 'i386', 0x1000007: 'x86_64', 12: 'arm', 0x100000c: 'arm64'}.get(cpu, 'unknown')
    if cpu == 12:
        arch = {6: 'armv6', 9: 'armv7', 11: 'armv7s'}.get(subtype & 0xffffff, 'arm')
    report = dict(architecture=arch, cpu_type=cpu, cpu_subtype=subtype, bits=64 if wide else 32,
                  file_type=filetype, flags=flags, encryption=[], dylibs=[], sections=[])
    cursor = header_size
    for _ in range(ncmds):
        cmd, size = unpack(data, cursor, endian + '2I')
        if size < 8 or cursor + size > commands_end:
            raise AuditError('Invalid Mach-O command size')
        command = region(data, cursor, size)
        if cmd in (0x21, 0x2c):
            region(command, 0, 24 if cmd == 0x2c else 20)
            cryptoff, cryptsize, cryptid = unpack(command, 8, endian + '3I')
            region(data, cryptoff, cryptsize)
            report['encryption'].append(dict(offset=cryptoff, size=cryptsize, cryptid=cryptid))
        if cmd in (0xc, 0xd, 0x18, 0x1f, 0x20, 0x23, 0x80000018, 0x8000001f, 0x80000023):
            region(command, 0, 24)
            name_offset, = unpack(command, 8, endian + 'I')
            if name_offset < 24 or name_offset >= size or b'\0' not in command[name_offset:]:
                raise AuditError('Invalid dylib name offset')
            report['dylibs'].append(cstring(command[name_offset:]))
        if cmd in (1, 0x19):
            segwide = cmd == 0x19
            base, section_size = (72, 80) if segwide else (56, 68)
            region(command, 0, base)
            count, = unpack(command, 64 if segwide else 48, endian + 'I')
            region(command, base, count * section_size)
            for index in range(count):
                section = region(command, base + index * section_size, section_size)
                name, segment = cstring(section[:16]), cstring(section[16:32])
                address, length = unpack(section, 32, endian + ('2Q' if segwide else '2I'))
                offset, = unpack(section, 48 if segwide else 40, endian + 'I')
                section_flags, = unpack(section, 64 if segwide else 56, endian + 'I')
                zerofill = section_flags & 0xff in (1, 0xc, 0x12)
                entry = dict(name=name, segment=segment, address=address, size=length, offset=offset)
                if not zerofill:
                    content = region(data, offset, length)
                    if name in ('__cstring', '__objc_methname', '__objc_classname', '__objc_methtype'):
                        entry['strings'] = strings(content)
                report['sections'].append(entry)
        cursor += size
    if cursor != commands_end:
        raise AuditError('Mach-O command sizes do not match header')
    report['encrypted'] = any(item['cryptid'] != 0 for item in report['encryption'])
    report['urls'] = sorted(set(m.decode('ascii', 'replace') for m in
                                re.findall(rb'https?://[^\x00\s"<>]+', data)))
    report['sha256'] = hashlib.sha256(data).hexdigest()
    return report


def macho(data):
    fat_magics = {b'\xca\xfe\xba\xbe': ('>', False), b'\xbe\xba\xfe\xca': ('<', False),
                  b'\xca\xfe\xba\xbf': ('>', True), b'\xbf\xba\xfe\xca': ('<', True)}
    if bytes(data[:4]) not in fat_magics:
        return [thin(data)]
    endian, wide = fat_magics[bytes(data[:4])]
    count, = unpack(data, 4, endian + 'I')
    entry_size = 32 if wide else 20
    if count > 128:
        raise AuditError('Too many universal Mach-O slices')
    table_end = 8 + count * entry_size
    region(data, 8, count * entry_size)
    result, spans = [], []
    for index in range(count):
        cpu, subtype, offset, size, align = unpack(data, 8 + index * entry_size,
                                                   endian + ('2I2QI' if wide else '5I'))
        if offset < table_end or not size or align > 63 or offset % (1 << align):
            raise AuditError('Invalid universal slice range/alignment')
        if any(offset < end and offset + size > start for start, end in spans):
            raise AuditError('Overlapping universal slices')
        spans.append((offset, offset + size))
        item = thin(region(data, offset, size))
        if item['cpu_type'] != cpu or item['cpu_subtype'] != subtype:
            raise AuditError('Universal architecture does not match slice')
        item['fat_offset'] = offset
        result.append(item)
    if not result:
        raise AuditError('Universal Mach-O has no slices')
    return result


def audit(path):
    path = Path(path)
    if path.stat().st_size > MAX_TOTAL:
        raise AuditError('IPA exceeds size limit')
    digest = hashlib.sha256()
    with path.open('rb') as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b''):
            digest.update(block)
    with zipfile.ZipFile(path) as archive:
        infos = archive.infolist()
        names = [info.filename for info in infos]
        if len(infos) > 50000 or len(set(names)) != len(names):
            raise AuditError('Too many or duplicate ZIP entries')
        if sum(info.file_size for info in infos) > MAX_TOTAL:
            raise AuditError('Expanded IPA exceeds size limit')
        for info in infos:
            name = info.filename
            if (not name or '\\' in name or name.startswith('/') or
                    '..' in name.split('/') or info.file_size > MAX_MEMBER):
                raise AuditError('Unsafe ZIP path or oversized member')
            if (info.external_attr >> 16) & 0o170000 == 0o120000:
                raise AuditError('Symbolic links are not accepted')
        candidates = [name for name in names if re.fullmatch(r'Payload/[^/]+\.app/Info\.plist', name)]
        if len(candidates) != 1:
            raise AuditError('Expected exactly one top-level application')
        info_path = candidates[0]
        info_entry = archive.getinfo(info_path)
        if info_entry.file_size > 1024 * 1024:
            raise AuditError('Info.plist exceeds size limit')
        info = plistlib.loads(archive.read(info_path))
        if not isinstance(info, dict):
            raise AuditError('Info.plist is not a dictionary')
        executable = info.get('CFBundleExecutable')
        if (not isinstance(executable, str) or not executable or executable in ('.', '..') or
                '/' in executable or '\\' in executable):
            raise AuditError('Invalid CFBundleExecutable')
        executable_path = str(PurePosixPath(info_path).parent / executable)
        binary = archive.read(executable_path)
    selected = ('CFBundleIdentifier', 'CFBundleExecutable', 'CFBundleDisplayName', 'CFBundleVersion',
                'CFBundleShortVersionString', 'MinimumOSVersion', 'UIRequiredDeviceCapabilities',
                'UIBackgroundModes', 'CFBundleURLTypes')
    # Plist XML string retains original types without making non-JSON values executable.
    metadata = {key: info[key] for key in selected if key in info}
    return dict(ipa=str(path), ipa_sha256=digest.hexdigest(), executable=executable_path,
                executable_sha256=hashlib.sha256(binary).hexdigest(), metadata=metadata,
                slices=macho(binary), limitations=[
                    'Static inventory only; no execution, full disassembly or Objective-C data-flow analysis.',
                    'URL/string presence alone does not establish a request or malicious behavior.',
                    'Encrypted sections are not suitable for code analysis without a decrypted binary.'])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('ipa', type=Path)
    parser.add_argument('--output', type=Path, required=True)
    args = parser.parse_args()
    try:
        if args.output.resolve() == args.ipa.resolve():
            raise AuditError('Output must not overwrite the input IPA')
        report = audit(args.ipa)
        encoded = json.dumps(report, ensure_ascii=False, indent=2, default=str) + '\n'
        args.output.parent.mkdir(parents=True, exist_ok=True)
        args.output.write_text(encoded, encoding='utf-8')
        print('IPA SHA256:', report['ipa_sha256'])
        for item in report['slices']:
            print(item['architecture'], 'encrypted=' + str(item['encrypted']),
                  'URLs=' + str(len(item['urls'])))
        print('Inventory written to', args.output)
        print('No code executed; full disassembly and data-flow analysis remain separate steps.')
    except (OSError, ValueError, KeyError, zipfile.BadZipFile, RuntimeError, struct.error) as exc:
        print('Audit failed:', exc, file=sys.stderr)
        return 1
    return 0


if __name__ == '__main__':
    sys.exit(main())
