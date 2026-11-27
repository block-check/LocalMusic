import importlib.util
import plistlib
from pathlib import Path
import struct
import tempfile
import unittest
import zipfile

SPEC = importlib.util.spec_from_file_location('audit_ipa', Path(__file__).parents[1] / 'tools/audit_ipa.py')
audit_ipa = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(audit_ipa)


def thin(cryptid=0):
    payload = b'https://example.invalid/v1/search\0onlineSearchForText:type:error:\0'
    header_size, segment_size, encryption_size = 28, 56 + 68, 20
    data_offset = header_size + segment_size + encryption_size
    header = struct.pack('<7I', 0xfeedface, 12, 9, 2, 2, segment_size + encryption_size, 0)
    segment = struct.pack('<2I16s8I', 1, segment_size, b'__TEXT', 0x1000,
                          0x1000, 0, data_offset + len(payload), 7, 5, 1, 0)
    section = struct.pack('<16s16s9I', b'__cstring', b'__TEXT', 0x1000 + data_offset,
                          len(payload), data_offset, 0, 0, 0, 2, 0, 0)
    encryption = struct.pack('<5I', 0x21, encryption_size, data_offset, len(payload), cryptid)
    return header + segment + section + encryption + payload


class InventoryTests(unittest.TestCase):
    def test_armv7_strings_and_encryption(self):
        item = audit_ipa.macho(thin(1))[0]
        self.assertEqual(item['architecture'], 'armv7')
        self.assertTrue(item['encrypted'])
        self.assertEqual(item['urls'], ['https://example.invalid/v1/search'])
        self.assertIn('onlineSearchForText:type:error:', item['sections'][0]['strings'])
        self.assertFalse(audit_ipa.macho(thin())[0]['encrypted'])

    def test_64bit_header_and_encryption(self):
        header = struct.pack('<8I', 0xfeedfacf, 0x100000c, 0, 2, 1, 24, 0, 0)
        binary = header + struct.pack('<6I', 0x2c, 24, 56, 0, 0, 0)
        item = audit_ipa.macho(binary)[0]
        self.assertEqual(item['architecture'], 'arm64')
        self.assertEqual(item['bits'], 64)
        self.assertFalse(item['encrypted'])

    def test_fat_slice(self):
        binary = thin()
        fat = struct.pack('>7I', 0xcafebabe, 1, 12, 9, 32, len(binary), 2) + b'\0' * 4 + binary
        self.assertEqual(audit_ipa.macho(fat)[0]['fat_offset'], 32)

    def test_reject_malformed_ranges(self):
        with self.assertRaises(audit_ipa.AuditError):
            audit_ipa.macho(thin()[:-1])
        malformed = bytearray(thin())
        struct.pack_into('<I', malformed, 28 + 4, 0xffffffff)
        with self.assertRaises(audit_ipa.AuditError):
            audit_ipa.macho(malformed)

    def ipa(self, root, extra=None, executable='Player'):
        path = Path(root) / 'test.ipa'
        with zipfile.ZipFile(path, 'w') as archive:
            archive.writestr('Payload/Player.app/Info.plist', plistlib.dumps({
                'CFBundleExecutable': executable, 'MinimumOSVersion': '6.0'}))
            archive.writestr('Payload/Player.app/Player', thin())
            if extra:
                archive.writestr(extra, b'not extracted')
        return path

    def test_ipa_inventory_and_no_extraction(self):
        with tempfile.TemporaryDirectory() as root:
            path = self.ipa(root)
            report = audit_ipa.audit(path)
            self.assertEqual(report['metadata']['MinimumOSVersion'], '6.0')
            self.assertEqual(len(report['ipa_sha256']), 64)
            self.assertEqual(list(Path(root).iterdir()), [path])

    def test_reject_zip_traversal_and_plist_traversal(self):
        for extra, executable in [('../escape', 'Player'), (None, '../Player')]:
            with tempfile.TemporaryDirectory() as root:
                with self.assertRaises(audit_ipa.AuditError):
                    audit_ipa.audit(self.ipa(root, extra, executable))


if __name__ == '__main__':
    unittest.main()
