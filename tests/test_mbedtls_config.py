"""Prevent mixed threaded/unthreaded archives or stale ABI cache from shipping."""
import importlib.util
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
SPEC = importlib.util.spec_from_file_location('tls_config_fixture', ROOT / 'tools/mbedtls_config.py')
CONFIG = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(CONFIG)


class MbedTLSConfigTests(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory(prefix='localmusic-tls-')
        self.addCleanup(self.directory.cleanup)
        self.root = Path(self.directory.name)
        self.source = self.root / 'upstream'
        for directory in ['upstream/include', 'upstream/library', 'App', 'out', 'toolchain/linux/iphone/bin']:
            (self.root / directory).mkdir(parents=True, exist_ok=True)
        self.header = self.root / 'App/mbedtls_user_config.h'
        self.header.write_text('#define MBEDTLS_THREADING_C\n#define MBEDTLS_THREADING_PTHREAD\n')
        (self.source / 'include/example.h').write_text('struct context { void *mutex; };\n')
        (self.source / 'library/example.c').write_text('int function(void) { return 0; }\n')
        (self.root / 'toolchain/linux/iphone/bin/clang').write_bytes(b'fixture compiler')
        for name, value in [('ROOT', self.root), ('SOURCE', self.source), ('HEADER', self.header)]:
            fixture = patch.object(CONFIG, name, value)
            fixture.start()
            self.addCleanup(fixture.stop)
        self.library = self.root / 'out/lib.a'
        self.library.write_bytes(b'fixture archive')
        self.record = CONFIG.inputs('x86_64-linux-gnu', CONFIG.config_flags())
        CONFIG.save_manifest(self.library, self.record)

    def test_verified_cache_and_consumer_gate(self):
        self.assertTrue(CONFIG.cached(self.library, self.record))
        self.assertTrue(CONFIG.require_library(self.library, 'x86_64-linux-gnu')['complete'])

    def test_configuration_change_invalidates_library(self):
        self.header.write_text('#define DIFFERENT_CONTEXT_LAYOUT\n')
        self.assertFalse(CONFIG.cached(self.library, CONFIG.inputs('x86_64-linux-gnu', CONFIG.config_flags())))
        with self.assertRaises(RuntimeError):
            CONFIG.require_library(self.library, 'x86_64-linux-gnu')

    def test_source_change_invalidates_library(self):
        (self.source / 'include/example.h').write_text('struct context { void *mutex; int changed; };\n')
        self.assertFalse(CONFIG.cached(self.library, CONFIG.inputs('x86_64-linux-gnu', CONFIG.config_flags())))
        with self.assertRaises(RuntimeError):
            CONFIG.require_library(self.library, 'x86_64-linux-gnu')

    def test_flags_and_compiler_changes_invalidate_cache(self):
        self.assertFalse(CONFIG.cached(self.library, CONFIG.inputs('x86_64-linux-gnu', ['different flags'])))
        (self.root / 'toolchain/linux/iphone/bin/clang').write_bytes(b'different compiler')
        self.assertFalse(CONFIG.cached(self.library, CONFIG.inputs('x86_64-linux-gnu', CONFIG.config_flags())))

    def test_wrong_arch_or_tampered_archive_rejected(self):
        with self.assertRaises(RuntimeError):
            CONFIG.require_library(self.library, 'armv7-apple-ios6.0')
        self.library.write_bytes(b'corrupted archive')
        self.assertFalse(CONFIG.cached(self.library, self.record))
        with self.assertRaises(RuntimeError):
            CONFIG.require_library(self.library, 'x86_64-linux-gnu')

    def test_partial_or_invalid_manifest_not_a_cache_hit(self):
        path = self.library.parent / 'build-manifest.json'
        previous = json.loads(path.read_text())
        previous['complete'] = False
        path.write_text(json.dumps(previous))
        self.assertFalse(CONFIG.cached(self.library, self.record))
        path.write_text('{incomplete')
        self.assertFalse(CONFIG.cached(self.library, self.record))


if __name__ == '__main__':
    unittest.main()
