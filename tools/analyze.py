#!/usr/bin/env python3
"""Clang static analysis against the real iOS 6.1 headers, without execution."""
from pathlib import Path
import argparse
import hashlib
import json
import os
import signal
import subprocess
import time

ROOT = Path(__file__).resolve().parents[1]
from mbedtls_config import config_flags, require_library, sha256 as tls_sha256, HEADER as TLS_CONFIG_HEADER


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--timeout', type=float, default=60, help='maximum seconds per source file (default: 60)')
    parser.add_argument('--file', action='append', dest='files', help='analyze a named App/*.m source; repeat to select several')
    args = parser.parse_args()
    if args.timeout <= 0:
        parser.error('--timeout must be positive')
    out = ROOT / 'build/analyzer'
    out.mkdir(parents=True, exist_ok=True)
    diagnostics = []
    records = []
    sources = sorted((ROOT / 'App').glob('*.m'))
    if args.files:
        available = {p.name: p for p in sources}
        unknown = set(args.files) - set(available)
        if unknown:
            parser.error('unknown App source: ' + ', '.join(sorted(unknown)))
        sources = [available[name] for name in dict.fromkeys(args.files)]
    selected = [p.name for p in sources]
    (out / 'report.json').write_text(json.dumps(dict(complete=False, passed=False, selected=selected, records=[]), indent=2) + '\n')
    (out / 'report.txt').write_text('NOT PASS: analysis is still running.\n')
    for source in sources:
        print('Analyzing %s (timeout %.0fs)...' % (source.name, args.timeout), flush=True)
        started = time.monotonic()
        digest = hashlib.sha256(source.read_bytes()).hexdigest()
        command = [
            str(ROOT / 'toolchain/linux/iphone/bin/clang'), '--analyze',
            '-target', 'armv7-apple-ios6.0', '-isysroot', str(ROOT / 'toolchain/iPhoneOS6.1.sdk'),
            '-mthumb', '-fblocks', '-fno-objc-arc', '-DMBEDTLS_PLATFORM_MS_TIME_ALT', *config_flags(),
            '-I' + str(ROOT / 'toolchain/mbedtls-3.6.8/include'),
            '-I' + str(ROOT / 'App'), '-Xanalyzer', '-analyzer-output=text',
            str(source), '-o', str(out / (source.stem + '.plist')),
        ]
        # Each invocation has its own process group. Only descendants created
        # by this script are terminated after timeout; other tools are untouched.
        process = subprocess.Popen(command, cwd=ROOT, text=True, stdout=subprocess.PIPE,
                                   stderr=subprocess.PIPE, start_new_session=True)
        timed_out = False
        try:
            stdout, stderr = process.communicate(timeout=args.timeout)
        except subprocess.TimeoutExpired:
            timed_out = True
            try:
                os.killpg(process.pid, signal.SIGTERM)
            except ProcessLookupError:
                pass
            try:
                stdout, stderr = process.communicate(timeout=2)
            except subprocess.TimeoutExpired:
                try:
                    os.killpg(process.pid, signal.SIGKILL)
                except ProcessLookupError:
                    pass
                stdout, stderr = process.communicate()
        changed = hashlib.sha256(source.read_bytes()).hexdigest() != digest
        status = ('timeout' if timed_out else 'source-changed' if changed else
                  'failed' if process.returncode else 'diagnostics' if 'warning:' in stderr else 'clean')
        record = dict(source=source.name, sha256=digest, seconds=round(time.monotonic() - started, 2),
                      status=status, returncode=process.returncode, stdout=stdout, stderr=stderr)
        records.append(record)
        print('%s: %s (%.2fs)' % (source.name, status, record['seconds']), flush=True)
        if stdout or stderr or status != 'clean':
            diagnostics.append(source.name + ': ' + status + '\n' + stdout + stderr)
        # Preserve partial evidence even if the overall script is interrupted.
        (out / 'report.json').write_text(json.dumps(dict(complete=False, passed=False, selected=selected, records=records), indent=2) + '\n')
        (out / 'report.txt').write_text('\n'.join(diagnostics))
    failed = any(item['status'] != 'clean' for item in records)
    report = '\n'.join(diagnostics)
    complete = not any(item['status'] in ('timeout', 'failed', 'source-changed') for item in records)
    (out / 'report.json').write_text(json.dumps(dict(complete=complete, attempts_complete=True, passed=not failed, selected=selected, records=records), indent=2) + '\n')
    (out / 'report.txt').write_text(('NOT PASS\n' if failed else 'PASS: selected Clang checks only\n') + report)
    print(report or 'No Clang analyzer diagnostics for the selected iOS Objective-C sources.')
    print('NOT PASS: diagnostics, failures, timeouts or changed sources remain.' if failed else 'PASS: selected files completed without Clang diagnostics.')
    print('Static analysis does not replace iOS execution.')
    return int(failed)


if __name__ == '__main__':
    raise SystemExit(main())
