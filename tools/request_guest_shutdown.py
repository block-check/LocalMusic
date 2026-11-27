#!/usr/bin/env python3
"""Explicit separate guest shutdown. Never invoked by test runners.

Use only after the user requests stopping iOS. No forced process termination.
"""
import argparse
import json
from pathlib import Path
import time
from continue_emulator_tests import LiveEngine
from run_emulator_tests import QMP, ROOT

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--handoff', type=Path, default=ROOT / 'build/emulator-experimental/live-handoff.json')
    args = parser.parse_args()
    info = json.loads(args.handoff.read_text())
    engine = LiveEngine(int(info['engine_pid']), info['engine_start_stat'])
    if engine.poll() is not None:
        raise RuntimeError('The recorded engine is not running; no signal is sent')
    qmp = QMP(Path(info['qmp']), engine, time.monotonic() + 10)
    try:
        if qmp.property('agent-status') not in ['alive', 'stale']:
            raise RuntimeError('No guest agent for a clean halt; guest is left running')
        try:
            qmp.agent('halt', timeout=15)
        except (RuntimeError, OSError):
            pass  # A successful guest halt may close QMP before returning RPC data.
        deadline = time.monotonic() + 60
        while engine.poll() is None and time.monotonic() < deadline:
            time.sleep(1)
        if engine.poll() is None:
            raise RuntimeError('Guest did not halt within budget; no forced stop was attempted')
        print('Guest halted through its own agent; no process signal was sent')
    finally:
        qmp.reader.close(); qmp.socket.close()

if __name__ == '__main__':
    main()
