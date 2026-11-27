import csv
import importlib.util
import io
from pathlib import Path
import unittest

SPEC = importlib.util.spec_from_file_location('resource_summary', Path(__file__).resolve().parents[1] / 'tools/summarize_resources.py')
resources = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(resources)


def fixture_row(index, **updates):
    row = {key: '' for key in resources.FIELDS}
    row.update({key: '0' for key in resources.FLAGS})
    row.update(sample=str(index), monotonic_ticks=str(index * 1000000000), elapsed_seconds=str(index), clock_ok='1',
               user_cpu_seconds=str(index / 10), system_cpu_seconds='0', rusage_ok='1', cpu_percent='10' if index else '', cpu_valid='1' if index else '0',
               wall_delta_seconds='1' if index else '', rss_bytes=str((10 + index * 10) * 1024), virtual_bytes='1000000', task_info_ok='1',
               threads='3', threads_ok='1', hw_memsize_bytes=str(256 * 1024 * 1024), free_pages='100', inactive_pages='200', page_size='4096', vm_info_ok='1',
               system_user_ticks=str(index * 10), system_kernel_ticks=str(index * 10), system_idle_ticks=str(index * 80), system_nice_ticks='0',
               system_info_ok='1', system_cpu_percent='20' if index else '', system_cpu_valid='1' if index else '0', phase='idle', app_state='0')
    row.update({key: str(value) for key, value in updates.items()})
    return row


def csv_text(rows):
    stream = io.StringIO()
    writer = csv.DictWriter(stream, fieldnames=sorted(resources.FIELDS))
    writer.writeheader(); writer.writerows(rows)
    return stream.getvalue()


class ResourceSummaryTests(unittest.TestCase):
    def test_statistics_scenarios_drift_and_weighted_cpu(self):
        rows = [fixture_row(0), fixture_row(1, cpu_percent=10), fixture_row(2, elapsed_seconds=4, wall_delta_seconds=3, cpu_percent=30, user_cpu_seconds=1.0, phase='play')]
        report = resources.summarize(csv_text(rows))
        overall = report['overall']
        self.assertEqual(report['verdict'], 'MEASUREMENTS_ONLY')
        self.assertEqual(overall['rss_bytes']['min'], 10 * 1024)
        self.assertEqual(overall['rss_bytes']['p50'], 20 * 1024)
        self.assertAlmostEqual(overall['rss_bytes']['p95'], 29 * 1024)
        self.assertEqual(overall['rss_bytes']['peak'], 30 * 1024)
        self.assertEqual(overall['rss_bytes']['drift_last_minus_first'], 20 * 1024)
        self.assertEqual(overall['app_cpu_percent']['time_weighted_mean'], 25)
        self.assertEqual(overall['whole_guest_cpu_percent']['tick_weighted_mean'], 20)
        self.assertEqual(report['scenarios']['idle']['samples'], 2)
        self.assertEqual(report['scenarios']['play']['samples'], 1)
        self.assertEqual(overall['guest_free_bytes']['min'], 409600)

    def test_invalid_guest_clock_preserves_sample_without_fake_cpu(self):
        rows = [fixture_row(0, clock_ok=0, elapsed_seconds='', wall_delta_seconds='', cpu_valid=0, cpu_percent='', task_info_ok=0, rss_bytes='', virtual_bytes='')]
        result = resources.summarize(csv_text(rows))['overall']
        self.assertEqual(result['samples'], 1)
        self.assertEqual(result['invalid_guest_clock_samples'], 1)
        self.assertIsNone(result['app_cpu_percent']['p50'])
        self.assertIsNone(result['rss_bytes']['peak'])

    def test_guest_tick_wrap_and_multi_core_app_percent(self):
        rows = [fixture_row(0, system_user_ticks=4294967290, system_kernel_ticks=4294967290, system_idle_ticks=4294967290),
                fixture_row(1, system_user_ticks=4, system_kernel_ticks=4, system_idle_ticks=74, cpu_percent=170, user_cpu_seconds=1.7)]
        result = resources.summarize(csv_text(rows))['overall']
        self.assertEqual(result['app_cpu_percent']['peak'], 170)
        self.assertEqual(result['whole_guest_cpu_percent']['tick_weighted_mean'], 20)

    def test_reject_invalid_schema_nonfinite_values_and_bad_flags(self):
        for updates in [{'cpu_percent': 'nan'}, {'rss_bytes': '-1'}, {'clock_ok': 'yes'},
                        {'cpu_valid': '1', 'wall_delta_seconds': '0'}, {'system_cpu_percent': '101', 'system_cpu_valid': '1'},
                        {'phase': 'https://private.example/token'}, {'task_info_ok': '1', 'rss_bytes': ''}]:
            with self.subTest(updates=updates):
                with self.assertRaises(ValueError):
                    resources.summarize(csv_text([fixture_row(0, **updates)]))
        with self.assertRaises(ValueError):
            resources.summarize('sample,rss\n0,100\n')
        with self.assertRaises(ValueError):
            resources.summarize(csv_text([fixture_row(0), fixture_row(0)]))

    def test_reject_truncated_or_excess_samples(self):
        with self.assertRaises(ValueError):
            resources.summarize(csv_text([fixture_row(0)]).splitlines()[0] + '\n0,1\n')
        with self.assertRaises(ValueError):
            resources.summarize(csv_text([fixture_row(i) for i in range(resources.MAX_ROWS + 1)]))

    def test_reject_cpu_percent_disagreeing_with_raw_counters(self):
        for second in [fixture_row(1, cpu_percent=20), fixture_row(1, system_cpu_percent=30)]:
            with self.assertRaises(ValueError):
                resources.summarize(csv_text([fixture_row(0), second]))
        with self.assertRaises(ValueError):
            resources.summarize(csv_text([fixture_row(0, user_cpu_seconds=2), fixture_row(1, user_cpu_seconds=1)]))


if __name__ == '__main__':
    unittest.main()
