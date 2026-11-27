import hashlib
from pathlib import Path
import struct
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'tools'))
from verify_build import verify_code_directory


class CodeDirectoryTests(unittest.TestCase):
    def fixture(self):
        binary = b'first code page' * 400
        pages = [binary[i:i + 4096] for i in range(0, len(binary), 4096)]
        prefix = struct.pack('>9I4B', 0xfade0c02, 45 + 32 * len(pages), 0x20000, 0, 45, 40,
                             0, len(pages), len(binary), 32, 2, 0, 12)
        return binary, prefix + b'test\0' + b''.join(hashlib.sha256(p).digest() for p in pages)

    def test_valid_page_hashes(self):
        binary, directory = self.fixture()
        self.assertEqual(verify_code_directory(binary, directory), 'sha256:2 pages')

    def test_changed_executable_rejected(self):
        binary, directory = self.fixture()
        with self.assertRaisesRegex(ValueError, 'hash mismatch'):
            verify_code_directory(b'X' + binary[1:], directory)

    def test_malformed_page_size_or_hash_table_rejected(self):
        binary, directory = self.fixture()
        for offset, value in [(36, 20), (39, 31), (20, 255)]:
            changed = bytearray(directory); changed[offset] = value
            with self.assertRaises(ValueError):
                verify_code_directory(binary, changed)


if __name__ == '__main__':
    unittest.main()
