import importlib.util
from pathlib import Path
import plistlib
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location('local_signing', ROOT / 'tools/signing.py')
signing = importlib.util.module_from_spec(spec)
spec.loader.exec_module(signing)


class SigningTests(unittest.TestCase):
    def test_namespaces_distinct_and_minimal(self):
        groups = set()
        for bundle in signing.BUNDLES:
            e = signing.keychain_entitlements(bundle)
            self.assertEqual(e, {'application-identifier': bundle, 'keychain-access-groups': [bundle]})
            groups.add(e['keychain-access-groups'][0])
        self.assertEqual(len(groups), 4)

    def test_reject_unrelated_bundle(self):
        for bundle in ('*', 'com.apple.test', '', None):
            with self.assertRaises(ValueError):
                signing.keychain_entitlements(bundle)

    def test_readback_exact_required(self):
        bundle = 'org.localmusic.legacy.smoke'
        e = signing.keychain_entitlements(bundle)
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory)/'entitlements.plist'
            with patch.object(signing.subprocess, 'run') as run:
                run.return_value.stdout = plistlib.dumps(e)
                self.assertEqual(signing.sign_app('ldid', 'binary', bundle, path), e)
                self.assertEqual(plistlib.loads(path.read_bytes()), e)
                self.assertEqual(run.call_args_list[0].args[0], ['ldid', '-S'+str(path), 'binary'])
                run.return_value.stdout = plistlib.dumps({'keychain-access-groups':['*']})
                with self.assertRaises(RuntimeError):
                    signing.sign_app('ldid', 'binary', bundle, path)

if __name__ == '__main__':
    unittest.main()
