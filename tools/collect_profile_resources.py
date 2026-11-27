#!/usr/bin/env python3
"""Resource collection helpers for a driver that ALREADY owns its QMP client.

Never starts QEMU, opens a socket, launches an app, or touches a live guest on
import. The caller serializes these operations on its existing QMP object.
"""
import json
import hashlib
from pathlib import Path, PurePosixPath
import re
import time

try:
    from .run_emulator_tests import smoke_report_path
    from .summarize_resources import MAX_BYTES, summarize
except ImportError:
    from run_emulator_tests import smoke_report_path
    from summarize_resources import MAX_BYTES, summarize

PROFILE_BUNDLES = {'org.localmusic.legacy.profile', 'org.localmusic.legacy.smoke.profile'}
FUNCTIONAL_CHECKS = ('keychain_store', 'keychain_read', 'keychain_delete', 'proxy_started',
                     'audio_session', 'progressive_observed', 'seek_completed', 'seek_observed', 'artwork_loaded')
CHUNK = 128 * 1024


def profile_documents(qmp, bundle):
    if bundle not in PROFILE_BUNDLES:
        raise ValueError('Only the explicit profile bundle identifiers are supported')
    directory = str(PurePosixPath(smoke_report_path(qmp, bundle)).parent)
    if not re.fullmatch(r'/(?:private/)?var/mobile/Applications/[0-9A-Fa-f]{8}(?:-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12}/Documents', directory):
        raise ValueError('Unexpected profile container path')
    return directory


def get_bounded(qmp, path, maximum):
    status, data = qmp.agent('get', path, timeout=20)
    if status == 0:
        if len(data) > maximum:
            raise ValueError('Guest file exceeds the collection size limit')
        return data
    if status != -27:  # EFBIG: the upstream agent caps one-shot get at 1 MiB.
        raise RuntimeError('Guest get failed with status %d' % status)
    result = bytearray()
    while len(result) <= maximum:
        request_size = min(CHUNK, maximum + 1 - len(result))
        status, block = qmp.agent('getrange', '%d %d %s' % (len(result), request_size, path), timeout=20)
        if status:
            raise RuntimeError('Guest getrange failed with status %d' % status)
        if len(block) > request_size:
            raise ValueError('Guest getrange returned an oversized chunk')
        result.extend(block)
        if len(result) > maximum:
            raise ValueError('Guest file exceeds the collection size limit')
        if len(block) < request_size:
            return bytes(result)
    raise ValueError('Guest file exceeds the collection size limit')


def benchmark_passed(report):
    return (all(report.get(key) is True for key in FUNCTIONAL_CHECKS)
            and report.get('benchmark_complete') is True
            and report.get('benchmark_failed') is False
            and report.get('benchmark_cycles') == 20
            and report.get('range_requests', 0) > 0
            and report.get('fixture_errors', 0) == 0
            and 'player_error_code' not in report
            and 'benchmark_error' not in report)


def snapshot_profile_files(qmp, bundle):
    """Read pre-launch hashes, so reports left by a prior run cannot pass QA."""
    directory = profile_documents(qmp, bundle)
    snapshot = {}
    files = {'resource.csv': MAX_BYTES}
    if bundle.endswith('.smoke.profile'):
        files['runtime-smoke.json'] = 256 * 1024
    for name, maximum in files.items():
        status, data = qmp.agent('get', directory + '/' + name, timeout=20)
        if status == -2:
            snapshot[name] = None
            continue
        if status == -27:
            data = get_bounded(qmp, directory + '/' + name, maximum)
        elif status:
            raise RuntimeError('Guest baseline read failed with status %d' % status)
        if len(data) > maximum:
            raise ValueError('Guest baseline exceeds its size limit')
        snapshot[name] = hashlib.sha256(data).hexdigest()
    return snapshot


def wait_profile_benchmark(qmp, bundle='org.localmusic.legacy.smoke.profile', host_timeout=900, poll_seconds=2,
                           previous_report_sha256=None):
    """Wait for the actual full benchmark, not just its initial playback pass.

    A wall-clock limit is distinct from the app's 210 guest-second limit. A
    failed app report returns immediately and remains a failure; no replay is
    performed. This helper never launches the app itself.
    """
    if bundle != 'org.localmusic.legacy.smoke.profile' or host_timeout <= 0 or poll_seconds < 0:
        raise ValueError('Expected the instrumented smoke bundle and bounded wait')
    path = profile_documents(qmp, bundle) + '/runtime-smoke.json'
    deadline = time.monotonic() + host_timeout
    last = None
    while time.monotonic() < deadline:
        status, data = qmp.agent('get', path, timeout=15)
        if status == 0:
            if len(data) > 256 * 1024:
                raise ValueError('Smoke report exceeds its size limit')
            if previous_report_sha256 and hashlib.sha256(data).hexdigest() == previous_report_sha256:
                time.sleep(min(poll_seconds, max(0, deadline - time.monotonic())))
                continue
            report = json.loads(data)
            if not isinstance(report, dict):
                raise ValueError('Smoke report is not a JSON object')
            progress = (report.get('benchmark_stage'), report.get('benchmark_cycles'))
            if progress != last:
                print('Guest benchmark:', progress, flush=True)
                last = progress
            if report.get('benchmark_complete') is True or report.get('benchmark_failed') is True or 'player_error_code' in report:
                return report
        elif status != -2:  # ENOENT is normal before the first app report.
            raise RuntimeError('Guest smoke report read failed with status %d' % status)
        time.sleep(min(poll_seconds, max(0, deadline - time.monotonic())))
    raise TimeoutError('No completed guest benchmark within host wait budget')


def collect_profile_resources(qmp, bundle, output_directory, require_benchmark=False, previous_csv_sha256=None):
    """Pull bounded raw evidence and summarize it using the production parser.

    The guest app must already be installed/running. No readiness, performance,
    battery or real-hardware claim is inferred from successful file transfer.
    """
    if require_benchmark and bundle != 'org.localmusic.legacy.smoke.profile':
        raise ValueError('Only smoke profile has the automated benchmark')
    directory = profile_documents(qmp, bundle)
    output = Path(output_directory)
    output.mkdir(parents=True, exist_ok=True)
    (output / 'collection.json').write_text(json.dumps({'bundle': bundle, 'collection_complete': False,
        'performance_verdict': 'MEASUREMENTS_ONLY', 'status': 'COLLECTING'}, indent=2) + '\n')
    raw = get_bounded(qmp, directory + '/resource.csv', MAX_BYTES)
    (output / 'resource.csv').write_bytes(raw)
    if previous_csv_sha256 and hashlib.sha256(raw).hexdigest() == previous_csv_sha256:
        raise ValueError('Resource CSV is unchanged from the pre-launch snapshot; no new run is established')
    if not raw.endswith(b'\n'):
        raise ValueError('Resource CSV snapshot ends in a partial row; preserve it and retry collection')
    resource_summary = summarize(raw.decode('utf-8'))
    (output / 'resource-analysis.json').write_text(json.dumps(resource_summary, indent=2) + '\n')
    guest_summary = get_bounded(qmp, directory + '/resource-summary.json', 64 * 1024)
    parsed_summary = json.loads(guest_summary)
    if not isinstance(parsed_summary, dict):
        raise ValueError('Guest resource summary is not a JSON object')
    (output / 'resource-summary.json').write_bytes(guest_summary)
    result = {'bundle': bundle, 'collection_complete': True,
              'scope': 'Guest app/system counters; host QEMU measurements remain separate.',
              'performance_verdict': 'MEASUREMENTS_ONLY',
              'fixture_transport': bundle.endswith('.smoke.profile'),
              'resource_csv_sha256': hashlib.sha256(raw).hexdigest(),
              'guest_samples': resource_summary['overall']['samples']}
    measurements = resource_summary['overall']
    result['resource_counters_available'] = {
        'app_rss': measurements['rss_bytes']['count'] > 0,
        'app_cpu': measurements['app_cpu_percent']['count'] > 0,
        'whole_guest_cpu': measurements['whole_guest_cpu_percent']['count'] > 0,
        'guest_free_memory': measurements['guest_free_bytes']['count'] > 0,
    }
    result['resource_measurement_complete'] = all(result['resource_counters_available'].values())
    if bundle.endswith('.smoke.profile'):
        smoke_data = get_bounded(qmp, directory + '/runtime-smoke.json', 256 * 1024)
        smoke = json.loads(smoke_data)
        if not isinstance(smoke, dict):
            raise ValueError('Smoke report is not a JSON object')
        (output / 'runtime-smoke.json').write_bytes(smoke_data)
        result['functional_benchmark_passed'] = benchmark_passed(smoke)
        result['benchmark_required'] = require_benchmark
        result['benchmark_qualification'] = ('COMPLETE' if result['functional_benchmark_passed'] else 'PARTIAL_OR_FAILED')
        result['transport_limit'] = 'Fixture replaces external HTTPS; no mbedTLS handshake CPU measured.'
    (output / 'collection.json').write_text(json.dumps(result, indent=2) + '\n')
    return result
