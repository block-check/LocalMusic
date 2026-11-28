"""Private live-test token storage. Never source this file or log returned tokens."""
from collections.abc import Mapping
import errno
import os
from pathlib import Path
import secrets
import stat

ROOT = Path(__file__).resolve().parents[1]
TOKEN_KEY = 'YANDEX_MUSIC_TOKEN'
MAX_FILE_BYTES = 16 * 1024
MAX_TOKEN_BYTES = 8192


class TokenConfigError(ValueError):
    """A deliberately generic error: no credential, file content or path attached."""


def _token(value):
    if not isinstance(value, str) or len(value) > MAX_TOKEN_BYTES:
        raise TokenConfigError('Invalid live-test credential configuration.')
    if any(ord(c) < 33 or ord(c) > 126 for c in value):
        raise TokenConfigError('Invalid live-test credential configuration.')
    return value or None


def _parts(path):
    failed = False
    try:
        value = Path(path)  # Deliberately no expanduser/expandvars/resolve.
        name = value.name
        if name in ('', '.', '..'):
            failed = True
    except (TypeError, ValueError):
        failed = True
    if failed:
        raise TokenConfigError('Invalid live-test credential configuration.')
    return value.parent, name


def _private(info):
    return (stat.S_ISREG(info.st_mode) and info.st_uid == os.geteuid() and
            info.st_nlink == 1 and not stat.S_IMODE(info.st_mode) & 0o077 and
            0 <= info.st_size <= MAX_FILE_BYTES)


def _open_parent(parent):
    return os.open(parent, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW | os.O_CLOEXEC)


def _existing(directory, name):
    """Check metadata only; the writer never reads an existing credential."""
    descriptor = None
    try:
        try:
            descriptor = os.open(name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK | os.O_CLOEXEC,
                                 dir_fd=directory)
        except FileNotFoundError:
            return None
        info = os.fstat(descriptor)
        if not _private(info):
            raise TokenConfigError('Unsafe live-test credential file.')
        return info.st_dev, info.st_ino
    finally:
        if descriptor is not None:
            os.close(descriptor)


def _parse(data):
    if data.endswith(b'\n'):
        data = data[:-1]
    if not data:
        return None
    prefix = (TOKEN_KEY + '=').encode('ascii')
    if (not data.startswith(prefix) or any(c < 32 or c > 126 for c in data)):
        raise TokenConfigError('Invalid live-test credential configuration.')
    value = data[len(prefix):]
    if value[:1] in (b'"', b"'"):
        if len(value) < 2 or value[-1:] != value[:1]:
            raise TokenConfigError('Invalid live-test credential configuration.')
        value = value[1:-1]
    return _token(value.decode('ascii'))  # Byte validation above makes decoding non-throwing.


def load_token(env_path=ROOT / '.env.local', environ=None):
    """Return a token privately, or None (caller reports SKIPPED, never a failure).

    A present environment key wins, including an explicitly empty value. Files
    accept exactly KEY=value and at most one final LF; outer quote pairs are
    literal delimiters, with no shell escaping, comments or expansion.
    """
    environment = os.environ if environ is None else environ
    if not isinstance(environment, Mapping):
        raise TokenConfigError('Invalid live-test credential configuration.')
    if TOKEN_KEY in environment:
        return _token(environment[TOKEN_KEY])
    parent, name = _parts(env_path)
    directory = descriptor = None
    result = None
    failed = False
    try:
        directory = _open_parent(parent)
        descriptor = os.open(name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK | os.O_CLOEXEC,
                             dir_fd=directory)
        before = os.fstat(descriptor)
        if not _private(before):
            raise TokenConfigError('Unsafe live-test credential file.')
        chunks = []
        length = 0
        while True:
            try:
                block = os.read(descriptor, min(4096, MAX_FILE_BYTES + 1 - length))
            except InterruptedError:
                continue
            if not block:
                break
            length += len(block)
            if length > MAX_FILE_BYTES:
                raise TokenConfigError('Invalid live-test credential configuration.')
            chunks.append(block)
        after = os.fstat(descriptor)
        if not _private(after) or (before.st_dev, before.st_ino) != (after.st_dev, after.st_ino):
            raise TokenConfigError('Unsafe live-test credential file.')
        result = _parse(b''.join(chunks))
    except FileNotFoundError:
        result = None
    except (OSError, ValueError):
        failed = True
    finally:
        for fd in (descriptor, directory):
            if fd is not None:
                try:
                    os.close(fd)
                except OSError:
                    failed = True
    if failed:  # Raise outside except: underlying errors cannot retain raw file bytes as context.
        raise TokenConfigError('Unable to load private live-test credentials.')
    return result


def save_token(token, env_path=ROOT / '.env.local'):
    """Atomically save only the explicit token; never reads current file content.

    Empty string writes an empty credential (subsequent load returns None).
    Failure before replace preserves the previous complete file. A directory
    fsync failure after replace cannot promise durability or roll back commit.
    """
    _token(token)
    payload = (TOKEN_KEY + '="' + token + '"\n').encode('ascii')
    parent, name = _parts(env_path)
    directory = descriptor = None
    temporary = None
    failed = False
    try:
        directory = _open_parent(parent)
        original = _existing(directory, name)
        temporary = '.env.live-token-' + secrets.token_hex(16) + '.tmp'
        descriptor = os.open(temporary, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW | os.O_CLOEXEC,
                             0o600, dir_fd=directory)
        os.fchmod(descriptor, 0o600)
        offset = 0
        while offset < len(payload):
            try:
                count = os.write(descriptor, payload[offset:])
            except InterruptedError:
                continue
            if count <= 0:
                raise TokenConfigError('Unable to save private live-test credentials.')
            offset += count
        os.fsync(descriptor)
        info = os.fstat(descriptor)
        named = os.stat(temporary, dir_fd=directory, follow_symlinks=False)
        if not _private(info) or (info.st_dev, info.st_ino) != (named.st_dev, named.st_ino):
            raise TokenConfigError('Unsafe live-test credential file.')
        if _existing(directory, name) != original:
            raise TokenConfigError('Live-test credential file changed; retry.')
        os.replace(temporary, name, src_dir_fd=directory, dst_dir_fd=directory)
        temporary = None
        os.fsync(directory)
    except (OSError, ValueError):
        failed = True
    finally:
        if descriptor is not None:
            try:
                os.close(descriptor)
            except OSError:
                failed = True
        if temporary is not None and directory is not None:
            try:
                os.unlink(temporary, dir_fd=directory)
            except OSError:
                pass
        if directory is not None:
            try:
                os.close(directory)
            except OSError:
                failed = True
    if failed:
        raise TokenConfigError('Unable to save private live-test credentials.')
