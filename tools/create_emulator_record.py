#!/usr/bin/env python3
"""Copy an immutable prepared base into an isolated LightTouch v0.0.15 record.

Never moves or modifies the supplied prepared base. Never resets an existing
record/state. Run only after firmwarekit reported done and exited successfully.
"""
import argparse
import hashlib
import json
from pathlib import Path
import re
import shutil
import subprocess
import tempfile

from bootstrap_emulator import BASE, APP, FIRMWARE_ID, environment


def sha256(path):
    h = hashlib.sha256()
    with path.open('rb') as stream:
        for b in iter(lambda: stream.read(1024 * 1024), b''):
            h.update(b)
    return h.hexdigest()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--base', type=Path, default=BASE / 'prepared' / FIRMWARE_ID)
    parser.add_argument('--id', default='localmusic-ios6')
    parser.add_argument('--name', help='Display name; defaults to the prepared board and iOS version')
    args = parser.parse_args()
    if not re.fullmatch(r'[A-Za-z0-9_-]{1,63}', args.id):
        raise ValueError('Invalid record identifier')
    base = args.base.resolve(strict=True)
    lock_path = base / 'device.lock.json'
    lock = json.loads(lock_path.read_text())
    if lock.get('board') not in ('n88ap', 'n81ap') or lock.get('build') != '10B500':
        raise ValueError('Expected a prepared iPhone 3GS or iPod touch4 iOS6.1.6 base')
    display_name = args.name or ('LocalMusic ' + ('iPhone 3GS' if lock['board'] == 'n88ap' else 'iPod touch4') + ' iOS6.1.6')
    for entry in base.rglob('*'):
        if entry.is_symlink():
            raise RuntimeError('Prepared base must not contain host symlinks: ' + str(entry))
    checksum = sha256(lock_path)
    library = BASE / 'data/library'
    records = library / 'records'; records.mkdir(parents=True, exist_ok=True)
    target = records / args.id
    if target.is_symlink():
        raise RuntimeError('Record must not be a symlink')
    if target.exists():
        metadata = json.loads((target / 'record.json').read_text())
        if metadata.get('base_sha256') != checksum:
            raise RuntimeError('Existing record has a different base; use a new --id')
        print('Existing record preserved:', target)
    else:
        stage = Path(tempfile.mkdtemp(prefix='.localmusic-record-', dir=records))
        (stage / 'base').mkdir(); (stage / 'state').mkdir(); (stage / 'assets').mkdir()
        # reflink when supported; otherwise preserve sparse zero ranges. Do not
        # use symlinks/hardlinks for an immutable base shared with another run.
        subprocess.run(['cp', '-a', '--reflink=auto', '--sparse=always',
                        str(base) + '/.', str(stage / 'base')], check=True)
        if sha256(stage / 'base/device.lock.json') != checksum:
            raise RuntimeError('Prepared base changed during copy')
        guest = APP / 'usr/lib/lighttouch/guest-tools/armv7.itpack'
        shutil.copy2(guest, stage / 'assets/guest.itpack')
        metadata = {'schema': 1, 'id': args.id, 'name': display_name,
                    'board': lock['board'], 'build': lock['build'],
                    'base_sha256': checksum, 'guest_package_sha256': sha256(guest)}
        (stage / 'record.json').write_text(json.dumps(metadata, indent=2) + '\n')
        stage.rename(target)
        print('Created independent record:', target)
    selected = library / 'selected'
    if not selected.exists():
        selected.write_text(args.id)
    subprocess.run([str(APP / 'usr/bin/lighttouch'), 'list'], env=environment(), check=True)
    print('Not booted. Use a single runtime for this record/state at a time.')


if __name__ == '__main__':
    main()
