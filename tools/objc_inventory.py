#!/usr/bin/env python3
"""Inventory 32-bit Objective-C 2 Mach-O metadata, without running the binary.

This reader targets little-endian ARMv7 thin executables. It follows file-backed
virtual addresses, reports instance and class methods, and records symbolic
references useful for manual instruction analysis. It is not a decompiler.
"""
import argparse
import ctypes
import json
from pathlib import Path
import re
import struct
import sys

from audit_ipa import AuditError, thin
from disassemble import Decoder


class Image:
    def __init__(self, data):
        if data[:4] != b'\xce\xfa\xed\xfe':
            raise AuditError('Expected a thin little-endian 32-bit Mach-O')
        self.data = data
        self.report = thin(data)
        self.sections = self.report['sections']
        self.class_names = {}
        self.refs = {}
        self.symbols = self.read_symbols()

    def offset(self, address, size=1):
        for section in self.sections:
            if section['name'] in ('__bss', '__common'):
                continue
            delta = address - section['address']
            if delta >= 0 and delta + size <= section['size']:
                return section['offset'] + delta
        raise AuditError('Virtual address is not file-backed: 0x%x' % address)

    def word(self, address):
        return struct.unpack_from('<I', self.data, self.offset(address, 4))[0]

    def string(self, address):
        start = self.offset(address)
        end = self.data.find(b'\0', start, start + 65536)
        if end < 0:
            raise AuditError('Unterminated metadata string')
        return self.data[start:end].decode('utf-8', 'replace')

    def section(self, name):
        return next((s for s in self.sections if s['name'] == name), None)

    def read_symbols(self):
        ncmds, = struct.unpack_from('<I', self.data, 16)
        cursor = 28
        symtab = None
        for _ in range(ncmds):
            cmd, size = struct.unpack_from('<II', self.data, cursor)
            if cmd == 2:
                symtab = struct.unpack_from('<IIII', self.data, cursor + 8)
            cursor += size
        if symtab is None:
            return []
        off, count, stroff, strlen = symtab
        if off + count * 12 > len(self.data) or stroff + strlen > len(self.data):
            raise AuditError('Symbol table out of bounds')
        strings = self.data[stroff:stroff + strlen]
        result = []
        for index in range(count):
            strx, typ, sect, desc, value = struct.unpack_from('<IBBHI', self.data, off + index * 12)
            if strx >= len(strings):
                raise AuditError('Symbol string index out of bounds')
            end = strings.find(b'\0', strx)
            if end < 0:
                raise AuditError('Unterminated symbol string')
            name = strings[strx:end].decode('utf-8', 'replace')
            result.append(dict(name=name, type=typ, section=sect, description=desc,
                               address=value, thumb=bool(desc & 8)))
        return result

    def methods(self, pointer, kind):
        if not pointer:
            return []
        stride = self.word(pointer) & 0xffff
        count = self.word(pointer + 4)
        if stride < 12 or count > 100000:
            raise AuditError('Unsupported method list')
        self.offset(pointer + 8, count * stride)
        result = []
        for n in range(count):
            entry = pointer + 8 + n * stride
            imp = self.word(entry + 8)
            result.append(dict(kind=kind, selector=self.string(self.word(entry)),
                               types=self.string(self.word(entry + 4)), imp=imp,
                               address=imp & ~1, mode='thumb' if imp & 1 else 'arm'))
        return result

    def inventory(self):
        section = self.section('__objc_classlist')
        classes = []
        if section:
            for slot in range(section['address'], section['address'] + section['size'], 4):
                address = self.word(slot)
                ro = self.word(address + 16) & ~3
                name = self.string(self.word(ro + 16))
                self.class_names[address] = name
                meta = self.word(address)
                metaro = self.word(meta + 16) & ~3
                methods = self.methods(self.word(ro + 20), '-')
                methods += self.methods(self.word(metaro + 20), '+')
                classes.append(dict(name=name, address=address, superclass=self.word(address + 4),
                                    methods=methods))
        for name in ('__objc_selrefs', '__objc_classrefs', '__objc_superrefs'):
            section = self.section(name)
            if section:
                for slot in range(section['address'], section['address'] + section['size'], 4):
                    target = self.word(slot)
                    if name == '__objc_selrefs':
                        self.refs[slot] = 'SEL ' + self.string(target)
                    elif target in self.class_names:
                        self.refs[slot] = 'CLASS ' + self.class_names[target]
        section = self.section('__cfstring')
        if section:
            for slot in range(section['address'], section['address'] + section['size'], 16):
                flags, target, length = self.word(slot + 4), self.word(slot + 8), self.word(slot + 12)
                if flags & 0x10:  # standard immutable UTF-16 CFString flags (0x7d0)
                    # Normal narrow strings use 0x7c8; wide strings use 0x7d0.
                    raw = self.data[self.offset(target, length * 2):][:length * 2]
                    text = raw.decode('utf-16le', 'replace')
                else:
                    raw = self.data[self.offset(target, length):][:length]
                    text = raw.decode('utf-8', 'replace')
                self.refs[slot] = 'CFSTR ' + repr(text)
        return dict(classes=classes, class_count=len(classes),
                    method_count=sum(len(c['methods']) for c in classes),
                    symbols=self.symbols,
                    references={hex(k): v for k, v in self.refs.items()},
                    limitations=['32-bit little-endian Objective-C 2 metadata only.',
                                 'Method addresses do not establish data flow or request behavior.'])

    def describe(self, address):
        if address in self.refs:
            return self.refs[address]
        if address in self.class_names:
            return 'CLASS ' + self.class_names[address]
        for section in self.sections:
            if section['name'] in ('__cstring', '__objc_methname', '__objc_classname'):
                if section['address'] <= address < section['address'] + section['size']:
                    return repr(self.string(address))
        return None


def disassemble(image, mode, address, size, annotated=True):
    """Linear decoding with local constant hints; not path-sensitive data flow."""
    decoder = Decoder(mode)
    # Cortex-A8 is the iPhone 3GS CPU and enables decoding NEON/VFP instructions.
    create = decoder.lib.LLVMCreateDisasmCPUFeatures
    create.argtypes = [ctypes.c_char_p, ctypes.c_char_p, ctypes.c_char_p, ctypes.c_void_p,
                       ctypes.c_int, ctypes.c_void_p, ctypes.c_void_p]
    create.restype = ctypes.c_void_p
    context = create(b'thumbv7-apple-ios6.0' if mode == 'thumb' else b'armv7-apple-ios6.0',
                     b'cortex-a8', b'+neon,+vfp3', None, 0, None, None)
    if context:
        decoder.close()
        decoder.context = context
    start = image.offset(address, size)
    constants = {}
    try:
        for pc, raw, instruction in decoder.decode(image.data[start:start + size], address):
            notes = []
            # This deliberately only tracks immediate construction and pointer
            # dereferences. Control-flow merges and return values remain unknown.
            match = re.fullmatch(r'movw (r\d+), #(\d+)', instruction)
            if match:
                constants[match[1]] = int(match[2])
            match = re.fullmatch(r'movt (r\d+), #(\d+)', instruction)
            if match and match[1] in constants:
                constants[match[1]] = (constants[match[1]] & 0xffff) | (int(match[2]) << 16)
            match = re.fullmatch(r'add (r\d+), pc', instruction)
            if match and match[1] in constants:
                constants[match[1]] = (constants[match[1]] + pc + (4 if mode == 'thumb' else 8)) & 0xffffffff
                description = image.describe(constants[match[1]])
                if description:
                    notes.append('%s = 0x%x %s' % (match[1], constants[match[1]], description))
            match = re.fullmatch(r'ldr(?:\.w)? (r\d+), \[(r\d+)(?:, #(\d+))?\]', instruction)
            if match:
                if match[2] in constants:
                    pointer = constants[match[2]] + int(match[3] or 0)
                    try:
                        constants[match[1]] = image.word(pointer)
                        description = image.describe(pointer) or image.describe(constants[match[1]])
                        if description:
                            notes.append('%s <- %s' % (match[1], description))
                    except AuditError:
                        constants.pop(match[1], None)
                else:
                    constants.pop(match[1], None)
            match = re.fullmatch(r'mov(?:\.w)? (r\d+), (r\d+)', instruction)
            if match:
                if match[2] in constants:
                    constants[match[1]] = constants[match[2]]
                else:
                    constants.pop(match[1], None)
            if instruction.startswith(('bl ', 'blx ')):
                selector_address = constants.get('r1', -1)
                selectors = image.section('__objc_methname')
                if selectors and selectors['address'] <= selector_address < selectors['address'] + selectors['size']:
                    notes.append('call hint r1=' + repr(image.string(selector_address)))
                for register in ('r0', 'r1', 'r2', 'r3', 'r12'):
                    constants.pop(register, None)
            suffix = ' ; ' + ' | '.join(notes) if notes and annotated else ''
            yield '%08x  %-11s  %s%s' % (pc, raw.hex(' '), instruction, suffix)
    finally:
        decoder.close()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('binary', type=Path)
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--disassembly', type=Path)
    parser.add_argument('--class-name', action='append', default=[])
    parser.add_argument('--all-text', type=Path, help='write full linear __text decoding in both modes to this directory')
    args = parser.parse_args()
    try:
        for destination in (args.output, args.disassembly):
            if destination and destination.resolve() == args.binary.resolve():
                raise AuditError('Output must not overwrite the input executable')
        image = Image(args.binary.read_bytes())
        inventory = image.inventory()
        args.output.parent.mkdir(parents=True, exist_ok=True)
        args.output.write_text(json.dumps(inventory, ensure_ascii=False, indent=2) + '\n')
        if args.all_text:
            text = image.section('__text')
            if not text:
                raise AuditError('No __text section')
            args.all_text.mkdir(parents=True, exist_ok=True)
            for mode in ('arm', 'thumb'):
                with (args.all_text / ('text-' + mode + '.txt')).open('w') as output:
                    output.write('; Full linear __text decoding in %s mode.\n'
                                 '; Actual code can switch modes or contain literal data. This is not recovered control flow.\n' % mode)
                    for line in disassemble(image, mode, text['address'], text['size'], annotated=False):
                        output.write(line + '\n')
        if args.disassembly:
            methods = [(c['name'], m) for c in inventory['classes'] for m in c['methods']]
            starts = sorted(set(m['address'] for _, m in methods))
            text = image.section('__text')
            end = text['address'] + text['size']
            args.disassembly.parent.mkdir(parents=True, exist_ok=True)
            with args.disassembly.open('w') as output:
                output.write('; Linear method ranges stop at the next known Objective-C IMP.\n'
                             '; They can contain C functions or literal pools. Constant hints are not data-flow proof.\n')
                for name, method in methods:
                    if args.class_name and name not in args.class_name:
                        continue
                    address = method['address']
                    stop = next((a for a in starts if a > address), end)
                    output.write('\n%s[%s %s] @0x%x (%s)\n' %
                                 (method['kind'], name, method['selector'], address, method['mode']))
                    output.write('\n'.join(disassemble(image, method['mode'], address, stop - address)) + '\n')
        print('%d classes, %d methods' % (inventory['class_count'], inventory['method_count']))
    except (OSError, ValueError, struct.error, RuntimeError) as error:
        print('Inventory failed:', error, file=sys.stderr)
        return 1
    return 0


if __name__ == '__main__':
    sys.exit(main())
