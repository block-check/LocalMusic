"""One mbedTLS ABI configuration for ARM library, host library and all consumers."""
from pathlib import Path
import hashlib
import json

ROOT = Path(__file__).resolve().parents[1]
HEADER = ROOT / 'App/mbedtls_user_config.h'
SOURCE = ROOT / 'toolchain/mbedtls-3.6.8'
ARCHIVE_SHA256 = 'bc54b818e87f49c0b3281dd85d24adaede0e63b4e822e3fbd49c005a38b9595b'


def sha256(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def config_flags():
    return ['-DMBEDTLS_USER_CONFIG_FILE="mbedtls_user_config.h"', '-I' + str(HEADER.parent)]


def inputs(target, flags, extra_sources=()):
    files = sorted(p for folder in ('include', 'library') for p in (SOURCE / folder).rglob('*')
                   if p.is_file() and p.suffix in ('.h', '.c')) + list(extra_sources)
    record = {'upstream_archive_sha256': ARCHIVE_SHA256, 'target': target,
              'config_sha256': sha256(HEADER), 'flags': flags,
              'source_sha256': {str(p.relative_to(ROOT)): sha256(p) for p in files},
              'compiler_sha256': sha256(ROOT / 'toolchain/linux/iphone/bin/clang')}
    record['input_fingerprint'] = hashlib.sha256(json.dumps(record, sort_keys=True).encode()).hexdigest()
    return record


def cached(library, record):
    path = library.parent / 'build-manifest.json'
    if not library.is_file() or not path.is_file():
        return False
    try:
        previous = json.loads(path.read_text())
    except (OSError, ValueError):
        return False
    return (previous.get('complete') is True and previous.get('config_sha256') == record['config_sha256'] and
            previous.get('target') == record['target'] and previous.get('input_fingerprint') == record['input_fingerprint'] and
            previous.get('library_sha256') == sha256(library))


def save_manifest(library, record):
    record = dict(record, library_sha256=sha256(library), complete=True)
    path = library.parent / 'build-manifest.json'
    temporary = path.with_suffix('.json.tmp')
    temporary.write_text(json.dumps(record, indent=2) + '\n')
    temporary.replace(path)
    return record


def require_library(library, target):
    path = library.parent / 'build-manifest.json'
    if not path.is_file():
        raise RuntimeError('Rebuild mbedTLS with the shared threaded configuration: ' + str(library))
    record = json.loads(path.read_text())
    extra = [ROOT / 'tools/mbedtls_ios6_time.c'] if target == 'armv7-apple-ios6.0' else []
    if (not record.get('complete') or record.get('target') != target or
            record.get('config_sha256') != sha256(HEADER) or record.get('library_sha256') != sha256(library) or
            inputs(target, record.get('flags', []), extra)['input_fingerprint'] != record.get('input_fingerprint')):
        raise RuntimeError('Stale/mismatched mbedTLS library or config: ' + str(library))
    return record
