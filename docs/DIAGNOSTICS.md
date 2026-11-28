LocalMusic saves best-effort own-process exception diagnostics and a bounded
search-stage trace. Startup `[LMDiagnosticReport install]` installs only the
NSException handler; it does not modify an existing search trace. The native
Account → Diagnostics viewer reads both own files, displays sanitized text,
and provides explicit Copy and Delete Reports actions. No OS CrashReporter
access, network request, upload or extra entitlement is used.

`+[LMDiagnosticReport recordSearchPhase:bytes:items:]` accepts exactly:
ui-submit, request-scheduled, request-start, response-received,
json-parse-start, json-check-passed, json-parsed, search-completion, render-start,
render-complete, request-error. ui-submit starts a new trace. Other phases
before the first ui-submit in a new process are ignored, preserving the prior
launch's evidence. Root integration should discard stale/cancelled callbacks;
overlapping requests may otherwise interleave these advisory stages. No query,
URL, response body, token, account identifier, title, artist or track ID is an
argument or a persisted field. Unknown phase strings are ignored.

Documents/own-search-trace.json atomically stores the latest24 events, at
most4096 bytes. Each event has only a canonical phase, numeric bytes/items and
own-process resident bytes. The build identifier is constant app version/build.
Bytes/items are capped at100MiB/1,000,000; zero may mean unavailable. On iOS the
resident sample comes from task_info(mach_task_self(), TASK_BASIC_INFO). It is
a stage sample, not a peak-memory measurement; zero is displayed as unavailable.
Host tests do not claim to measure iOS RSS. Each phase writes a small snapshot,
not a chunk-by-chunk log, timer, append-only history or response copy. Atomic
replacement preserves the previous complete snapshot if a later write fails;
writing remains best effort, not a power-loss persistence guarantee.

Documents/own-exception.json remains limited to16KiB: an allowlisted exception
name, canned reason category, constant build, at most32 numeric return
addresses, and main-image UUID/base/slide. Arbitrary exception reason/name,
userInfo and stack symbols are omitted. Exact matching executable/symbol
artifacts are required for offline symbolication; framework frames are limited
because only the main image is recorded.

Both readers enforce their size limits, reject symlinks and non-regular files,
open nonblocking to avoid a forged FIFO hanging Diagnostics, bound JSON nesting
and reapply field allowlists before display/copy. Unknown JSON fields and raw
stored reason text are not copied. Delete Reports unlinks only these two fixed
own files and discards pending in-memory trace state; later callbacks cannot
recreate a deleted trace until another ui-submit. The screen has no editable
field, hidden copying or automatic upload.

No native-signal handler was added. NSException capture does not catch native
SIGSEGV/EXC_BAD_ACCESS, non-exception SIGABRT, jetsam, watchdog exits, process
kills, deadlocks or power loss. Memory corruption/allocation failure can also
prevent exception reporting. A missing report, last recorded phase or a high
RSS sample does not prove a crash cause or that jetsam occurred. A pre-existing
NSException handler is chained; its behavior is outside this module.

Validation: `python3 tools/run_host_diagnostics_tests.py` runs the actual
App/LMDiagnosticReport.m on GNUstep:105 checks pass. Tests cover exception and
trace redaction, numeric/phase bounds, malformed/oversized/deep JSON, actual
atomic trace writes and24-event retention, preserving a prior trace before a
new Search, read-only loading, combined display, deleting both reports,
post-delete callbacks, symlink isolation and nonblocking FIFO rejection. Host
Documents lookup is interposed only in the test executable to a temporary
fixture directory. Genuine user documents are never read/written, no exception
handler is installed and no process is deliberately crashed. Both production
modules compile ARMv7/iOS6.0 with iPhoneOS6.1 SDK under `-Wall -Wextra -Werror`.
Actual iOS RSS, file protection, native UI/clipboard and crash persistence remain
runtime-unverified. Emulator work remains cancelled; no new VM was used.

`json-check-passed` marks successful completion of the bounded JSON precheck.
It does not mean decoding or rendering completed, and does not establish the
cause of a later native fault. The phase stores only the same numeric metadata.
