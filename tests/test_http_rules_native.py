"""Execute the actual production C validators through LLVM's host JIT."""
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
BIN = Path(os.environ.get('LM_LLVM_BIN', ROOT / 'toolchain/linux/iphone/bin'))


class NativeHTTPRulesTests(unittest.TestCase):
    @unittest.skipUnless(all((BIN / name).is_file() for name in ('clang', 'llvm-link', 'lli')),
                         'bootstrap toolchain or set LM_LLVM_BIN to execute production C validators')
    def test_range_seek_content_range_and_capability_requests(self):
        self.run_harness('LMHTTPRules.c', 'http_rules_harness.c', 'all native checks passed')

    @unittest.skipUnless(all((BIN / name).is_file() for name in ('clang', 'llvm-link', 'lli')),
                         'bootstrap toolchain to execute production transport rules')
    def test_http_framing_auth_origins_and_limits(self):
        self.run_harness('LMTransportRules.c', 'transport_rules.c', 'all assertions passed')

    @unittest.skipUnless(all((BIN / name).is_file() for name in ('clang', 'llvm-link', 'lli')),
                         'bootstrap toolchain to execute landscape lifecycle rules')
    def test_landscape_close_during_presentation_and_repeated_sessions(self):
        self.run_harness('LMLandscapeState.c', 'landscape_state.c', 'landscape lifecycle assertions passed')

    @unittest.skipUnless(all((BIN / name).is_file() for name in ('clang', 'llvm-link', 'lli')),
                         'bootstrap toolchain to execute playback recovery lifecycle')
    def test_playback_recovery_preserves_pause_and_bounds_foreground_retry(self):
        self.run_harness('LMPlaybackRecovery.c', 'playback_recovery.c', 'playback recovery lifecycle assertions passed')

    @unittest.skipUnless(all((BIN / name).is_file() for name in ('clang', 'llvm-link', 'lli')),
                         'bootstrap toolchain to execute small icon placement')
    def test_repeat_native_pixels_and_elapsed_time_alignment(self):
        self.run_harness('LMIconLayout.c', 'icon_layout.c', 'native icon layout assertions passed')

    def run_harness(self, production, harness, success):
        with tempfile.TemporaryDirectory(prefix='localmusic-rules-') as directory:
            directory = Path(directory)
            objects = []
            for index, source in enumerate((ROOT / 'App' / production, ROOT / 'tests' / harness)):
                output = directory / ('part%d.bc' % index)
                subprocess.run([str(BIN / 'clang'), '-target', 'x86_64-unknown-linux-gnu',
                                '-Wall', '-Wextra', '-Werror', '-I', str(ROOT / 'App'),
                                '-emit-llvm', '-c', str(source), '-o', str(output)], check=True,
                               capture_output=True, text=True)
                objects.append(str(output))
            linked = directory / 'tests.bc'
            subprocess.run([str(BIN / 'llvm-link'), *objects, '-o', str(linked)], check=True,
                           capture_output=True, text=True)
            result = subprocess.run([str(BIN / 'lli'), str(linked)], check=True,
                                    capture_output=True, text=True, timeout=30)
            self.assertIn(success, result.stdout)


if __name__ == '__main__':
    unittest.main()
