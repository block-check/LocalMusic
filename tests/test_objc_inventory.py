import importlib.util
from pathlib import Path
import struct
import sys
import unittest

TOOLS = Path(__file__).resolve().parents[1] / 'tools'
sys.path.insert(0, str(TOOLS))
from objc_inventory import Image
from audit_ipa import AuditError


def fixture():
    data = bytearray(0x600)
    # One file-backed section with synthetic class, metaclass and two methods.
    struct.pack_into('<7I', data, 0, 0xfeedface, 12, 9, 2, 1, 124, 0)
    struct.pack_into('<II16sIIIIIIII', data, 28, 1, 124, b'__DATA',
                     0x1000, 0x600, 0, 0x600, 7, 3, 1, 0)
    struct.pack_into('<16s16s9I', data, 84, b'__objc_classlist', b'__DATA',
                     0x1100, 0x500, 0x100, 2, 0, 0, 0, 0, 0)
    # Only classlist must be 4 bytes; other metadata is file backed in same
    # section for address translation. Override inventory range in test.
    struct.pack_into('<I', data, 0x100, 0x1120)
    struct.pack_into('<5I', data, 0x120, 0x1140, 0, 0, 0, 0x1160)
    struct.pack_into('<5I', data, 0x140, 0, 0, 0, 0, 0x1190)
    struct.pack_into('<10I', data, 0x160, 0, 0, 0, 0, 0x1200, 0x1220, 0, 0, 0, 0)
    struct.pack_into('<10I', data, 0x190, 0, 0, 0, 0, 0x1200, 0x1240, 0, 0, 0, 0)
    data[0x200:0x208] = b'Example\0'
    data[0x210:0x216] = b'token\0'
    data[0x218:0x21c] = b'@@:\0'
    struct.pack_into('<5I', data, 0x220, 12, 1, 0x1210, 0x1218, 0x1501)
    struct.pack_into('<5I', data, 0x240, 12, 1, 0x1210, 0x1218, 0x1510)
    return bytes(data)


class MetadataTests(unittest.TestCase):
    def image(self):
        image = Image(fixture())
        # Keep metadata mapping while presenting a single classlist pointer.
        section = image.sections[0]
        image.section = lambda name: dict(section, size=4) if name == '__objc_classlist' else None
        return image

    def test_instance_and_metaclass_methods(self):
        report = self.image().inventory()
        self.assertEqual(report['class_count'], 1)
        methods = report['classes'][0]['methods']
        self.assertEqual([(m['kind'], m['selector'], m['mode'], m['address']) for m in methods],
                         [('-', 'token', 'thumb', 0x1500), ('+', 'token', 'arm', 0x1510)])

    def test_out_of_range_pointer(self):
        with self.assertRaises(AuditError):
            self.image().word(0xfffffffc)

    def test_invalid_stride(self):
        data = bytearray(fixture())
        struct.pack_into('<I', data, 0x220, 4)
        image = Image(bytes(data))
        with self.assertRaises(AuditError):
            image.methods(0x1220, '-')

    def test_unsupported_binary(self):
        with self.assertRaises(AuditError):
            Image(b'not a Mach-O')


if __name__ == '__main__':
    unittest.main()
