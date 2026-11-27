import hashlib
import importlib.util
from pathlib import Path
import struct
import tempfile
import unittest
import warnings
import zipfile
import zlib

SPEC = importlib.util.spec_from_file_location('asset_import', Path(__file__).resolve().parents[1] / 'tools/import_legacy_assets.py')
assets = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(assets)


def png(raw, width=1, height=1, optimized=True, color=6, depth=8, interlace=0):
    compressor = zlib.compressobj(wbits=-15 if optimized else zlib.MAX_WBITS)
    compressed = compressor.compress(raw) + compressor.flush()
    header = struct.pack('>IIBBBBB', width, height, depth, color, 0, 0, interlace)
    return (assets.SIGNATURE + (assets.chunk(b'CgBI', b'\x40\x00\x00\x00') if optimized else b'') +
            assets.chunk(b'IHDR', header) + assets.chunk(b'IDAT', compressed) + assets.chunk(b'IEND', b''))


def preview_pixels(data):
    decoded = assets.decode_preview(data)
    return zlib.decompress(b''.join(value for kind, value in assets.png_chunks(decoded) if kind == b'IDAT'))


class AssetDecodingTests(unittest.TestCase):
    def test_dimensions_cgbi_and_standard(self):
        for optimized in [True, False]:
            data = png(b'\0\x01\x02\x03\xff', optimized=optimized)
            self.assertEqual(assets.png_dimensions(data), (1, 1))

    def test_bgra_unpremultiplied_and_transparent(self):
        # CgBI stores premultiplied B,G,R,A. Standard inspection PNG uses R,G,B,A.
        data = png(b'\0' + bytes([20, 40, 60, 128, 1, 2, 3, 0]), width=2)
        self.assertEqual(preview_pixels(data), b'\0' + bytes([120, 80, 40, 128, 0, 0, 0, 0]))

    def test_standard_rgba_is_not_swapped_or_unpremultiplied(self):
        self.assertEqual(preview_pixels(png(b'\0\x14\x28\x3c\x80', optimized=False)), b'\0\x14\x28\x3c\x80')

    def test_rgb_bgr_conversion(self):
        self.assertEqual(preview_pixels(png(b'\0\x10\x20\x30', color=2)), b'\0\x30\x20\x10\xff')

    def test_all_png_row_filters(self):
        rows = [bytes([10, 20, 30, 255, 30, 40, 50, 255]), bytes([40, 50, 60, 255, 70, 80, 90, 255])]
        for method in range(5):
            filtered = bytearray()
            previous = bytes(8)
            for row in rows:
                filtered.append(method)
                for x, value in enumerate(row):
                    left, up, upper_left = (row[x - 4] if x >= 4 else 0), previous[x], (previous[x - 4] if x >= 4 else 0)
                    predictor = (0, left, up, (left + up) // 2, assets.paeth(left, up, upper_left))[method]
                    filtered.append((value - predictor) & 255)
                previous = row
            expected = b''.join(b'\0' + row for row in rows)
            self.assertEqual(preview_pixels(png(bytes(filtered), width=2, height=2, optimized=False)), expected)

    def test_malformed_crc_ranges_dimensions_and_deflate(self):
        good = png(b'\0\0\0\0\xff')
        damaged = bytearray(good); damaged[-1] ^= 1
        bad_cases = [bytes(damaged), good[:-3], good + b'extra', png(b'\0' * 10000),
                     png(b'\5\0\0\0\xff'), png(b'\0\0\0\0\xff', width=0),
                     png(b'\0\0\0\0\xff', width=8192), png(b'\0\0\0\0\xff', interlace=1)]
        for data in bad_cases:
            with self.subTest(length=len(data)):
                with self.assertRaises(assets.AssetError):
                    assets.decode_preview(data)

    def test_optimized_preview_has_standard_zlib_and_no_cgbi(self):
        original = png(b'\0\0\0\xff\xff')
        preview = assets.decode_preview(original)
        self.assertNotIn(b'CgBI', preview)
        self.assertEqual(preview_pixels(preview), b'\0\xff\0\0\xff')


class AssetArchiveTests(unittest.TestCase):
    def prepare(self, entries, names=None):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        root = Path(temporary.name)
        archive = root / 'source.ipa'
        with zipfile.ZipFile(archive, 'w', zipfile.ZIP_DEFLATED) as output:
            with warnings.catch_warnings():
                warnings.simplefilter('ignore', UserWarning)
                for name, data in entries:
                    output.writestr(name, data)
        manifest = assets.prepare(archive, root / 'originals', root / 'previews', names or {'Icon.png'}, expected_sha=None)
        return root, manifest

    def test_only_selected_png_original_bytes_preserved(self):
        original = png(b'\0\x10\x20\x30\xff')
        root, manifest = self.prepare([('Payload/Test.app/Icon.png', original), ('Payload/Test.app/TestExecutable', b'not extracted'), ('Payload/Test.app/injected.dylib', b'not extracted')])
        self.assertEqual([p.name for p in (root / 'originals').iterdir()], ['Icon.png'])
        self.assertEqual((root / 'originals/Icon.png').read_bytes(), original)
        record = manifest['assets'][0]
        self.assertEqual(record['source_sha256'], hashlib.sha256(original).hexdigest())
        self.assertEqual(record['visual_review'], 'pending')
        self.assertFalse(record['copied_to_app'])
        self.assertNotEqual((root / 'previews/Icon.png').read_bytes(), original)

    def test_hostile_and_duplicate_archive_paths(self):
        original = png(b'\0\0\0\0\xff')
        for entries in [
            [('Payload/Test.app/Icon.png', original), ('../escape.png', original)],
            [('Payload/Test.app/Icon.png', original), ('Payload/Test.app/Icon.png', original)],
            [('/Payload/Test.app/Icon.png', original)],
            [('Payload/Test.app/Icon.png', original), ('Payload/Other.app/Icon.png', original)],
        ]:
            with self.assertRaises(assets.AssetError):
                self.prepare(entries)

    def test_symlink_asset_rejected(self):
        link = zipfile.ZipInfo('Payload/Test.app/Icon.png')
        link.create_system = 3; link.external_attr = 0o120777 << 16
        with self.assertRaises(assets.AssetError):
            self.prepare([(link, b'../../outside')])

    def test_non_png_selection_and_missing_png_rejected(self):
        original = png(b'\0\0\0\0\xff')
        with self.assertRaises(assets.AssetError):
            self.prepare([('Payload/Test.app/Icon.png', original)], {'TestExecutable'})
        with self.assertRaises(assets.AssetError):
            self.prepare([('Payload/Test.app/Other.png', original)])


if __name__ == '__main__':
    unittest.main()
