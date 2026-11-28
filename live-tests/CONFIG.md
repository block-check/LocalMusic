The live-test coordinator imports `load_token` and `save_token` from config.py.
The loader/writer never prints tokens, puts them in command-line arguments,
attaches them to error messages/args or stores them in a module-level credential
variable. The caller must keep the returned string private and never log frame
locals or token-bearing objects.
The OAuth coordinator transfers it through private unnamed pipes and reports
only public codes/status. This module performs no network or OAuth operations.

`load_token(env_path=ROOT / '.env.local', environ=None)` returns a string or None.
A present YANDEX_MUSIC_TOKEN environment key wins over the file, including an
empty string (None). Missing/empty credentials mean SKIPPED, not a successful
authenticated test. Invalid/unsafe configuration raises TokenConfigError, a
ValueError subclass with a generic secret-free message. Tests can pass an
explicit environment mapping and path; there is no environment/path expansion.
No other credential location is searched.

The file grammar is one exact `YANDEX_MUSIC_TOKEN=value` line, with at most one
final LF. Empty file/line/value means no token. One matching outer quote pair
(single or double) is optional; interior bytes are literal. The writer always
uses a double outer pair, so even quotes inside a token round-trip literally.
There is no escaping, comment removal, interpolation, eval, shell or source.
Do not `source` this private file or feed it to a shell/general dotenv expander.
Tokens are at most8192 visible ASCII characters (0x21–0x7e), without spaces,
CR/LF, NUL, DEL or Unicode. Files are bounded to16KiB before reading.

Both operations reject symlink/non-regular files, another owner, hardlinks and
any group/other permission bits. Reads open nonblocking with O_NOFOLLOW (a FIFO
cannot hang the loader); metadata is checked before/after the bounded read.
The immediate parent directory is opened without following a symlink. Explicit
paths are allowed only because the caller supplied them; the default is the
single project-local .env.local file.

`save_token(token, env_path=...)` never reads existing file contents. It checks
metadata, creates a random private0600 temporary in the same directory (its .env.* name stays gitignored even after
an unclean exit), handles
partial/EINTR writes, fsyncs the file, rechecks the existing entry's identity,
and atomically replaces it using directory-relative descriptors. It then fsyncs
the directory. Failures before replacement preserve the previous complete file
and remove the temporary. A directory-fsync failure after replacement cannot
promise durability or roll back the already committed replacement; the caller
gets a generic failure and may retry. Empty string explicitly stores an empty
credential, subsequently returned as None. Directory creation is never implicit.

`python3 -m unittest discover -s tests -p test_live_config.py -v` passes15 tests,
using only synthetic credentials and TemporaryDirectories: grammar/bounds,
ENV precedence/empty, literal shell-looking text, owner/perms, symlink/hardlink/
FIFO rejection, partial/interrupted I/O, changed-entry guard, atomic failure
preservation, cleanup and secret-free errors. These tests never access the
real .env.local, authenticate, contact a server or launch an emulator.
