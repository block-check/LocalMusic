"""No network, user credentials or real environment files are used here."""
import importlib.util
from pathlib import Path
import sys
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
with patch.dict(sys.modules):
    config_spec = importlib.util.spec_from_file_location('config', ROOT / 'live-tests/config.py')
    config = importlib.util.module_from_spec(config_spec)
    config_spec.loader.exec_module(config)
    sys.modules['config'] = config
    spec = importlib.util.spec_from_file_location('live_login_fixture', ROOT / 'live-tests/login.py')
    login = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(login)


class LiveLoginTests(unittest.TestCase):
    def test_device_request_has_only_explicit_read_only_scope(self):
        fields = login.device_fields('synthetic-client')
        self.assertEqual(fields['client_id'], 'synthetic-client')
        self.assertEqual(fields['scope'], 'music:content music:read')
        self.assertNotIn('optional_scope', fields)
        self.assertEqual(set(fields), {'client_id', 'device_id', 'device_name', 'scope'})

    def test_scope_response_accepts_requested_rights_in_either_order(self):
        for scope in ['music:content music:read', 'music:read music:content']:
            login.validate_token_scope({'scope': scope})
        login.validate_token_scope({})  # Optional according to Yandex's contract.

    def test_scope_response_rejects_extra_or_incomplete_rights(self):
        for scope in [None, [], '', 'music:read', 'music:content music:read payments:all',
                      'music:content music:read music:write', 'mobile:all']:
            with self.subTest(scope=scope), self.assertRaises(RuntimeError):
                login.validate_token_scope({'scope': scope})


if __name__ == '__main__':
    unittest.main()
