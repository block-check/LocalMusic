#!/usr/bin/env python3
"""Summarize guest app/system samples, never infer battery or hardware fitness."""
import argparse
import csv
import io
import json
import math
from pathlib import Path

MAX_BYTES = 2 * 1024 * 1024
MAX_ROWS = 3600
PHASES = {'unmarked', 'idle', 'play', 'seek', 'coverslyrics', 'download', 'switchoffline', 'background'}
FLAGS = {'clock_ok', 'rusage_ok', 'cpu_valid', 'task_info_ok', 'threads_ok', 'vm_info_ok', 'system_cpu_valid', 'system_info_ok'}
INTEGER_FIELDS = {'sample', 'monotonic_ticks', 'rss_bytes', 'virtual_bytes', 'threads', 'hw_memsize_bytes',
                  'free_pages', 'inactive_pages', 'page_size', 'system_user_ticks', 'system_kernel_ticks',
                  'system_idle_ticks', 'system_nice_ticks', 'app_state'}
FLOAT_FIELDS = {'elapsed_seconds', 'wall_delta_seconds', 'user_cpu_seconds', 'system_cpu_seconds', 'cpu_percent', 'system_cpu_percent'}
FIELDS = FLAGS | INTEGER_FIELDS | FLOAT_FIELDS | {'phase'}


def percentile(values, q):
    """Linear interpolation between sorted observations (q in [0, 1])."""
    if not values:
        return None
    ordered = sorted(values)
    position = (len(ordered) - 1) * q
    low = int(position)
    high = min(low + 1, len(ordered) - 1)
    return ordered[low] + (ordered[high] - ordered[low]) * (position - low)


def distribution(values):
    return {'count': len(values), 'min': min(values) if values else None,
            'p50': percentile(values, .5), 'p95': percentile(values, .95),
            'peak': max(values) if values else None}


def parse_csv(text):
    if len(text.encode('utf-8')) > MAX_BYTES:
        raise ValueError('Resource CSV exceeds the sampler size limit')
    reader = csv.DictReader(io.StringIO(text))
    if not reader.fieldnames or len(reader.fieldnames) != len(set(reader.fieldnames)) or set(reader.fieldnames) != FIELDS:
        raise ValueError('Unexpected resource CSV schema')
    rows = []
    previous_index = -1
    previous_ticks = None
    previous_cpu = None
    for source in reader:
        if len(rows) >= MAX_ROWS:
            raise ValueError('Too many resource samples')
        if None in source or any(value is None for value in source.values()):
            raise ValueError('Truncated or malformed resource CSV row')
        row = {}
        for key, value in source.items():
            if key == 'phase':
                if value not in PHASES:
                    raise ValueError('Invalid scenario marker')
                row[key] = value
            elif key in FLAGS:
                if value not in ('0', '1'):
                    raise ValueError('Invalid measurement-validity flag: ' + key)
                row[key] = value == '1'
            elif key in INTEGER_FIELDS:
                if not value:
                    row[key] = None
                elif not value.isascii() or not value.isdecimal() or len(value) > 20 or int(value) > (1 << 64) - 1:
                    raise ValueError('Invalid nonnegative integer: ' + key)
                else:
                    row[key] = int(value)
            else:
                if not value:
                    row[key] = None
                else:
                    number = float(value)
                    if not math.isfinite(number) or number < 0:
                        raise ValueError('Invalid numeric measurement: ' + key)
                    row[key] = number
        if row['sample'] is None or row['sample'] <= previous_index or row['monotonic_ticks'] is None or row['app_state'] not in (0, 1, 2):
            raise ValueError('Invalid sample ordering or application state')
        previous_index = row['sample']
        required = {
            'clock_ok': ['elapsed_seconds'], 'rusage_ok': ['user_cpu_seconds', 'system_cpu_seconds'],
            'task_info_ok': ['rss_bytes', 'virtual_bytes'], 'threads_ok': ['threads'],
            'vm_info_ok': ['free_pages', 'inactive_pages', 'page_size'],
            'system_info_ok': ['system_user_ticks', 'system_kernel_ticks', 'system_idle_ticks', 'system_nice_ticks'],
        }
        for flag, names in required.items():
            if row[flag] and any(row[name] is None for name in names):
                raise ValueError('Valid measurement is missing its raw counter: ' + flag)
        if row['vm_info_ok'] and not row['page_size']:
            raise ValueError('VM page size must be positive')
        if row['cpu_valid'] and (not row['clock_ok'] or not row['rusage_ok'] or row['cpu_percent'] is None or not row['wall_delta_seconds']):
            raise ValueError('App CPU conversion lacks a valid guest-clock interval')
        cumulative_cpu = row['user_cpu_seconds'] + row['system_cpu_seconds'] if row['rusage_ok'] else None
        if row['cpu_valid']:
            if previous_cpu is None or cumulative_cpu < previous_cpu:
                raise ValueError('App CPU conversion lacks advancing raw counters')
            derived_cpu = 100 * (cumulative_cpu - previous_cpu) / row['wall_delta_seconds']
            if abs(derived_cpu - row['cpu_percent']) > .01:
                raise ValueError('App CPU conversion disagrees with raw counters')
        previous_cpu = cumulative_cpu
        if row['system_cpu_valid'] and (not row['system_info_ok'] or row['system_cpu_percent'] is None or row['system_cpu_percent'] > 100):
            raise ValueError('Whole-guest CPU conversion lacks valid raw ticks')
        ticks = [row[name] for name in ['system_user_ticks', 'system_kernel_ticks', 'system_idle_ticks', 'system_nice_ticks']]
        if row['system_info_ok']:
            if any(value > 0xffffffff for value in ticks):
                raise ValueError('Guest CPU tick exceeds its 32-bit source counter')
            row['_system_delta_ticks'] = sum((new - old) & 0xffffffff for new, old in zip(ticks, previous_ticks)) if previous_ticks is not None else 0
            row['_system_idle_delta_ticks'] = ((ticks[2] - previous_ticks[2]) & 0xffffffff) if previous_ticks is not None else 0
            previous_ticks = ticks
        else:
            row['_system_delta_ticks'] = 0
            previous_ticks = None
        if row['system_cpu_valid'] and not row['_system_delta_ticks']:
            raise ValueError('Whole-guest CPU conversion has no advancing ticks')
        if row['system_cpu_valid']:
            derived_system_cpu = 100 * (row['_system_delta_ticks'] - row['_system_idle_delta_ticks']) / row['_system_delta_ticks']
            if abs(derived_system_cpu - row['system_cpu_percent']) > .0001:
                raise ValueError('Whole-guest CPU conversion disagrees with raw ticks')
        rows.append(row)
    if not rows:
        raise ValueError('No resource samples present')
    return rows


def group_summary(rows):
    rss = [r['rss_bytes'] for r in rows if r['task_info_ok']]
    virtual = [r['virtual_bytes'] for r in rows if r['task_info_ok']]
    cpu = [r for r in rows if r['cpu_valid']]
    system_cpu = [r for r in rows if r['system_cpu_valid']]
    cpu_seconds = sum(r['wall_delta_seconds'] for r in cpu)
    system_ticks = sum(r['_system_delta_ticks'] for r in system_cpu)
    free = [r['free_pages'] * r['page_size'] for r in rows if r['vm_info_ok']]
    inactive = [r['inactive_pages'] * r['page_size'] for r in rows if r['vm_info_ok']]
    elapsed = [r['elapsed_seconds'] for r in rows if r['clock_ok']]
    return {
        'samples': len(rows),
        'observed_elapsed_range_seconds': max(elapsed) - min(elapsed) if elapsed else None,
        'rss_bytes': dict(distribution(rss), first=rss[0] if rss else None, last=rss[-1] if rss else None,
                          drift_last_minus_first=rss[-1] - rss[0] if rss else None),
        'virtual_bytes': distribution(virtual),
        'app_cpu_percent': dict(distribution([r['cpu_percent'] for r in cpu]),
                                time_weighted_mean=sum(r['cpu_percent'] * r['wall_delta_seconds'] for r in cpu) / cpu_seconds if cpu_seconds else None,
                                valid_interval_seconds=cpu_seconds),
        'whole_guest_cpu_percent': dict(distribution([r['system_cpu_percent'] for r in system_cpu]),
                                        tick_weighted_mean=sum(r['system_cpu_percent'] * r['_system_delta_ticks'] for r in system_cpu) / system_ticks if system_ticks else None),
        'threads': distribution([r['threads'] for r in rows if r['threads_ok']]),
        'guest_free_bytes': distribution(free), 'guest_inactive_bytes': distribution(inactive),
        'invalid_app_cpu_intervals': sum(not r['cpu_valid'] for r in rows),
        'invalid_guest_cpu_intervals': sum(not r['system_cpu_valid'] for r in rows),
        'invalid_guest_clock_samples': sum(not r['clock_ok'] for r in rows),
        'failed_task_info_samples': sum(not r['task_info_ok'] for r in rows),
    }


def summarize(text):
    rows = parse_csv(text)
    capacities = sorted({r['hw_memsize_bytes'] for r in rows if r['hw_memsize_bytes']})
    return {'schema_version': 1, 'verdict': 'MEASUREMENTS_ONLY',
            'scope': 'Guest app process and guest system; host QEMU usage must be measured separately.',
            'guest_ram_bytes': capacities[0] if len(capacities) == 1 else None,
            'ram_capacity_values': capacities,
            'overall': group_summary(rows),
            'scenarios': {phase: group_summary([r for r in rows if r['phase'] == phase]) for phase in sorted({r['phase'] for r in rows})},
            'limitations': ['Guest clocks and emulation scheduling may distort converted CPU percentages; raw counters remain in the CSV.',
                            'RSS is TASK_BASIC_INFO resident_size, not PSS or a modern physical-footprint/Jetsam metric.',
                            'Whole-guest CPU includes first-boot and other service work, including media services; compare a steady idle baseline.',
                            'Sampling has overhead. These measurements do not establish battery life or real iPhone 3GS performance.']}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('csv', type=Path)
    parser.add_argument('--output', type=Path)
    args = parser.parse_args()
    if args.csv.stat().st_size > MAX_BYTES:
        parser.error('Resource CSV exceeds the sampler size limit')
    report = summarize(args.csv.read_text(encoding='utf-8'))
    encoded = json.dumps(report, indent=2, ensure_ascii=False) + '\n'
    if args.output:
        if args.output.resolve() == args.csv.resolve():
            parser.error('Output must not overwrite raw resource CSV')
        args.output.parent.mkdir(parents=True, exist_ok=True)
        args.output.write_text(encoded, encoding='utf-8')
    else:
        print(encoded, end='')


if __name__ == '__main__':
    main()
