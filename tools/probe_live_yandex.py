#!/usr/bin/env python3
"""Unauthenticated live HTTPS through production transport and exact App CA."""
from pathlib import Path
import argparse
from datetime import datetime, timezone
import hashlib
import importlib.util
import json
import os
import subprocess
import sys
import zipfile

ROOT = Path(__file__).resolve().parents[1]
HOST = ROOT / 'toolchain/host'
BIN = ROOT / 'toolchain/linux/iphone/bin'

def digest(path): return hashlib.sha256(path.read_bytes()).hexdigest()

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--build-only', action='store_true')
    parser.add_argument('--lyrics', action='store_true', help='Native production signature; public lyrics metadata probes, no OAuth')
    args = parser.parse_args()
    sys.path.insert(0, str(ROOT / 'tools'))
    spec = importlib.util.spec_from_file_location('live_host_mbedtls', ROOT / 'tools/build_host_mbedtls.py')
    builder = importlib.util.module_from_spec(spec); spec.loader.exec_module(builder)
    library = builder.build()
    ca = ROOT / 'App/cacert.pem'
    paths = [ROOT / 'App/LMHTTPTransport.m', ROOT / 'App/LMTransportRules.c', ROOT / 'App/LMContentClient.m', ROOT / 'App/LMContentClient.h', ROOT / 'App/LMHTTPTransport.h', ROOT / 'App/LMTransportRules.h', ROOT / 'App/mbedtls_user_config.h', ca, ROOT / 'tests/host/LiveTransportProbe.m', Path(__file__).resolve()]
    provenance = {str(path.relative_to(ROOT)): digest(path) for path in paths}
    output = ROOT / 'build/host/LiveTransportProbe'; output.parent.mkdir(parents=True, exist_ok=True)
    env = dict(os.environ); env['LD_LIBRARY_PATH'] = ':'.join([str(HOST / 'usr/lib/x86_64-linux-gnu'), str(HOST / 'usr/lib')])
    # Raw production sockets do not consult HTTP(S)_PROXY. Do not add a DNS,
    # certificate or API class override; only the bundle resource location moves.
    command = [str(BIN / 'clang'), '-target', 'x86_64-linux-gnu', '-g', '-fobjc-runtime=gcc', '-fblocks', '-fconstant-string-class=NSConstantString', '-fobjc-exceptions', '-fexceptions', '-pthread', *builder.config_flags(), '-DLM_APP_CA_PATH="' + str(ca) + '"', '--gcc-toolchain=' + str(HOST / 'usr'), '-fuse-ld=' + str(HOST / 'usr/bin/x86_64-linux-gnu-ld.bfd')]
    command += ['-I' + str(path) for path in [ROOT / 'tests/host/include', HOST / 'include', HOST / 'usr/include', HOST / 'usr/include/GNUstep', HOST / 'usr/lib/gcc/x86_64-linux-gnu/13/include', ROOT / 'App', ROOT / 'toolchain/mbedtls-3.6.8/include']]
    command += ['-L' + str(HOST / 'usr/lib'), '-L' + str(HOST / 'usr/lib/x86_64-linux-gnu'), str(ROOT / 'App/LMHTTPTransport.m'), str(ROOT / 'App/LMTransportRules.c'), str(ROOT / 'App/LMContentClient.m'), str(ROOT / 'tests/host/LiveTransportProbe.m'), str(library), '-lBlocksRuntime', '-lgnustep-base', '-lobjc', '-l:libcrypto.so.3', '-o', str(output)]
    subprocess.run(command, env=env, check=True)
    if any(digest(ROOT / path) != value for path, value in provenance.items()): raise RuntimeError('Source/CA changed during build')
    if args.build_only:
        print(json.dumps({'built': str(output), 'ca_sha256': digest(ca)})); return
    directory = ROOT / ('build/live-lyrics' if args.lyrics else 'build/live-search'); directory.mkdir(parents=True, exist_ok=True)
    report = {'scope': 'LIVE_UNAUTHENTICATED_HOST_VM_REAL_DNS_TLS_APP_CA_NO_UIKIT', 'started_utc': datetime.now(timezone.utc).isoformat(), 'source_sha256': provenance, 'executable_sha256': digest(output), 'host_tls_library_sha256': digest(library), 'ca_sha256': digest(ca), 'authenticated': False, 'probes': []}
    manifest = library.parent / 'build-manifest.json'
    if manifest.is_file():
        metadata = json.loads(manifest.read_text()); report['tls_build_config_sha256'] = metadata.get('config_sha256'); report['tls_input_fingerprint'] = metadata.get('input_fingerprint')
    ipa = ROOT / 'build/LocalMusic.ipa'
    if ipa.is_file():
        try:
            with zipfile.ZipFile(ipa) as package:
                entries = [name for name in package.namelist() if name.startswith('Payload/') and name.endswith('.app/cacert.pem')]
                if len(entries) == 1:
                    report['ipa_ca_sha256'] = hashlib.sha256(package.read(entries[0])).hexdigest(); report['ca_matches_current_ipa'] = report['ipa_ca_sha256'] == report['ca_sha256']; report['ipa_sha256'] = digest(ipa)
        except (OSError, zipfile.BadZipFile): report['current_ipa_not_ready'] = True
    targets = [('search', 'https://api.music.yandex.net/search?text=lil%20peep&type=track&page=0&playlist-in-best=true'), ('account', 'https://api.music.yandex.net/account/status')]
    if args.lyrics:
        capture = json.loads((ROOT / 'build/live-search/public-search-response.bin').read_text())
        tracks = capture.get('result', {}).get('tracks', {}).get('results', [])
        identifiers = [str(track['id']) for track in tracks if isinstance(track, dict) and (track.get('lyricsInfo', {}).get('hasAvailableSyncLyrics') or track.get('lyricsInfo', {}).get('hasAvailableTextLyrics'))]
        preferred = ['97332925', '48299832', '51942803']
        identifiers = ([identifier for identifier in preferred if identifier in identifiers] + [identifier for identifier in identifiers if identifier not in preferred])[:2]
        targets = [(identifier + '-' + kind, 'lyrics:' + kind + ':' + identifier) for identifier in identifiers for kind in ['LRC', 'TEXT']]
        targets += [(identifier + '-' + kind + '-client', 'lyrics-client:' + kind + ':' + identifier) for identifier in identifiers for kind in ['LRC', 'TEXT']]
    destination = directory / 'public-search-response.bin'
    if destination.exists(): destination.unlink()
    for name, url in targets:
        completed = subprocess.run([str(output), url, str(destination)], env=env, check=True, capture_output=True, text=True, timeout=75)
        result = json.loads(completed.stdout); report['probes'].append({'endpoint': name, **result}); print(json.dumps({'endpoint': name, **result}), flush=True)
        (directory / 'report.json').write_text(json.dumps(report, indent=2) + '\n')
    if any(digest(ROOT / path) != value for path, value in provenance.items()): raise RuntimeError('Source/CA changed during live probe')
    if destination.is_file(): report['public_search_body_sha256'] = digest(destination)
    report['all_tls_verified'] = all(probe['tlsVerified'] for probe in report['probes'])
    report['finished_utc'] = datetime.now(timezone.utc).isoformat()
    (directory / 'report.json').write_text(json.dumps(report, indent=2) + '\n')
    print('Live report: ' + str(directory / 'report.json'))
    if not report['all_tls_verified']: raise SystemExit(1)

if __name__ == '__main__': main()
