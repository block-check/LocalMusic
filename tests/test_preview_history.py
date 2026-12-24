"""Versioned preview orchestration preserves older rendered files."""
import importlib.util
from pathlib import Path
import plistlib
import sys
import tempfile
import unittest
import xml.etree.ElementTree as ET
from unittest import mock

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0,str(ROOT/'tools'))
spec = importlib.util.spec_from_file_location('preview_history_renderer',ROOT/'tools/render_ui_previews.py')
renderer = importlib.util.module_from_spec(spec)
spec.loader.exec_module(renderer)


class PreviewHistoryTests(unittest.TestCase):
    @unittest.skipUnless(all((ROOT/'toolchain/linux/iphone/bin'/tool).is_file() for tool in ('clang','lli')),
                         'LLVM tools required for actual layout rendering')
    def test_loading_page_shows_new_metadata_zero_progress_and_native_indicator(self):
        layouts=renderer.geometry()
        for landscape in (False,True):
            layout=next(item for item in layouts if bool(item['landscape'])==landscape)
            source=renderer.svg_landscape(layout,'test',True) if landscape else renderer.svg_preview(layout,'test',0,True)
            image=ET.fromstring(source);ns={'s':'http://www.w3.org/2000/svg'}
            labels=[''.join(node.itertext()) for node in image.findall('.//s:text',ns)]
            self.assertIn('Selected track',labels);self.assertIn('0:00 / 3:45',labels)
            self.assertTrue(any(node.get('aria-label')=='Loading audio' for node in image.findall('.//s:g',ns)))
            if landscape:self.assertNotIn('My Wave',labels)

    @unittest.skipUnless(all((ROOT/'toolchain/linux/iphone/bin'/tool).is_file() for tool in ('clang','lli')),
                         'LLVM tools required for actual layout rendering')
    def test_landscape_done_liked_are_text_only_without_wave_shuffle(self):
        layout=next(item for item in renderer.geometry() if item['landscape'])
        image=ET.fromstring(renderer.svg_landscape(layout,'test'))
        ns={'s':'http://www.w3.org/2000/svg'}
        labels=[''.join(node.itertext()) for node in image.findall('.//s:text',ns)]
        self.assertIn('Done',labels);self.assertIn('Liked',labels)
        self.assertNotIn('My Wave',labels);self.assertNotIn('Shuffle',labels)
        for key in ('done','like'):
            x,y,w,h=layout[key];center=(x+w/2,y+h/2)
            for box in image.findall('.//s:rect',ns):
                bx=float(box.get('x','0'));by=float(box.get('y','0'))
                bw=float(box.get('width','0'));bh=float(box.get('height','0'))
                if bw<=w and bh<=h:
                    self.assertFalse(bx<=center[0]<=bx+bw and by<=center[1]<=by+bh,
                                     'landscape control must not have a rectangular background')

    def test_new_version_preserves_old_files_and_root_has_only_versions(self):
        with tempfile.TemporaryDirectory() as name:
            root = Path(name);(root/'App').mkdir();output = root/'previews'
            def render(directory,png):
                directory.mkdir(parents=True,exist_ok=True)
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
            self.assertTrue(all(f.suffix=='.png' for p in output.iterdir() for f in p.iterdir()))
            self.assertTrue((root/'preview-manifests/0.2.12.json').is_file())

    def test_version_cannot_escape_output_directory(self):
        with tempfile.TemporaryDirectory() as name:
            root = Path(name);(root/'App').mkdir()
            (root/'App/Info.plist').write_bytes(plistlib.dumps({'CFBundleShortVersionString':'../private'}))
            with mock.patch.object(renderer,'ROOT',root), mock.patch.object(renderer,'generate') as render:
                with self.assertRaises(ValueError):renderer.generate_versioned(root/'previews')
                render.assert_not_called()


if __name__ == '__main__':unittest.main()
