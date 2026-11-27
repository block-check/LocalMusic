LocalMusic captures a best-effort, own-process uncaught Objective-C exception
report. Install once at normal startup with `[LMDiagnosticReport install]`.
This uses the app's Documents directory and a constant identifier composed from
its bundle version/build. For an explicit constant identifier, the original
`installInDirectory:buildIdentifier:` API remains available and rejects paths
outside this app's Documents directory.

Present the native viewer by pushing `[[LMDiagnosticsController alloc] init]`
onto the existing navigation controller. It provides a read-only report with
Copy and Delete Report actions. No sign-in, SSH, OS crash-report access, extra
entitlement, network request or upload is involved. Copy writes only the
sanitized displayed text, only after an explicit tap. Delete removes only
Documents/own-exception.json.

Capture overwrites that one atomic JSON file, at most16KiB. Fields are a
short allowlisted exception name, a canned reason category, bounded constant
build identifier, at most32 numeric return addresses, and the own main image's
UUID/base/slide. Arbitrary exception reason/name/userInfo and symbol strings
are omitted because they can contain tokens, queries, URLs or account data.
Reading is also capped at16KiB, rejects file symlinks/non-regular files and
excessive JSON nesting, and reapplies the field allowlist before display/copy.
Unknown JSON keys and arbitrary stored reason text are never copied.

This is not a general crash reporter. No signal handler is installed. Jetsam,
watchdog exits, SIGSEGV/EXC_BAD_ACCESS, non-exception SIGABRT, process kills,
deadlocks and power loss are not captured. Runtime corruption or allocation
failure may prevent even an NSException report. An absent report is not proof
that no crash occurred. A previous uncaught-exception handler is chained; its
behavior is outside this module. Matching exact executable/symbol artifacts
and the image UUID are needed for offline symbolication; framework frames are
limited because this module records only the main image.

Validation: `python3 tools/run_host_diagnostics_tests.py` executes the actual
App/LMDiagnosticReport.m module on GNUstep:56 checks pass. They cover redaction,
frame/image/build bounds, hostile persisted fields, malformed/oversized/deep
JSON and the outside-Documents installation guard. Tests never install the
handler, crash a process or write a genuine report. Both production modules
compile for ARMv7/iOS6.0 with iPhoneOS6.1 SDK and `-Wall -Wextra -Werror`.
UIKit presentation, actual iOS exception persistence/protection and clipboard
behavior have not been runtime-tested. Emulator work remains cancelled; no
new VM was used for these checks. Do not deliberately crash the production app
to test reporting; any eventual end-to-end capture test needs a separate fixture.
