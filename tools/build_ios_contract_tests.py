#!/usr/bin/env python3
"""Build (never run) ARMv7 Foundation contract executables for iOS 6.

The sources are shared with the executed GNUstep suites. Only the synchronous
GCD fixture header is copied: iOS builds use the real Apple Foundation and
CommonCrypto, with fixture network and token storage. UIKit and the real device
Keychain/audio hardware are not exercised by these command-line executables.
"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess

ROOT = Path(__file__).resolve().parents[1]
BIN = ROOT / 'toolchain/linux/iphone/bin'
SUITES = {
    'search': ('Search', ['App/LMSearchJSON.m', 'App/LMSearchResults.m', 'tests/host/SearchJSONContractTests.m']),
    'api': ('API', ['App/LMAPIClient.m', 'App/LMSearchJSON.m', 'App/LMSearchResults.m', 'App/LMDiagnosticReport.m', 'App/LMTransportRules.c', 'tests/host/APIContractTests.m']),
    'content': ('Content', ['App/LMContentClient.m', 'App/LMArtworkLoader.m', 'App/LMPlaybackSelection.m', 'App/LMPlaybackQueue.m', 'App/LMDiskCache.m', 'App/LMTransportRules.c', 'tests/host/ContentContractTests.m']),
    'catalog': ('Catalog', ['App/LMAPIClient.m', 'App/LMSearchJSON.m', 'App/LMSearchResults.m', 'App/LMDiagnosticReport.m', 'App/LMCatalogClient.m', 'App/LMTransportRules.c',
                             'tests/host/CatalogContractTests.m']),
    'session': ('Session', ['App/LMPlaybackSession.m', 'App/LMPlaybackQueue.m', 'tests/host/SessionContractTests.m']),
    'liked': ('Liked', ['App/LMLikedTracks.m', 'App/LMPlaybackQueue.m', 'App/LMPlaybackSession.m', 'tests/host/LikedTracksContractTests.m']),
    'selection': ('Selection', ['App/LMPlaybackSelection.m', 'App/LMPlaybackQueue.m', 'tests/host/PlaybackSelectionContractTests.m']),
    'queue': ('Queue', ['App/LMPlaybackQueue.m', 'tests/host/QueueContractTests.m']),
    'audio': ('Audio', ['App/LMAudioCoordinator.m', 'tests/host/AudioCoordinatorTests.m']),
    'library': ('Library', ['App/LMLibraryIndex.m', 'tests/host/LibraryContractTests.m']),
    'download': ('Download', ['App/LMFileDownload.m', 'App/LMTransportRules.c',
                              'tests/host/DownloadContractTests.m']),
}


def build_suite(suite, sdk, clang, linker, ldid):
    name, sources = SUITES[suite]
    inputs = [ROOT / relative for relative in sources]
    inputs.extend(sorted((ROOT / 'App').glob('*.h')))
    inputs.append(ROOT / 'tests/host/include/dispatch/dispatch.h')
    source_hashes = {str(path.relative_to(ROOT)): hashlib.sha256(path.read_bytes()).hexdigest()
                     for path in inputs}
    out = ROOT / 'build/ios-contract-tests' / suite
    out.mkdir(parents=True, exist_ok=True)
    include = out / 'include/dispatch'
    include.mkdir(parents=True, exist_ok=True)
    # Do not add tests/host/include itself: it also contains Linux-only OpenSSL,
    # Security and Objective-C adapters which must NEVER shadow the Apple SDK.
    shutil.copy2(ROOT / 'tests/host/include/dispatch/dispatch.h', include / 'dispatch.h')
    objects = []
    for relative in sources:
        source = ROOT / relative
        obj = out / (source.stem + '.o')
        subprocess.run([clang, '-target', 'armv7-apple-ios6.0', '-isysroot', str(sdk),
                        '-mthumb', '-fblocks', '-fno-objc-arc', '-Os', '-Wall', '-Wextra',
                        '-I' + str(out / 'include'), '-I' + str(ROOT / 'App'),
                        '-c', str(source), '-o', str(obj)], check=True)
        objects.append(str(obj))
    executable = out / ('LocalMusic' + name + 'Tests')
    subprocess.run([linker, '-arch', 'armv7', '-iphoneos_version_min', '6.0',
                    '-syslibroot', str(sdk), '-o', str(executable), *objects,
                    '-lSystem', '-lobjc', '-framework', 'Foundation'], check=True)
    executable.chmod(0o755)
    subprocess.run([ldid, '-S', str(executable)], check=True)
    for relative, expected in source_hashes.items():
        if hashlib.sha256((ROOT / relative).read_bytes()).hexdigest() != expected:
            raise RuntimeError('Source changed during native test build: ' + relative)
    manifest = {
        'suite': suite, 'executable': executable.name,
        'status': 'BUILT_NOT_RUN_ON_IOS', 'architecture': 'armv7', 'minimum_ios': '6.0',
        'sources': sources, 'sha256': hashlib.sha256(executable.read_bytes()).hexdigest(),
        'source_sha256': source_hashes,
        'limitations': ['Not executed on an iOS device or emulator.',
                        'Synchronous GCD adapter; production asynchronous scheduling is not tested.',
                        'Fixtures replace networking/token storage; no real credentials are used.',
                        'No UIKit, audio hardware or actual Keychain security guarantees are tested.'],
    }
    (out / 'manifest.json').write_text(json.dumps(manifest, indent=2) + '\n')
    print('Built, NOT RUN ON iOS:', executable, flush=True)
    return executable


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--suite', choices=['all', *SUITES], default='all')
    args = parser.parse_args()
    sdk = Path(os.environ.get('SDKROOT', ROOT / 'toolchain/iPhoneOS6.1.sdk'))
    clang = os.environ.get('CLANG', str(BIN / 'clang'))
    linker = os.environ.get('LD64', str(BIN / 'ld'))
    ldid = os.environ.get('LDID', str(BIN / 'ldid'))
    selected = list(SUITES) if args.suite == 'all' else [args.suite]
    for suite in selected:
        build_suite(suite, sdk, clang, linker, ldid)
    print('Built %d suite(s). NONE have been run on iOS.' % len(selected))
    print('Run individual executables on the jailbroken device to test its real Foundation runtime.')


if __name__ == '__main__':
    main()
