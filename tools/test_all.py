#!/usr/bin/env python3
"""Run local suites in order; never equate these with an iOS runtime test."""
import argparse
from pathlib import Path
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--unit-only', action='store_true', help='skip native Foundation/socket integrations')
    args = parser.parse_args()
    commands = [[sys.executable, '-m', 'unittest', 'discover', '-s', 'tests', '-v']]
    if not args.unit_only:
        commands.extend([sys.executable, name] for name in (
            'tools/run_host_search_tests.py', 'tools/run_host_api_tests.py', 'tools/run_host_credentials_tests.py',
            'tools/run_host_oauth_tests.py',
            'tools/run_host_diagnostics_tests.py',
            'tools/run_host_disk_cache_tests.py',
            'tools/run_host_content_tests.py', 'tools/run_host_catalog_tests.py',
            'tools/run_host_prefetch_tests.py',
            'tools/run_host_queue_tests.py', 'tools/run_host_session_tests.py', 'tools/run_host_liked_tests.py', 'tools/run_host_selection_tests.py',
            'tools/run_host_download_tests.py',
            'tools/run_host_audio_tests.py', 'tools/run_host_library_tests.py',
            'tools/run_host_proxy_tests.py', 'tests/run_transport_integration.py',
            'tests/run_search_integration.py', 'tests/run_lyrics_integration.py'))
    for command in commands:
        print('\nRunning:', ' '.join(command), flush=True)
        subprocess.run(command, cwd=ROOT, check=True)
    print('\nSelected local suites passed. This run does not exercise UIKit, AVPlayer, iOS backgrounding or real Keychain.')


if __name__ == '__main__':
    main()
