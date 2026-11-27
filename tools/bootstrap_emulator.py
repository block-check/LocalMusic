#!/usr/bin/env python3
"""Prepare a pinned local LightTouch iPhone 3GS/iOS 6.1.6 test environment.

No system packages, FUSE, physical device, or user configuration writes.
Network commands require the caller's network authorization. Firmware is fetched
only from Apple's catalog URL and is never redistributed with the application.
"""
import argparse
from concurrent.futures import ThreadPoolExecutor, as_completed
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tarfile
import zipfile
import plistlib
from datetime import datetime, timezone

ROOT = Path(__file__).resolve().parents[1]
BASE = ROOT / 'toolchain/emulator'
DOWNLOADS = BASE / 'downloads'
VERSION = '0.0.15'
RELEASE = 'https://github.com/blake-lucas/LightTouch/releases/download/v' + VERSION + '/'
ASSETS = [
    ('LightTouch-v0.0.15-Linux-x86_64.AppImage', '305e64f5cc7b49d9895759e3f10c664379bc509692ac01e7d3b2e1b8879496ae'),
    ('LightTouch-v0.0.15-source.tar.gz', 'e3720727eac50aff68e3b02069b47a4f0a0b421ff9030389a3a1a9b183787552'),
]
APP = BASE / 'appimage-0.0.15'
SOURCE = BASE / 'source/LightTouch-v0.0.15'
CATALOG = SOURCE / 'Portable/firmware/firmware-catalog.json'
FIRMWARE_ID = 'n88ap-10B500'


def digest(path, algorithm='sha256'):
    h = hashlib.new(algorithm)
    with path.open('rb') as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b''):
            h.update(block)
    return h.hexdigest()


def download(url, path):
    subprocess.run(['curl', '--fail', '--location', '--connect-timeout', '15',
                    '--retry', '3', '--max-time', '600', url, '--output', str(path)], check=True)


def resources():
    DOWNLOADS.mkdir(parents=True, exist_ok=True)
    if shutil.disk_usage(BASE).free < 8 * 1024 ** 3:
        raise RuntimeError('At least 8 GiB free space is required for firmware preparation.')
    for name, expected in ASSETS:
        path = DOWNLOADS / name
        if not path.exists():
            download(RELEASE + name, path)
        if digest(path) != expected:
            raise RuntimeError('Unexpected release bytes: ' + name)
        print('Verified release', name, expected, flush=True)
    archive = DOWNLOADS / ASSETS[1][0]
    if not CATALOG.is_file():
        with tarfile.open(archive) as bundle:
            bundle.extractall(BASE / 'source', filter='data')
    image = DOWNLOADS / ASSETS[0][0]
    if not (APP / 'usr/lib/lighttouch/firmwarekit').is_file():
        image.chmod(0o755)
        offset = subprocess.check_output([str(image), '--appimage-offset'], text=True).strip()
        if not offset.isdigit():
            raise RuntimeError('Invalid AppImage offset')
        subprocess.run(['unsquashfs', '-no-progress', '-processors', '2', '-offset', offset,
                        '-dest', str(APP), str(image)], check=True)
    guest_pack = APP / 'usr/lib/lighttouch/guest-tools/armv7.itpack'
    if digest(guest_pack) != '9de1349f6c94efac3658e88930532efbc5a561dbe6565d67f7cf5f58a1d04f76':
        raise RuntimeError('Unexpected bundled ARMv7 guest tools')
    packages = json.loads((ROOT / 'tools/emulator_packages.json').read_text())
    debs = BASE / 'debs'; debs.mkdir(exist_ok=True)
    for item in packages:
        path = debs / item['file']
        if not path.is_file():
            subprocess.run(['apt-get', 'download', item['package'] + '=' + item['version']], cwd=debs, check=True)
        if digest(path) != item['sha256']:
            raise RuntimeError('Unexpected package bytes: ' + str(path))
        subprocess.run(['dpkg-deb', '--extract', str(path), str(BASE / 'deps')], check=True)
    print('Pinned emulator and local software-GL runtime ready.', flush=True)


def environment():
    env = dict(os.environ)
    deps = BASE / 'deps/usr/lib/x86_64-linux-gnu'
    env['LD_LIBRARY_PATH'] = str(deps) + ':' + str(APP / 'usr/lib')
    env['LTM_QEMU_DYLIB'] = str(APP / 'usr/lib/lighttouch/libqemu-arm.so')
    env['EGL_PLATFORM'] = 'surfaceless'
    env['LIBGL_ALWAYS_SOFTWARE'] = '1'
    env['GALLIUM_DRIVER'] = 'llvmpipe'
    env['LIBGL_DRIVERS_PATH'] = str(deps / 'dri')
    env['__EGL_VENDOR_LIBRARY_DIRS'] = str(BASE / 'deps/usr/share/glvnd/egl_vendor.d')
    env['__EGL_VENDOR_LIBRARY_FILENAMES'] = str(BASE / 'deps/usr/share/glvnd/egl_vendor.d/50_mesa.json')
    env['SDL_AUDIODRIVER'] = 'dummy'
    env['LIGHTTOUCH_DATA'] = str(BASE / 'data')
    for key, subdir in [('XDG_CONFIG_HOME', 'config'), ('XDG_CACHE_HOME', 'cache'),
                        ('XDG_DATA_HOME', 'data'), ('XDG_RUNTIME_DIR', 'runtime')]:
        path = BASE / subdir; path.mkdir(exist_ok=True); path.chmod(0o700)
        env[key] = str(path)
    return env


def firmware(parallel, firmware_id=FIRMWARE_ID):
    catalog = json.loads(CATALOG.read_text())
    entries = [item for value in catalog.values() if isinstance(value, list) for item in value
               if isinstance(item, dict) and item.get('id') == firmware_id]
    if len(entries) != 1:
        raise RuntimeError('Expected exactly one pinned firmware entry')
    entry = entries[0]; source = entry['source']
    if not source['url'].startswith('https://secure-appldnld.apple.com/'):
        raise RuntimeError('Firmware download must remain on the expected Apple origin')
    target = DOWNLOADS / source['url'].rsplit('/', 1)[1]
    if target.is_file() and target.stat().st_size == source['bytes'] and digest(target, 'sha1') == source['sha1']:
        print('Verified existing Apple firmware', target, flush=True); return target
    size = source['bytes']; chunk = 8 * 1024 * 1024
    parts = DOWNLOADS / (target.name + '.parts'); parts.mkdir(exist_ok=True)
    # Reuse completed portions of an interrupted sequential download. The final
    # SHA1+size check is mandatory and is followed by a recorded SHA256.
    if target.is_file():
        seed = min(target.stat().st_size // chunk * chunk, size // chunk * chunk)
        with target.open('rb') as stream:
            for start in range(0, seed, chunk):
                part = parts / str(start)
                data = stream.read(chunk)
                if not part.is_file() or part.stat().st_size != chunk:
                    part.write_bytes(data)
    ranges = [(start, min(size - 1, start + chunk - 1)) for start in range(0, size, chunk)]
    def fetch(pair):
        start, end = pair; path = parts / str(start); count = end - start + 1
        if not path.is_file() or path.stat().st_size != count:
            temporary = path.with_suffix('.part')
            subprocess.run(['curl', '--silent', '--show-error', '--fail', '--location',
                            '--range', '%d-%d' % (start, end), '--max-filesize', str(count),
                            '--connect-timeout', '15', '--max-time', '240', '--retry', '3',
                            source['url'], '--output', str(temporary)], check=True)
            if temporary.stat().st_size != count:
                raise RuntimeError('Truncated firmware range: %d' % start)
            temporary.replace(path)
        return start
    with ThreadPoolExecutor(max_workers=parallel) as pool:
        for completed, future in enumerate(as_completed([pool.submit(fetch, r) for r in ranges]), 1):
            future.result()
            print('Firmware parts %d/%d' % (completed, len(ranges)), flush=True)
    assembled = target.with_suffix('.assembled')
    with assembled.open('wb') as output:
        for start, end in ranges:
            with (parts / str(start)).open('rb') as part:
                shutil.copyfileobj(part, output)
    if assembled.stat().st_size != size or digest(assembled, 'sha1') != source['sha1']:
        raise RuntimeError('Apple firmware catalog size/SHA1 verification failed')
    assembled.replace(target)
    metadata = {'firmware_id': firmware_id, 'url': source['url'], 'bytes': size,
                'catalog_sha1': source['sha1'], 'downloaded_sha256': digest(target)}
    (DOWNLOADS / ('firmware-verified-' + firmware_id + '.json')).write_text(json.dumps(metadata, indent=2) + '\n')
    if firmware_id == FIRMWARE_ID:
        (DOWNLOADS / 'firmware-verified.json').write_text(json.dumps(metadata, indent=2) + '\n')
    print('Verified Apple firmware:', json.dumps(metadata), flush=True)
    return target


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--firmware', action='store_true')
    parser.add_argument('--device-id', choices=['n88ap-10B500','n81ap-10B500'], default=FIRMWARE_ID)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument('--prepare', action='store_true')
    mode.add_argument('--stage-volumes', action='store_true', help='Offline volumes only: never boot a guest, create a keybag, seal or write a device lock')
    parser.add_argument('--extended-deadline', action='store_true', help='Use the separately source-built, hash-recorded 3600-second host deadline')
    parser.add_argument('--parallel', type=int, choices=range(1, 9), default=6)
    parser.add_argument('--ipa', type=Path, action='append', default=[], help='Optional own application IPA to preinstall in the guest')
    args = parser.parse_args()
    resources()
    kit = APP / 'usr/lib/lighttouch/firmwarekit'
    if args.extended_deadline:
        metadata = json.loads((BASE / 'firmwarekit-timeout3600.json').read_text())
        kit = BASE / 'firmwarekit-timeout3600'
        if metadata['deadline_seconds'] != 3600 or digest(kit) != metadata['firmwarekit_sha256']:
            raise RuntimeError('Source-built firmwarekit provenance/hash mismatch')
    if not args.stage_volumes:
        subprocess.run([str(kit), 'oneshot', '{"mode":{"machines":{}}}'], env=environment(), check=True)
    if args.firmware or args.prepare or args.stage_volumes:
        ipsw = firmware(args.parallel, args.device_id)
        if args.prepare or args.stage_volumes:
            if not args.stage_volumes:
                subprocess.run([sys.executable, str(ROOT / 'tools/probe_emulator_egl.py')], check=True)
            prepared = BASE / ('staged' if args.stage_volumes else 'prepared') / args.device_id
            completion_file = prepared / ('fit.json' if args.stage_volumes else 'device.lock.json')
            if completion_file.is_file():
                print('Completed output already exists; not overwriting:', prepared, flush=True)
                return
            command = [str(kit), 'create', '--catalog', str(CATALOG), '--id', args.device_id,
                       '--ipsw', str(ipsw), '--out', str(prepared),
                       '--guest-tools', str(APP / 'usr/lib/lighttouch/guest-tools'),
                       '--cache', str(BASE / 'firmware-cache'), '--skip-setup', '--language', 'en']
            if args.stage_volumes:
                command.extend(['--stop-after', 'volumes'])
            inputs = []
            for ipa in args.ipa:
                ipa = ipa.resolve(strict=True)
                command.extend(['--ipa', str(ipa)])
                with zipfile.ZipFile(ipa) as bundle:
                    infos = [n for n in bundle.namelist() if n.startswith('Payload/') and n.endswith('.app/Info.plist') and n.count('/') == 2]
                    if len(infos) != 1:
                        raise ValueError('Expected exactly one application Info.plist: ' + str(ipa))
                    info = plistlib.loads(bundle.read(infos[0]))
                inputs.append({'path': str(ipa.relative_to(ROOT)), 'sha256': digest(ipa),
                               'size': ipa.stat().st_size, 'bundle_identifier': info['CFBundleIdentifier'],
                               'version': info.get('CFBundleShortVersionString', info.get('CFBundleVersion'))})
            manifest_path = BASE / (('staging-inputs-' if args.stage_volumes else 'preparation-inputs-') + args.device_id + '.json')
            manifest = {'device_id': args.device_id, 'started_utc': datetime.now(timezone.utc).isoformat(),
                        'firmwarekit_sha256': digest(kit), 'host_deadline_seconds': 3600 if args.extended_deadline else 900,
                        'ipsw_sha256': digest(ipsw), 'installed_ipas': inputs,
                        'mode': 'OFFLINE_VOLUMES_NO_GUEST_BOOT' if args.stage_volumes else 'FULL_PREPARATION',
                        'status': 'PREPARING_NOT_READY'}
            manifest_path.write_text(json.dumps(manifest, indent=2) + '\n')
            print('Preparation input manifest:', manifest_path, flush=True)
            print('Staging volumes only; no guest is booted.' if args.stage_volumes else 'Preparing emulated device; no physical phone is contacted.', flush=True)
            result = subprocess.run(command, env=environment())
            manifest['exit_code'] = result.returncode
            manifest['finished_utc'] = datetime.now(timezone.utc).isoformat()
            lock = prepared / 'device.lock.json'
            if args.stage_volumes:
                manifest['status'] = 'STAGED_VOLUMES_NOT_BOOTED' if result.returncode == 0 and completion_file.is_file() and not lock.exists() else 'FAILED_NOT_READY'
                if completion_file.is_file():
                    manifest['fit_sha256'] = digest(completion_file)
            else:
                manifest['status'] = 'DONE' if result.returncode == 0 and lock.is_file() else 'FAILED_NOT_READY'
            if manifest['status'] == 'DONE':
                manifest['device_lock_sha256'] = digest(lock)
            manifest_path.write_text(json.dumps(manifest, indent=2) + '\n')
            result.check_returncode()
            if manifest['status'] not in ('DONE', 'STAGED_VOLUMES_NOT_BOOTED'):
                raise RuntimeError('firmwarekit exited without the required completion artifact')


if __name__ == '__main__':
    main()
