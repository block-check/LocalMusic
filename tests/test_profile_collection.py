import csv
import importlib.util
import io
import json
import hashlib
from pathlib import Path
import plistlib
import sys
import tempfile
import unittest

TOOLS = Path(__file__).resolve().parents[1] / 'tools'
sys.path.insert(0, str(TOOLS))
import collect_profile_resources as collect
import summarize_resources as resources

BUNDLE = 'org.localmusic.legacy.smoke.profile'
DOCUMENTS = '/var/mobile/Applications/AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE/Documents'


def csv_fixture():
    row = {name: '' for name in resources.FIELDS}
    row.update({name: '0' for name in resources.FLAGS})
    row.update(sample='0', monotonic_ticks='1', phase='idle', app_state='0', hw_memsize_bytes='0',
               task_info_ok='1', rss_bytes='1024', virtual_bytes='4096')
    stream = io.StringIO(); writer = csv.DictWriter(stream, fieldnames=sorted(resources.FIELDS))
    writer.writeheader(); writer.writerow(row)
    return stream.getvalue().encode()


def completed_smoke():
    report = {name: True for name in collect.FUNCTIONAL_CHECKS}
    report.update(benchmark_complete=True, benchmark_failed=False, benchmark_cycles=20,
                  range_requests=2, fixture_errors=0)
    return report


class FakeQMP:
    def __init__(self):
        self.calls = []
        self.get_limit = 1024 * 1024
        self.smoke_reports = []
        self.files = {
            '/var/mobile/Library/Caches/com.apple.mobile.installation.plist': plistlib.dumps({'User': {BUNDLE: {'Container': DOCUMENTS.rsplit('/', 1)[0]}}}),
            DOCUMENTS + '/resource.csv': csv_fixture(),
            DOCUMENTS + '/resource-summary.json': b'{"schema_version":1,"samples":1}',
            DOCUMENTS + '/runtime-smoke.json': json.dumps(completed_smoke()).encode(),
        }

    def agent(self, operation, arguments='', body=b'', timeout=65):
        self.calls.append((operation, arguments))
        if operation == 'get':
            if arguments.endswith('/runtime-smoke.json') and self.smoke_reports:
                report = self.smoke_reports.pop(0) if len(self.smoke_reports) > 1 else self.smoke_reports[0]
                return 0, json.dumps(report).encode()
            data = self.files.get(arguments)
            if data is None:
                return -2, b''
            return (0, data) if len(data) <= self.get_limit else (-27, b'')
        if operation == 'getrange':
            offset, length, path = arguments.split(' ', 2)
            data = self.files.get(path)
            return (-2, b'') if data is None else (0, data[int(offset):int(offset) + int(length)])
        raise AssertionError('Unexpected guest effect: ' + operation)


class ProfileCollectionTests(unittest.TestCase):
    def test_bounded_getrange_protocol_and_limits(self):
        qmp = FakeQMP(); qmp.get_limit = 1024
        qmp.files['/file'] = b'x' * (300 * 1024)
        self.assertEqual(collect.get_bounded(qmp, '/file', 400 * 1024), qmp.files['/file'])
        ranges = [arguments for operation, arguments in qmp.calls if operation == 'getrange']
        self.assertEqual([int(value.split()[0]) for value in ranges], [0, 128 * 1024, 256 * 1024])
        with self.assertRaises(ValueError):
            collect.get_bounded(qmp, '/file', 200 * 1024)

    def test_collect_raw_evidence_without_performance_pass(self):
        qmp = FakeQMP()
        with tempfile.TemporaryDirectory() as temporary:
            result = collect.collect_profile_resources(qmp, BUNDLE, temporary, require_benchmark=True)
            self.assertTrue(result['collection_complete'])
            self.assertTrue(result['functional_benchmark_passed'])
            self.assertTrue(result['fixture_transport'])
            self.assertEqual(result['performance_verdict'], 'MEASUREMENTS_ONLY')
            self.assertFalse(result['resource_measurement_complete'])  # One baseline row has no valid CPU interval.
            self.assertTrue(result['resource_counters_available']['app_rss'])
            self.assertEqual((Path(temporary) / 'resource.csv').read_bytes(), csv_fixture())
            self.assertEqual(json.loads((Path(temporary) / 'resource-analysis.json').read_text())['overall']['rss_bytes']['peak'], 1024)
        self.assertTrue(all(operation in ('get', 'getrange') for operation, _ in qmp.calls))

    def test_wait_does_not_stop_at_initial_functional_pass(self):
        qmp = FakeQMP()
        initial = completed_smoke(); initial.update(benchmark_complete=False, benchmark_cycles=0, benchmark_stage='initial_stream')
        done = completed_smoke(); done['benchmark_stage'] = 'complete'
        qmp.smoke_reports = [initial, done]
        result = collect.wait_profile_benchmark(qmp, host_timeout=1, poll_seconds=0)
        self.assertTrue(collect.benchmark_passed(result))
        self.assertEqual(sum(operation == 'get' and path.endswith('/runtime-smoke.json') for operation, path in qmp.calls), 2)

    def test_failed_benchmark_is_preserved_and_not_qualified(self):
        qmp = FakeQMP()
        failed = completed_smoke(); failed.update(benchmark_complete=False, benchmark_failed=True, benchmark_error='fixture-player-error')
        qmp.files[DOCUMENTS + '/runtime-smoke.json'] = json.dumps(failed).encode()
        self.assertFalse(collect.benchmark_passed(collect.wait_profile_benchmark(qmp, host_timeout=1, poll_seconds=0)))
        with tempfile.TemporaryDirectory() as temporary:
            result = collect.collect_profile_resources(qmp, BUNDLE, temporary, require_benchmark=True)
            self.assertFalse(result['functional_benchmark_passed'])
            self.assertEqual(result['benchmark_qualification'], 'PARTIAL_OR_FAILED')

    def test_partial_csv_preserved_and_previous_success_invalidated(self):
        qmp = FakeQMP(); qmp.files[DOCUMENTS + '/resource.csv'] = csv_fixture().rstrip(b'\r\n')
        with tempfile.TemporaryDirectory() as temporary:
            Path(temporary, 'collection.json').write_text('{"collection_complete":true}')
            with self.assertRaises(ValueError):
                collect.collect_profile_resources(qmp, BUNDLE, temporary)
            self.assertFalse(json.loads(Path(temporary, 'collection.json').read_text())['collection_complete'])
            self.assertTrue(Path(temporary, 'resource.csv').exists())

    def test_only_profile_containers_and_no_traversal(self):
        qmp = FakeQMP()
        with self.assertRaises(ValueError):
            collect.profile_documents(qmp, 'unrelated.application')
        cache = {'User': {BUNDLE: {'Container': '/var/mobile/Applications/AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE/../../root'}}}
        qmp.files['/var/mobile/Library/Caches/com.apple.mobile.installation.plist'] = plistlib.dumps(cache)
        with self.assertRaises(ValueError):
            collect.profile_documents(qmp, BUNDLE)

    def test_stale_completed_report_cannot_pass_new_run_wait(self):
        qmp = FakeQMP()
        before = collect.snapshot_profile_files(qmp, BUNDLE)
        with self.assertRaises(TimeoutError):
            collect.wait_profile_benchmark(qmp, host_timeout=.01, poll_seconds=.001,
                                            previous_report_sha256=before['runtime-smoke.json'])
        with tempfile.TemporaryDirectory() as temporary:
            with self.assertRaises(ValueError):
                collect.collect_profile_resources(qmp, BUNDLE, temporary,
                    previous_csv_sha256=before['resource.csv'])
            self.assertFalse(json.loads(Path(temporary, 'collection.json').read_text())['collection_complete'])

    def test_first_launch_snapshot_absent_is_explicit(self):
        qmp = FakeQMP()
        del qmp.files[DOCUMENTS + '/resource.csv']; del qmp.files[DOCUMENTS + '/runtime-smoke.json']
        self.assertEqual(collect.snapshot_profile_files(qmp, BUNDLE), {'resource.csv': None, 'runtime-smoke.json': None})


if __name__ == '__main__':
    unittest.main()
