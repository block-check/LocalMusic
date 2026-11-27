"""Minimal private Keychain namespace for jailbroken iOS6 app signatures.

Apple Security-55179.13/sec/ipc/server.c::SecTaskCopyAccessGroups obtains
application-identifier/keychain-access-groups from the code signature;
sec/securityd/SecItemServer.c::_SecItemAdd rejects an empty access-group list.
These are own bundle namespaces, not Apple-issued team/provisioning identities.
"""
from pathlib import Path
import plistlib
import subprocess

BUNDLES = frozenset({'org.localmusic.legacy', 'org.localmusic.legacy.profile',
                    'org.localmusic.legacy.smoke', 'org.localmusic.legacy.smoke.profile'})


def keychain_entitlements(bundle_identifier):
    if bundle_identifier not in BUNDLES:
        raise ValueError('Unsupported signing bundle identifier')
    return {'application-identifier': bundle_identifier,
            'keychain-access-groups': [bundle_identifier]}


def sign_app(ldid, executable, bundle_identifier, entitlement_path):
    """Sign only caller's executable, then require exact entitlement readback."""
    expected = keychain_entitlements(bundle_identifier)
    entitlement_path = Path(entitlement_path)
    entitlement_path.write_bytes(plistlib.dumps(expected))
    subprocess.run([str(ldid), '-S' + str(entitlement_path), str(executable)], check=True)
    raw = subprocess.run([str(ldid), '-e', str(executable)], check=True,
                         stdout=subprocess.PIPE).stdout
    if plistlib.loads(raw) != expected:
        raise RuntimeError('Signed Keychain entitlements do not match requested bundle namespace')
    return expected
