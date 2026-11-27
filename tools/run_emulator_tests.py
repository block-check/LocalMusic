#!/usr/bin/env python3
"""Execute signed iOS contract tests in a prepared n88 iOS 6.1.6 guest.

The default requires sealed FirmwareKit output and separate writable state.
Explicit --experimental-unsealed uses a verified disposable copy of the
authorized failed preparation, always classified UNSEALED_NOT_QUALIFIED.
No account credentials, SSH, original application, or physical device involved.
"""
import argparse
import base64
from datetime import datetime, timezone
import hashlib
import json
import os
import plistlib
import secrets
from pathlib import Path
import shutil
import socket
import subprocess
import struct
import time

from bootstrap_emulator import ROOT, APP, environment


class QMP:
    def __init__(self, path, process, deadline):
        self.socket = socket.socket(socket.AF_UNIX)
        while True:
            try:
                self.socket.connect(str(path))
                break
            except (FileNotFoundError, ConnectionRefusedError):
                if process.poll() is not None or time.monotonic() > deadline:
                    raise RuntimeError('QMP socket unavailable; inspect emulator stderr')
                time.sleep(.2)
        self.socket.settimeout(30)
        self.reader = self.socket.makefile('rb')
        # Agent results can survive a QMP client reconnect. A new positive
        # random ID range prevents accepting an earlier session's result.
        self.counter = (1 << 29) + secrets.randbelow(1 << 29)
        self.orphan_results = {}
        greeting = self.read()
        if 'QMP' not in greeting:
            raise RuntimeError('Unexpected QMP greeting: ' + repr(greeting))
        self.call('qmp_capabilities')

    def read(self):
        line = self.reader.readline()
        if not line:
            raise RuntimeError('QMP closed')
        return json.loads(line)

    def call(self, execute, arguments=None):
        self.counter += 1
        request = {'execute': execute, 'id': self.counter}
        if arguments is not None:
            request['arguments'] = arguments
        self.socket.sendall(json.dumps(request).encode() + b'\n')
        while True:
            response = self.read()
            if response.get('id') == self.counter:
                if 'error' in response:
                    raise RuntimeError('QMP ' + execute + ': ' + repr(response['error']))
                return response.get('return')

    def property(self, name):
        return self.call('qom-get', {'path': '/machine', 'property': name})

    def agent(self, operation, arguments='', body=b'', timeout=65):
        ident = self.submit_agent(operation, arguments, body)
        self.pending_agent = {'id': ident, 'operation': operation}
        budget = max(timeout, getattr(self, 'rpc_timeout', 600))
        print('Guest RPC', operation, ident, 'budget', budget, flush=True)
        answer = self.wait_agent(ident, timeout=budget, cancel_on_timeout=False,
                                 on_wait=lambda state: print('Guest RPC', operation, ident, 'agent', state, flush=True))
        self.pending_agent = None
        return answer

    def submit_agent(self, operation, arguments='', body=b''):
        self.counter += 1
        ident = str(self.counter)
        value = ident + ' ' + operation + ' ' + arguments + '\n' + base64.b64encode(body).decode()
        self.call('qom-set', {'path': '/machine', 'property': 'agent-request', 'value': value})
        return ident

    def wait_agent(self, ident, timeout=65, cancel_on_timeout=True, on_wait=None):
        if ident in self.orphan_results:
            return self.orphan_results.pop(ident)
        deadline = time.monotonic() + timeout
        progress = 0
        while time.monotonic() < deadline:
            result = self.property('agent-result') or ''
            head, _, encoded = result.partition('\n')
            parts = head.split()
            if len(parts) == 2:
                answer = int(parts[1]), base64.b64decode(encoded)
                if parts[0] == ident:
                    return answer
                self.orphan_results[parts[0]] = answer
            if on_wait and time.monotonic() - progress >= 10:
                on_wait(self.property('agent-status'))
                progress = time.monotonic()
            time.sleep(.15)
        if cancel_on_timeout:
            self.call('qom-set', {'path': '/machine', 'property': 'agent-cancel', 'value': ident})
        raise TimeoutError('Guest agent request timed out: ' + ident)


def escaped(value):
    return str(value).replace(',', ',,')


def sparse_content_digest(path):
    """SHA256 of a canonical sparse byte stream; not a conventional file SHA.

    Header identifies version, file size and 1MiB block size. Each nonzero block
    contributes its fixed-width index and complete bytes; missing blocks mean
    exactly zero. SEEK_DATA is only an optimization: allocation boundaries do
    not enter the digest, so sparse and dense copies of identical bytes match.
    """
    block = 1024 * 1024
    size = path.stat().st_size
    digest = hashlib.sha256(b'LocalMusic canonical sparse content v1\0' + struct.pack('>QQ', size, block))
    with path.open('rb') as stream:
        positions = set()
        try:
            cursor = 0
            while cursor < size:
                try:
                    data = os.lseek(stream.fileno(), cursor, os.SEEK_DATA)
                except OSError as error:
                    if error.errno == 6:  # ENXIO: no further data extent.
                        break
                    raise
                hole = min(size, os.lseek(stream.fileno(), data, os.SEEK_HOLE))
                positions.update(range(data // block, (hole + block - 1) // block))
                cursor = max(hole, data + 1)
        except (OSError, AttributeError):
            positions = range((size + block - 1) // block)
        for index in sorted(positions):
            stream.seek(index * block)
            payload = stream.read(min(block, size - index * block))
            if payload.strip(b'\0'):
                digest.update(struct.pack('>Q', index))
                digest.update(payload)
    return digest.hexdigest()


def experimental_copy(source):
    """Explicit disposable experiment; never creates or pretends to have a lock."""
    source = source.resolve()
    expected = ROOT / 'toolchain/emulator/prepared/n88ap-10B500-failed-attempt-2'
    if source != expected.resolve() or not source.is_dir() or (source / 'device.lock.json').exists():
        raise RuntimeError('Experimental input must be the explicitly authorized failed attempt 2, not a sealed image')
    for proc in Path('/proc').iterdir():
        if not proc.name.isdigit():
            continue
        try:
            args = (proc / 'cmdline').read_bytes().rstrip(b'\0').split(b'\0')
        except OSError:
            continue
        if not args:
            continue
        binary = Path(args[0].decode(errors='replace')).name
        if ((binary == 'firmwarekit' and (b'oneshot' in args or b'create' in args)) or
            binary in {'qemu-system-arm', 'qemu-arm'} or
            (binary == 'lighttouch' and (b'worker' in args or b'run' in args))):
            raise RuntimeError('Another emulator/preparation writer is active; experimental copy refused')
    directory = ROOT / 'build/emulator-experimental'
    base = directory / 'base'
    if base.exists():
        raise RuntimeError('Experimental disposable base already exists; preserve/inspect the previous experiment before retry')
    base.mkdir(parents=True)
    directory.chmod(0o700)
    def digest(path):
        with path.open('rb') as stream:
            return hashlib.file_digest(stream, 'sha256').hexdigest()
    hashes = {}
    for name in ['identity.json', 'kboot.bin', 'nor.bin', 'nand']:
        path = source / name
        if not path.exists() or path.is_symlink():
            raise RuntimeError('Missing/unsafe experimental source: ' + name)
        subprocess.run(['cp', '--reflink=auto', '--sparse=always', '-a', str(path), str(base / name)], check=True)
        files = sorted(path.rglob('*')) if path.is_dir() else [path]
        for original in files:
            if original.is_symlink():
                raise RuntimeError('Experimental source may not contain symlinks')
            if not original.is_file():
                continue
            relative = original.relative_to(source)
            print('Hashing experimental snapshot:', relative, flush=True)
            sparse = relative.parts[0] == 'nand' and original.suffix == '.pages'
            hash_function = sparse_content_digest if sparse else digest
            before, copied = hash_function(original), hash_function(base / relative)
            if before != copied:
                raise RuntimeError('Experimental snapshot hash mismatch: ' + str(relative))
            hashes[str(relative)] = {'sha256': before, 'copy_sha256': copied, 'bytes': original.stat().st_size,
                'hash_input_format': 'canonical-sparse-content-v1-1MiB' if sparse else 'ordinary-file-bytes'}
    provenance = {'classification': 'UNSEALED_NOT_QUALIFIED', 'source': str(source), 'copy': str(base),
                  'source_attempt': 2, 'no_device_lock_created': True, 'files': hashes,
                  'copy_utc': datetime.now(timezone.utc).isoformat()}
    (directory / 'provenance.json').write_text(json.dumps(provenance, indent=2) + '\n')
    return base, provenance


def smoke_report_path(qmp, bundle):
    # Stock iOS 6 MobileInstallation cache gives USB-installed containers.
    status, cache = qmp.agent('get', '/var/mobile/Library/Caches/com.apple.mobile.installation.plist')
    if status == 0:
        try:
            app = plistlib.loads(cache).get('User', {}).get(bundle, {})
            container = app.get('Container')
            if not container and app.get('Path'):
                container = str(Path(app['Path']).parent)
            if isinstance(container, str) and container.startswith(('/var/mobile/Applications/', '/private/var/mobile/Applications/')):
                return container + '/Documents/runtime-smoke.json'
        except (ValueError, TypeError, AttributeError):
            pass
    # FirmwareKit preinstall.rs::container_uuid; same deterministic derivation.
    value = hashlib.sha256(('lighttouch preinstalled app ' + bundle).encode()).hexdigest().upper()
    uuid = '-'.join([value[:8], value[8:12], value[12:16], value[16:20], value[20:32]])
    return '/private/var/mobile/Applications/' + uuid + '/Documents/runtime-smoke.json'


def run_native_tests(qmp, report, save, suites=None):
    if report.get('tests'):
        report.setdefault('native_history', []).append({'recorded_utc': datetime.now(timezone.utc).isoformat(),
                                                        'tests': report['tests']})
        report['tests'] = []
    paths = sorted((ROOT / 'build/ios-contract-tests').glob('*/LocalMusic*Tests'))
    if len(paths) != 7:
        raise RuntimeError('Expected seven signed contract binaries, found ' + str(len(paths)))
    crypto = ROOT / 'build/ios-crypto-tests/LocalMusicCryptoTests'
    if crypto.is_file() and (crypto.parent / 'manifest.json').is_file():
        paths.append(crypto)
    if suites:
        available = {path.parent.name if path != crypto else 'crypto' for path in paths}
        unknown = set(suites) - available
        if unknown:
            raise RuntimeError('Unknown native suites: ' + ', '.join(sorted(unknown)))
        paths = [path for path in paths if (path.parent.name if path != crypto else 'crypto') in suites]
    for path in paths:
        payload = path.read_bytes()
        manifest = json.loads((path.parent / 'manifest.json').read_text())
        digest = hashlib.sha256(payload).hexdigest()
        is_crypto = path == crypto
        if manifest.get('sha256') != digest or (not is_crypto and manifest.get('architecture') != 'armv7'):
            raise RuntimeError('Signed binary does not match ARMv7 build manifest: ' + path.name)
        sources = manifest.get('source_sha256')
        if not is_crypto and not isinstance(sources, dict):
            raise RuntimeError('Native fixture lacks source hashes; rebuild it: ' + path.name)
        for relative, expected in (sources or {}).items():
            source = ROOT / relative
            if not source.is_file() or hashlib.sha256(source.read_bytes()).hexdigest() != expected:
                raise RuntimeError('Native fixture source changed; rebuild it: ' + str(relative))
        started = time.monotonic()
        started_utc = datetime.now(timezone.utc).isoformat()
        guest_path = '/var/tmp/' + path.name
        for offset in range(0, len(payload), 128 * 1024):
            chunk = payload[offset:offset + 128 * 1024]
            final = int(offset + len(chunk) == len(payload))
            status, output = qmp.agent('putpart', f'{offset} {final} 755 {guest_path}', chunk)
            if status:
                raise RuntimeError('Guest transfer failed: ' + str(status) + ' ' + output.decode(errors='replace'))
        status, output = qmp.agent('spawn', body=guest_path.encode() + b'\0', timeout=120 if is_crypto else 65)
        item = {'name': path.name, 'sha256': digest, 'kind': 'crypto' if is_crypto else 'foundation',
                'status': status, 'output': output.decode(errors='replace'),
                'source_sha256': sources or {}, 'started_utc': started_utc,
                'host_elapsed_seconds': round(time.monotonic() - started, 3),
                'fixture_limitations': [line for line in manifest.get('limitations', [])
                                        if not line.startswith('Not executed on')]}
        report['tests'].append(item)
        save()
        print(path.name, 'exit', status, item['output'], flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--prepared', type=Path, default=ROOT / 'toolchain/emulator/prepared/n88ap-10B500')
    parser.add_argument('--boot-seconds', type=int, default=900)
    parser.add_argument('--wait-prepared', type=int, default=0,
                        help='Wait this many seconds for the final sealed device.lock.json before starting')
    parser.add_argument('--bundle', default='org.localmusic.legacy')
    parser.add_argument('--skip-tests', action='store_true')
    parser.add_argument('--rpc-timeout', type=int, default=600, help='Minimum per-RPC host budget; timeouts never cancel guest work')
    parser.add_argument('--suite', action='append', choices=['api', 'audio', 'catalog', 'content', 'download', 'library', 'queue', 'crypto'], help='Run only this native suite; repeat for several suites')
    parser.add_argument('--smoke-bundle', help='Also launch the installed UIKit smoke app and retrieve its fixture report')
    parser.add_argument('--smoke-seconds', type=int, default=180)
    parser.add_argument('--keep-running', action='store_true', default=True,
                        help='Keep the guest running after success, failure or timeout (the persistent default)')
    parser.add_argument('--experimental-unsealed', type=Path, metavar='FAILED_ATTEMPT_2',
                        help='Explicitly run a disposable snapshot without asserting successful firmware preparation')
    args = parser.parse_args()
    experimental = args.experimental_unsealed is not None
    provenance = None
    if experimental:
        prepared, provenance = experimental_copy(args.experimental_unsealed)
    else:
        prepared = args.prepared.resolve()
    lock_path = prepared / 'device.lock.json'
    wait_deadline = time.monotonic() + args.wait_prepared
    while not lock_path.is_file() and time.monotonic() < wait_deadline:
        print('Waiting for sealed FirmwareKit output:', lock_path, flush=True)
        time.sleep(min(15, max(0, wait_deadline - time.monotonic())))
    if not lock_path.is_file() and not experimental:
        parser.error('Preparation is not sealed: device.lock.json missing. Wait for FirmwareKit Done/exit0.')
    lock = (json.loads(lock_path.read_text()) if not experimental else
            {'board': 'n88ap', 'build': '10B500', 'product_version': '6.1.6', 'machine': {}})
    if lock.get('board') != 'n88ap' or lock.get('build') != '10B500':
        parser.error('Expected exact iPhone 3GS n88ap iOS6.1.6/10B500')
    state = ROOT / ('build/emulator-experimental/state' if experimental else 'build/emulator-state')
    state.mkdir(parents=True, exist_ok=True)
    state.chmod(0o700)
    (state / 'nand').mkdir(exist_ok=True)
    nor = state / 'nor.bin'
    if not nor.exists():
        shutil.copy2(prepared / 'nor.bin', nor)
    identity = json.loads((prepared / 'identity.json').read_text())
    if experimental and identity.get('imei'):
        lock['machine']['imei'] = identity['imei']  # k48_recipe::machine_options for n88.
    machine = 'n88,kboot=' + escaped(prepared / 'kboot.bin')
    machine += ',nand=' + escaped(prepared / 'nand')
    machine += ',nand-overlay=' + escaped(state / 'nand') + ',nor-rw=' + escaped(nor)
    machine += ',die-id=' + ':'.join(identity['die-id']) + ',baseband=on,wifi=off'
    for key, value in sorted(lock.get('machine', {}).items()):
        if key not in {'wifi-mac', 'bt-mac', 'ecid', 'aes-uid', 'rtc-epoch', 'imei'}:
            raise RuntimeError('Unsupported lock machine property: ' + key)
        if isinstance(value, bool):
            value = 'on' if value else 'off'
        machine += ',' + key + '=' + escaped(value)
    qmp_path = state / 'qmp.sock'
    if qmp_path.exists():
        raise RuntimeError('QMP socket exists; refuse concurrent session. Verify old process exited before removing it.')
    command = [str(APP / 'usr/lib/lighttouch/firmwarekit'), 'oneshot', 'LightTouch',
               '-M', machine, '-accel', 'tcg,cross-page-chain=on,indirect-cache=on',
               '-display', 'none', '-monitor', 'none', '-no-reboot', '-audio', 'driver=none',
               '-serial', 'file:' + str(state / 'serial.log'),
               '-qmp', 'unix:' + str(qmp_path) + ',server=on,wait=off']
    report = {'started_utc': datetime.now(timezone.utc).isoformat(),
              'prepared': str(prepared), 'lock_sha256': None if experimental else hashlib.sha256(lock_path.read_bytes()).hexdigest(),
              'qualification': 'UNSEALED_NOT_QUALIFIED' if experimental else 'SEALED', 'provenance': provenance,
              'device': {k: lock.get(k) for k in ('board', 'build', 'product_version')},
              'booted': False, 'tests': [], 'passed': False, 'command': command}
    report_path = ROOT / ('build/emulator-experimental-report.json' if experimental else 'build/emulator-report.json')
    def save():
        report_path.write_text(json.dumps(report, indent=2, ensure_ascii=False) + '\n')
    save()
    stdout = (state / 'stdout.log').open('wb')
    stderr = (state / 'stderr.log').open('wb')
    env = environment()
    env['IT_TVOUT_READY'] = '1'  # Same headless one-shot setting as FirmwareKit's preparer.
    env.pop('LT_ONESHOT_STDIN', None)  # Parent/terminal EOF must not shut down an expensive guest.
    process = subprocess.Popen(command, env=env, stdout=stdout, stderr=stderr, start_new_session=True)
    print('Started', 'UNSEALED EXPERIMENTAL' if experimental else 'sealed',
          'n88 guest; waiting up to', args.boot_seconds, 'seconds for agent. Logs:', state, flush=True)
    qmp = None
    try:
        deadline = time.monotonic() + args.boot_seconds
        qmp = QMP(qmp_path, process, deadline)
        qmp.rpc_timeout = max(1, args.rpc_timeout)
        last_progress = 0
        while time.monotonic() < deadline:
            if process.poll() is not None:
                raise RuntimeError('Emulator exited during boot: ' + str(process.returncode))
            status = qmp.property('agent-status')
            if time.monotonic() - last_progress >= 15:
                print('Guest agent state:', status, flush=True)
                last_progress = time.monotonic()
            if status == 'alive':
                ping_status, ping = qmp.agent('ping', timeout=20)
                if ping_status == 0:
                    report['agent'] = ping.decode(errors='replace')
                    report['booted'] = True
                    break
            time.sleep(1)
        if not report['booted']:
            raise TimeoutError('No live guest agent within boot budget')
        save()
        print('Guest agent:', report['agent'].strip(), flush=True)
        if not args.skip_tests:
            run_native_tests(qmp, report, save, args.suite)
        if experimental:
            foundation = [test for test in report['tests'] if test['kind'] == 'foundation']
            crypto_tests = [test for test in report['tests'] if test['kind'] == 'crypto']
            report['contract_tests_passed'] = len(foundation) == 7 and all(test['status'] == 0 for test in foundation)
            report['crypto_tests_passed'] = bool(crypto_tests) and all(test['status'] == 0 for test in crypto_tests)
            report['native_result_status'] = ('NATIVE_EXPERIMENTAL_PASSED' if report['contract_tests_passed'] and
                                              report['crypto_tests_passed'] else 'NATIVE_EXPERIMENTAL_FAILED')
            try:
                qmp.call('screendump', {'filename': str(state / 'screen.ppm')})
            except RuntimeError as error:
                report['screenshot_error'] = str(error)
            # Explicit nonzero qualification result even when native assertions pass.
            # Experimental userland execution does not certify preparation/UI readiness.
            return 2
        status, output = qmp.agent('launch', args.bundle, timeout=35)
        report['launch'] = {'bundle': args.bundle, 'status': status, 'output': output.decode(errors='replace')}
        time.sleep(8)
        status, output = qmp.agent('frontmost', timeout=15)
        report['frontmost'] = {'status': status, 'output': output.decode(errors='replace')}
        report['application_launch_passed'] = (report['launch']['status'] == 0 and status == 0
                                               and args.bundle in report['frontmost']['output'])
        try:
            qmp.call('screendump', {'filename': str(state / 'screen.ppm')})
            report['screenshot'] = str(state / 'screen.ppm')
        except RuntimeError as error:
            report['screenshot_error'] = str(error)
        foundation = [test for test in report['tests'] if test['kind'] == 'foundation']
        report['contract_tests_passed'] = len(foundation) == 7 and all(t['status'] == 0 for t in foundation)
        crypto_tests = [test for test in report['tests'] if test['kind'] == 'crypto']
        if crypto_tests:
            report['crypto_tests_passed'] = all(test['status'] == 0 for test in crypto_tests)
        report['passed'] = report['contract_tests_passed'] and report['application_launch_passed']
        if crypto_tests:
            report['passed'] = report['passed'] and report['crypto_tests_passed']
        if args.smoke_bundle:
            status, output = qmp.agent('launch', args.smoke_bundle, timeout=35)
            report['smoke_launch'] = {'status': status, 'output': output.decode(errors='replace')}
            if status == 0:
                guest_report = smoke_report_path(qmp, args.smoke_bundle)
                smoke_deadline = time.monotonic() + args.smoke_seconds
                checks = ['keychain_store', 'keychain_read', 'keychain_delete', 'proxy_started',
                          'audio_session', 'progressive_observed', 'seek_completed', 'seek_observed', 'artwork_loaded']
                while time.monotonic() < smoke_deadline:
                    status, data = qmp.agent('get', guest_report, timeout=15)
                    if status == 0:
                        try:
                            smoke = json.loads(data)
                            report['runtime_smoke'] = smoke
                            (state / 'runtime-smoke.json').write_bytes(data)
                            report['runtime_smoke_passed'] = (all(smoke.get(key) is True for key in checks)
                                and smoke.get('range_requests', 0) > 0 and smoke.get('fixture_errors', 0) == 0
                                and 'player_error_code' not in smoke)
                            save()
                            if report['runtime_smoke_passed'] or 'player_error_code' in smoke:
                                break
                        except (ValueError, TypeError):
                            pass
                    time.sleep(2)
                try:
                    qmp.call('screendump', {'filename': str(state / 'smoke-screen.ppm')})
                except RuntimeError as error:
                    report['smoke_screenshot_error'] = str(error)
            report['passed'] = report['passed'] and report.get('runtime_smoke_passed', False)
    except Exception as error:
        report['error'] = str(error)
        print('Emulator test failure:', error, flush=True)
    finally:
        # Test outcome and VM lifecycle are independent. Never send halt,
        # terminate, kill, pause or reset here, including exception paths.
        alive = process.poll() is None
        report['engine_pid'] = process.pid
        report['guest_kept_running'] = alive
        report['keep_running'] = True
        report['emulator_exit'] = process.returncode
        report['clean_shutdown'] = None
        if alive:
            try:
                start = Path('/proc/' + str(process.pid) + '/stat').read_text().split(') ', 1)[1].split()[19]
                handoff = {'engine_pid': process.pid, 'engine_start_stat': start, 'qmp': str(qmp_path),
                           'serial': str(state / 'serial.log'), 'report': str(report_path), 'keep_running': True,
                           'qualification': report['qualification']}
                (state / 'live-handoff.json').write_text(json.dumps(handoff, indent=2) + '\n')
                report['live_handoff'] = str(state / 'live-handoff.json')
            except (OSError, IndexError):
                report['guest_kept_running'] = False
                report['emulator_exit'] = process.poll()
        stdout.close(); stderr.close()
        if qmp:
            qmp.reader.close(); qmp.socket.close()
        save()
    return 0 if report['passed'] else 1


if __name__ == '__main__':
    raise SystemExit(main())
