#!/usr/bin/env python3
"""Attach to the SAME live guest, run native fixtures, and leave iOS running.

Never creates a QEMU process or sends a guest shutdown/host process signal.
The old supervisor must relinquish QMP before this command is started.
"""
import argparse
from datetime import datetime, timezone
import json
from pathlib import Path
import time

from run_emulator_tests import QMP, ROOT, run_native_tests


class LiveEngine:
    def __init__(self, pid, start):
        self.pid, self.start = pid, str(start)

    def poll(self):
        try:
            fields = Path('/proc/' + str(self.pid) + '/stat').read_text().split(') ', 1)[1].split()
            return None if fields[19] == self.start and fields[0] not in ['Z', 'X'] else -1
        except (OSError, IndexError):
            return -1


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--handoff', type=Path, default=ROOT / 'build/emulator-experimental/live-handoff.json')
    parser.add_argument('--wait-seconds', type=int, default=900)
    parser.add_argument('--skip-tests', action='store_true')
    parser.add_argument('--rpc-timeout', type=int, default=600, help='Minimum per-RPC host budget; no timeout cancellation')
    parser.add_argument('--suite', action='append', choices=['api', 'audio', 'catalog', 'content', 'download', 'library', 'queue', 'crypto'], help='Native suite to run; repeat to select several')
    parser.add_argument('--skip-seal-stop', action='store_true', help='Previously attempted; avoid repeating launchctl before remaining suites')
    args = parser.parse_args()
    handoff = json.loads(args.handoff.read_text())
    engine = LiveEngine(int(handoff['engine_pid']), handoff['engine_start_stat'])
    if engine.poll() is not None:
        raise RuntimeError('Recorded engine PID is not the same live process; refuse replacement/reboot')
    report_path = Path(handoff.get('report', str(ROOT / 'build/emulator-experimental-report.json')))
    report = json.loads(report_path.read_text())
    experimental = report.get('qualification') != 'SEALED'
    report.update(engine_pid=engine.pid, keep_running=True, passed=False,
                  live_attach_utc=datetime.now(timezone.utc).isoformat())
    def save():
        report_path.write_text(json.dumps(report, indent=2, ensure_ascii=False) + '\n')
    save()
    qmp = None
    try:
        deadline = time.monotonic() + args.wait_seconds
        qmp = QMP(Path(handoff['qmp']), engine, deadline)
        qmp.rpc_timeout = max(1, args.rpc_timeout)
        print('Attached to SAME live engine PID', engine.pid, '; no guest pause/reboot/shutdown', flush=True)
        progress = 0
        while time.monotonic() < deadline:
            if engine.poll() is not None:
                raise RuntimeError('Guest engine exited independently; supervisor did not stop it')
            state = qmp.property('agent-status')
            if time.monotonic() - progress > 15:
                print('Live guest agent state:', state, flush=True)
                progress = time.monotonic()
            if state in ['alive', 'stale']:
                status, output = qmp.agent('ping', timeout=25)
                if status == 0:
                    report.update(booted=True, agent=output.decode(errors='replace'),
                                  agent_reply_utc=datetime.now(timezone.utc).isoformat())
                    save()
                    print('ACTUAL GUEST AGENT REPLIED:', report['agent'].strip(), flush=True)
                    break
            time.sleep(1)
        else:
            raise TimeoutError('No agent reply in wait budget; guest is left RUNNING for later continuation')
        # The preparation-only one-shot may otherwise halt this reused guest.
        # Stop its registered job; absence is harmless and recorded explicitly.
        try:
            if args.skip_seal_stop:
                raise LookupError('Preparation stop was already attempted; preserving earlier evidence')
            status, output = qmp.agent('spawn', body=b'/bin/launchctl\0stop\0com.qemu.it-seal\0', timeout=90)
            report['disable_preparation_autohalt_job'] = {'status': status, 'output': output.decode(errors='replace')}
        except LookupError:
            pass
        except Exception as error:
            report['disable_preparation_autohalt_job'] = {'confirmed': False, 'error': str(error)}
            print('Preparation auto-halt disarm not confirmed:', error, flush=True)
        save()
        if not args.skip_tests:
            run_native_tests(qmp, report, save, args.suite)
        foundation = [test for test in report['tests'] if test['kind'] == 'foundation']
        crypto = [test for test in report['tests'] if test['kind'] == 'crypto']
        report['contract_tests_passed'] = len(foundation) == 7 and all(test['status'] == 0 for test in foundation)
        report['crypto_tests_passed'] = bool(crypto) and all(test['status'] == 0 for test in crypto)
        native_passed = report['contract_tests_passed'] and report['crypto_tests_passed']
        report['native_result_status'] = (('NATIVE_EXPERIMENTAL_' if experimental else 'NATIVE_') +
                                         ('PASSED' if native_passed else 'FAILED'))
        try:
            qmp.call('screendump', {'filename': str(ROOT / 'build/emulator-experimental/state/screen.ppm')})
        except RuntimeError as error:
            report['screenshot_error'] = str(error)
    except Exception as error:
        report['live_attach_error'] = str(error)
        if qmp and getattr(qmp, 'pending_agent', None):
            report['pending_agent'] = qmp.pending_agent
        print('Live test result:', error, '; guest is NOT stopped', flush=True)
    finally:
        report['guest_kept_running'] = engine.poll() is None
        report['clean_shutdown'] = None
        save()
        if qmp:
            qmp.reader.close()
            qmp.socket.close()
        print('Guest kept running:', report['guest_kept_running'], 'PID', engine.pid, 'QMP', handoff['qmp'], flush=True)
    return 2 if experimental else (0 if report.get('native_result_status') == 'NATIVE_PASSED' else 1)


if __name__ == '__main__':
    raise SystemExit(main())
