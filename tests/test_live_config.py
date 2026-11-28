"""Credential config tests use only synthetic values and TemporaryDirectories."""
import importlib.util
import os
from pathlib import Path
import stat
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
SPEC = importlib.util.spec_from_file_location('private_live_config_fixture', ROOT / 'live-tests/config.py')
CONFIG = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(CONFIG)
KEY = CONFIG.TOKEN_KEY
SECRET = 'SENSITIVE_FIXTURE_ONLY_123456'


class LiveConfigTests(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory(prefix='localmusic-config-')
        self.addCleanup(self.directory.cleanup)
        self.root = Path(self.directory.name)
        self.path = self.root / '.env.local'

    def write(self, data, mode=0o600):
        self.path.write_bytes(data)
        self.path.chmod(mode)

    def load(self, environ=None):
        return CONFIG.load_token(self.path, {} if environ is None else environ)

    def safe_error(self, call):
        with self.assertRaises(CONFIG.TokenConfigError) as caught:
            call()
        error = caught.exception
        self.assertNotIn(SECRET, str(error))
        self.assertNotIn(SECRET, repr(error))
        self.assertIsNone(error.__context__)

    def test_missing_and_empty_are_skippable(self):
        self.assertIsNone(self.load())
        for data in [b'', b'\n', (KEY + '=').encode(), (KEY + '=""\n').encode(), (KEY + "=''\n").encode()]:
            with self.subTest(size=len(data)):
                self.write(data)
                self.assertIsNone(self.load())
        self.assertIsNone(CONFIG.load_token(self.root / 'missing' / 'file', {}))

    def test_environment_presence_wins_even_empty(self):
        self.path.symlink_to(self.root / 'missing')
        with patch.object(CONFIG, '_open_parent', side_effect=AssertionError('file must not be opened')):
            self.assertEqual(self.load({KEY: SECRET}), SECRET)
            self.assertIsNone(self.load({KEY: ''}))
        self.safe_error(lambda: self.load({KEY: None}))
        self.safe_error(lambda: CONFIG.load_token(self.path, []))

    def test_single_line_optional_quotes_and_literal_punctuation(self):
        token = r'$()${HOME}`echo`\\#=quote'
        for value in [token, '"' + token + '"', "'" + token + "'"]:
            self.write((KEY + '=' + value + '\n').encode('ascii'))
            self.assertEqual(self.load(), token)

    def test_writer_roundtrips_all_visible_ascii_without_expansion(self):
        token = ''.join(chr(c) for c in range(33, 127))
        CONFIG.save_token(token, self.path)
        self.assertEqual(self.load(), token)
        self.assertEqual(stat.S_IMODE(self.path.stat().st_mode), 0o600)
        marker = self.root / 'must-not-exist'
        token = '$(touch${IFS}' + str(marker) + ')'
        CONFIG.save_token(token, self.path)
        self.assertEqual(self.load(), token)
        self.assertFalse(marker.exists())
        CONFIG.save_token('', self.path)
        self.assertIsNone(self.load())

    def test_token_bound_and_invalid_values(self):
        CONFIG.save_token('x' * 8192, self.path)
        self.assertEqual(self.load(), 'x' * 8192)
        for value in [SECRET + '\n', SECRET + '\r', SECRET + '\0', SECRET + ' ', SECRET + '\t', SECRET + '\x7f', SECRET + 'é', 'x' * 8193, None, b'bytes']:
            with self.subTest(type=type(value).__name__):
                self.safe_error(lambda value=value: CONFIG.save_token(value, self.path))
                self.safe_error(lambda value=value: self.load({KEY: value}))
        self.assertEqual(self.load(), 'x' * 8192)

    def test_strict_file_grammar_rejects_unsafe_or_multiple_lines(self):
        cases = [b'export ' + KEY.encode() + b'=x', b'OTHER=x', b'# comment', b' ',
                 (KEY + '=' + SECRET + '\n' + KEY + '=x\n').encode(),
                 (KEY + '=' + SECRET + '\r\n').encode(), (KEY + '="' + SECRET).encode(),
                 (KEY + '=' + SECRET + '\0').encode(), (KEY + '=' + SECRET + '\né').encode(),
                 (KEY + '=x\n\n').encode(), (KEY + '=' + SECRET + 'é').encode()]
        for data in cases:
            self.write(data)
            self.safe_error(self.load)

    def test_file_size_bound_checked_before_read(self):
        self.write(b'x' * (16 * 1024 + 1))
        before = self.path.read_bytes()
        with patch.object(CONFIG.os, 'read', side_effect=AssertionError('oversized file must not be read')):
            self.safe_error(self.load)
        self.safe_error(lambda: CONFIG.save_token(SECRET, self.path))
        self.assertEqual(self.path.read_bytes(), before)

    def test_symlink_and_hardlink_rejected_without_target_change(self):
        target = self.root / 'target'
        target.write_bytes((KEY + '=' + SECRET).encode())
        target.chmod(0o600)
        original = target.read_bytes()
        self.path.symlink_to(target)
        self.safe_error(self.load)
        self.safe_error(lambda: CONFIG.save_token('replacement', self.path))
        self.assertEqual(target.read_bytes(), original)
        self.path.unlink()
        os.link(target, self.path)
        self.safe_error(self.load)
        self.safe_error(lambda: CONFIG.save_token('replacement', self.path))
        self.assertEqual(target.read_bytes(), original)

    def test_nonregular_file_and_symlink_parent_rejected(self):
        os.mkfifo(self.path, 0o600)
        self.safe_error(self.load)  # Nonblocking open must not hang.
        self.safe_error(lambda: CONFIG.save_token(SECRET, self.path))
        self.path.unlink()
        self.path.mkdir()
        self.safe_error(self.load)
        self.safe_error(lambda: CONFIG.save_token(SECRET, self.path))
        link = self.root / 'link'
        link.symlink_to(self.root, target_is_directory=True)
        self.safe_error(lambda: CONFIG.load_token(link / 'file', {}))
        self.safe_error(lambda: CONFIG.save_token(SECRET, link / 'file'))

    def test_private_owner_and_permissions_enforced(self):
        for mode in [0o644, 0o640, 0o601, 0o660]:
            self.write((KEY + '=' + SECRET).encode(), mode)
            self.safe_error(self.load)
            self.safe_error(lambda: CONFIG.save_token('replacement', self.path))
            self.assertEqual(stat.S_IMODE(self.path.stat().st_mode), mode)
        self.path.chmod(0o600)
        real = os.fstat
        def foreign(fd):
            fields = list(real(fd))
            fields[4] = os.geteuid() + 1
            return os.stat_result(fields)
        with patch.object(CONFIG.os, 'fstat', side_effect=foreign):
            self.safe_error(self.load)
            self.safe_error(lambda: CONFIG.save_token('replacement', self.path))

    def test_temporary_is_private_and_always_in_gitignored_env_namespace(self):
        replace = os.replace
        observed = []
        def inspect(source, destination, **kwargs):
            observed.append(source)
            self.assertTrue(source.startswith('.env.'))
            self.assertNotEqual(source, '.env.example')
            info = os.stat(source, dir_fd=kwargs['src_dir_fd'], follow_symlinks=False)
            self.assertEqual(stat.S_IMODE(info.st_mode), 0o600)
            return replace(source, destination, **kwargs)
        with patch.object(CONFIG.os, 'replace', side_effect=inspect):
            CONFIG.save_token(SECRET, self.path)
        self.assertEqual(len(observed), 1)
        self.assertEqual(self.load(), SECRET)

    def test_atomic_failures_preserve_existing_and_remove_temporary(self):
        CONFIG.save_token('previous', self.path)
        before = self.path.read_bytes()
        for operation in ['replace', 'fsync']:
            with patch.object(CONFIG.os, operation, side_effect=OSError(5, SECRET)):
                self.safe_error(lambda: CONFIG.save_token('new', self.path))
            self.assertEqual(self.path.read_bytes(), before)
            self.assertEqual(list(self.root.glob('.env.live-token-*')), [])
            self.assertEqual(stat.S_IMODE(self.path.stat().st_mode), 0o600)

    def test_concurrent_replacement_is_rejected_before_commit(self):
        CONFIG.save_token('previous', self.path)
        before = self.path.read_bytes()
        info = self.path.stat()
        with patch.object(CONFIG, '_existing', side_effect=[(info.st_dev, info.st_ino), (info.st_dev, info.st_ino + 1)]):
            self.safe_error(lambda: CONFIG.save_token('new', self.path))
        self.assertEqual(self.path.read_bytes(), before)
        self.assertEqual(list(self.root.glob('.env.live-token-*')), [])

    def test_partial_io_and_interrupted_calls(self):
        write = os.write
        write_calls = [0]
        def short_write(fd, data):
            write_calls[0] += 1
            if write_calls[0] == 1:
                raise InterruptedError()
            return write(fd, data[:2])
        with patch.object(CONFIG.os, 'write', side_effect=short_write):
            CONFIG.save_token(SECRET, self.path)
        read = os.read
        read_calls = [0]
        def interrupted_read(fd, count):
            read_calls[0] += 1
            if read_calls[0] == 1:
                raise InterruptedError()
            return read(fd, count)
        with patch.object(CONFIG.os, 'read', side_effect=interrupted_read):
            self.assertEqual(self.load(), SECRET)

    def test_errors_do_not_retain_secret_paths_or_raw_content(self):
        self.safe_error(lambda: CONFIG.load_token(self.root / (SECRET + '\0'), {}))
        self.safe_error(lambda: CONFIG.save_token(SECRET, self.root / SECRET / 'missing'))
        self.write((KEY + '=' + SECRET + '\0').encode())
        self.safe_error(self.load)


if __name__ == '__main__':
    unittest.main()
