import contextlib
import io
from pathlib import Path
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "tools"))
import disassemble


class RangeTests(unittest.TestCase):
    def test_bounds_and_offset(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "raw"
            path.write_bytes(b"01234567")
            self.assertEqual(disassemble.read_range(path, 2, 3), b"234")
            for offset, size in [(-1, 2), (0, -1), (0, 0), (7, 2), (9, 1)]:
                with self.subTest(offset=offset, size=size), self.assertRaises(ValueError):
                    disassemble.read_range(path, offset, size)

    def test_cli_rejects_out_of_bounds_without_decoder(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "raw"
            path.write_bytes(b"1234")
            stderr = io.StringIO()
            with contextlib.redirect_stderr(stderr):
                status = disassemble.main([str(path), "--mode", "arm", "--size", "5"])
            self.assertEqual(status, 1)
            self.assertIn("bounds", stderr.getvalue())


class DecoderTests(unittest.TestCase):
    def decoder(self, mode):
        try:
            decoder = disassemble.Decoder(mode)
        except RuntimeError as error:
            self.skipTest(str(error))
        self.addCleanup(decoder.close)
        return decoder

    def test_arm_bx_lr(self):
        rows = list(self.decoder("arm").decode(bytes.fromhex("1eff2fe1"), 0x1000))
        self.assertEqual(rows, [(0x1000, bytes.fromhex("1eff2fe1"), "bx lr")])

    def test_thumb_bx_lr(self):
        rows = list(self.decoder("thumb").decode(bytes.fromhex("7047"), 0x1002))
        self.assertEqual(rows, [(0x1002, bytes.fromhex("7047"), "bx lr")])

    def test_incomplete_instruction_remains_visible_and_advances(self):
        rows = list(self.decoder("arm").decode(bytes.fromhex("1eff2fe1aa")))
        self.assertEqual(len(rows), 2)
        self.assertEqual(rows[1], (4, b"\xaa", ".byte 0xaa ; undecoded"))
        self.assertEqual(b"".join(row[1] for row in rows), bytes.fromhex("1eff2fe1aa"))

    def test_address_bounds_and_alignment(self):
        decoder = self.decoder("arm")
        for address in [-1, 1, 0x100000000, 0xFFFFFFFC]:
            with self.subTest(address=address), self.assertRaises(ValueError):
                list(decoder.decode(b"12345678", address))

    def test_cli_addresses_and_offset(self):
        self.decoder("thumb")  # Skip consistently when LLVM is unavailable.
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "raw"
            path.write_bytes(bytes.fromhex("00007047ffff"))
            stdout = io.StringIO()
            with contextlib.redirect_stdout(stdout):
                status = disassemble.main([str(path), "--offset", "2", "--size", "2",
                                           "--address", "0x1000", "--mode", "thumb"])
            self.assertEqual(status, 0)
            self.assertIn("00001000", stdout.getvalue())
            self.assertIn("70 47", stdout.getvalue())
            self.assertIn("bx lr", stdout.getvalue())


if __name__ == "__main__":
    unittest.main()
