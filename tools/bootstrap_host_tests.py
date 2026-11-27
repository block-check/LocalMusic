#!/usr/bin/env python3
"""Fetch pinned Ubuntu Noble test dependencies locally; never install packages."""
import hashlib
import json
from pathlib import Path
import subprocess

ROOT = Path(__file__).resolve().parents[1]
HOST = ROOT / 'toolchain/host'
DOWNLOADS = HOST / 'downloads'


def main():
    DOWNLOADS.mkdir(parents=True, exist_ok=True)
    packages = json.loads((ROOT / 'tools/host_packages.json').read_text())
    for item in packages:
        file = DOWNLOADS / item['file']
        if not file.is_file():
            subprocess.run(['apt-get', 'download', item['package'] + '=' + item['version']],
                           cwd=DOWNLOADS, check=True)
        if hashlib.sha256(file.read_bytes()).hexdigest() != item['sha256']:
            raise ValueError('Unexpected package bytes: ' + str(file))
        subprocess.run(['dpkg-deb', '--extract', str(file), str(HOST)], check=True)
        print('Verified and extracted', item['package'], item['version'], flush=True)
    print('GNUstep host test dependencies prepared locally in', HOST)


if __name__ == '__main__':
    main()
