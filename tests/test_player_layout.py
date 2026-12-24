"""Exercise the shared player geometry used by UIKit and offline previews."""
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
BIN = Path(os.environ.get('LM_LLVM_BIN', ROOT / 'toolchain/linux/iphone/bin'))


class PlayerLayoutTests(unittest.TestCase):
    @unittest.skipUnless(all((BIN / name).is_file() for name in ('clang', 'llvm-link', 'lli')),
                         'bootstrap LLVM tools to execute production player layout')
    def test_symmetric_progress_centered_time_and_nonoverlapping_controls(self):
        with tempfile.TemporaryDirectory(prefix='localmusic-player-layout-') as name:
            directory = Path(name)
            objects = []
            for index, source in enumerate((ROOT / 'App/LMPlayerLayout.c', ROOT / 'tests/player_layout.c')):
                output = directory / ('part%d.bc' % index)
                subprocess.run([str(BIN/'clang'), '-target', 'x86_64-unknown-linux-gnu',
                                '-Wall', '-Wextra', '-Werror', '-I', str(ROOT/'App'),
                                '-emit-llvm', '-c', str(source), '-o', str(output)],
                               check=True, capture_output=True, text=True)
                objects.append(str(output))
            linked = directory/'layout.bc'
            subprocess.run([str(BIN/'llvm-link'), *objects, '-o', str(linked)], check=True,
                           capture_output=True, text=True)
            result = subprocess.run([str(BIN/'lli'), str(linked)], check=True,
                                    capture_output=True, text=True, timeout=30)
            self.assertIn('player layout assertions passed', result.stdout)


if __name__ == '__main__':
    unittest.main()
