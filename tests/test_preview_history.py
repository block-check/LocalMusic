"""Versioned preview orchestration preserves older rendered files."""
import importlib.util
from pathlib import Path
import plistlib
import sys
import tempfile
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0,str(ROOT/'tools'))
spec = importlib.util.spec_from_file_location('preview_history_renderer',ROOT/'tools/render_ui_previews.py')
renderer = importlib.util.module_from_spec(spec)
spec.loader.exec_module(renderer)


class PreviewHistoryTests(unittest.TestCase):
    def test_new_version_preserves_old_files_and_root_has_only_versions(self):
        with tempfile.TemporaryDirectory() as name:
            root = Path(name);(root/'App').mkdir();output = root/'previews'
            def render(directory,png):
                directory.mkdir(parents=True,exist_ok=True)
                (directory/'index.html').write_text(directory.name)
                (directory/'cover.png').write_bytes(directory.name.encode())
                return {'version':directory.name}
            with mock.patch.object(renderer,'ROOT',root), mock.patch.object(renderer,'generate',side_effect=render):
                for version in ('0.2.9','0.2.12'):
                    (root/'App/Info.plist').write_bytes(plistlib.dumps({'CFBundleShortVersionString':version}))
                    renderer.generate_versioned(output)
            self.assertEqual((output/'0.2.9/cover.png').read_bytes(),b'0.2.9')
            self.assertEqual((output/'0.2.12/cover.png').read_bytes(),b'0.2.12')
            self.assertEqual({p.name for p in output.iterdir()},{'0.2.9','0.2.12'})
            self.assertTrue(all(p.is_dir() for p in output.iterdir()))

    def test_version_cannot_escape_output_directory(self):
        with tempfile.TemporaryDirectory() as name:
            root = Path(name);(root/'App').mkdir()
            (root/'App/Info.plist').write_bytes(plistlib.dumps({'CFBundleShortVersionString':'../private'}))
            with mock.patch.object(renderer,'ROOT',root), mock.patch.object(renderer,'generate') as render:
                with self.assertRaises(ValueError):renderer.generate_versioned(root/'previews')
                render.assert_not_called()


if __name__ == '__main__':unittest.main()
