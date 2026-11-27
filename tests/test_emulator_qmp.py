"""Protocol regressions use an in-memory QMP peer; never touch the live VM."""
import base64
import json
import os
from pathlib import Path
import sys
import time
import unittest
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'tools'))
from run_emulator_tests import QMP
from continue_emulator_tests import LiveEngine


class Peer:
    def __init__(self, status=0):
        self.lines = [json.dumps({'QMP': {}}).encode() + b'\n']
        self.requests = []
        self.ident = None
        self.stale = True
        self.status = status

    def connect(self, path):
        self.path = path

    def settimeout(self, timeout):
        self.timeout = timeout

    def makefile(self, mode):
        return self

    def readline(self):
        return self.lines.pop(0)

    def sendall(self, data):
        request = json.loads(data)
        self.requests.append(request)
        result = {}
        arguments = request.get('arguments', {})
        if request['execute'] == 'qom-set' and arguments['property'] == 'agent-request':
            self.ident = arguments['value'].split(' ', 1)[0]
        if request['execute'] == 'qom-get' and arguments['property'] == 'agent-result':
            if self.stale:
                result = '3 0\n' + base64.b64encode(b'OLD session result').decode()
                self.stale = False
            else:
                result = self.ident + ' ' + str(self.status) + '\n' + base64.b64encode(b'NEW result').decode()
        self.lines.append(json.dumps({'id': request['id'], 'return': result}).encode() + b'\n')


class Process:
    def poll(self):
        return None


class QMPTests(unittest.TestCase):
    def connect(self, peer):
        with mock.patch('run_emulator_tests.socket.socket', return_value=peer):
            return QMP(Path('/unused-private-qmp.sock'), Process(), time.monotonic() + 1)

    def test_new_session_ignores_and_retains_stale_result(self):
        peer = Peer()
        qmp = self.connect(peer)
        status, body = qmp.agent('ping', body=b'\0binary\xff')
        self.assertEqual((status, body), (0, b'NEW result'))
        self.assertNotEqual(peer.ident, '3')
        self.assertGreaterEqual(int(peer.ident), 1 << 29)
        self.assertEqual(qmp.orphan_results['3'], (0, b'OLD session result'))
        value = next(r['arguments']['value'] for r in peer.requests
                     if r['execute'] == 'qom-set' and r['arguments']['property'] == 'agent-request')
        self.assertEqual(base64.b64decode(value.partition('\n')[2]), b'\0binary\xff')
        self.assertFalse(value.endswith('\n'))

    def test_negative_guest_status_is_preserved(self):
        status, body = self.connect(Peer(-22)).agent('spawn', body=b'/var/tmp/fixture\0')
        self.assertEqual((status, body), (-22, b'NEW result'))

    def test_observing_timeout_does_not_cancel_pending_guest_operation(self):
        peer = Peer()
        qmp = self.connect(peer)
        with self.assertRaises(TimeoutError):
            qmp.wait_agent('still-pending', timeout=0, cancel_on_timeout=False)
        self.assertFalse(any(r.get('arguments', {}).get('property') == 'agent-cancel' for r in peer.requests))

    def test_agent_default_preserves_pending_rpc_on_timeout(self):
        qmp = self.connect(Peer())
        qmp.rpc_timeout = 900
        with mock.patch.object(qmp, 'wait_agent', side_effect=TimeoutError('still running')) as wait:
            with self.assertRaises(TimeoutError):
                qmp.agent('spawn', body=b'/fixture\0', timeout=65)
        self.assertEqual(wait.call_args.kwargs['timeout'], 900)
        self.assertFalse(wait.call_args.kwargs['cancel_on_timeout'])
        self.assertEqual(qmp.pending_agent['operation'], 'spawn')

    def test_pid_reuse_protection_reads_real_current_process_only(self):
        fields = Path('/proc/' + str(os.getpid()) + '/stat').read_text().split(') ', 1)[1].split()
        self.assertIsNone(LiveEngine(os.getpid(), fields[19]).poll())
        self.assertEqual(LiveEngine(os.getpid(), 'wrong-start-tick').poll(), -1)


if __name__ == '__main__':
    unittest.main()
