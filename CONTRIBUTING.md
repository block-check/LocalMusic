# Development

Read [AGENTS.md](AGENTS.md), [README.md](README.md) and the
[current backlog](docs/USER_BACKLOG.md) before changing behavior. Original code
uses MIT; third-party exceptions are listed in [LICENSING.md](LICENSING.md).

## Checks from a fresh checkout

Python 3.10+ and a C compiler are sufficient for the portable tests:

```sh
python3 tools/test_all.py --unit-only
```

Four LLVM-based native harness tests skip if the bootstrapped LLVM tools are
absent. CI also compiles their production C rules directly with the host compiler.
The full host/TLS suite needs the local toolchain and GNUstep dependencies:

```sh
python3 tools/bootstrap_toolchain.py
python3 tools/bootstrap_host_tests.py
python3 tools/test_all.py
```

Build requirements and SDK provenance are in
[BUILD_TOOLCHAIN.md](docs/BUILD_TOOLCHAIN.md). SDKs are never installed by CI or
committed. A successful Linux build is not an iOS runtime test. No emulator is
started by CI or by the normal test targets.

## Account tests

Normal tests use synthetic credentials and loopback servers. Real network
checks are opt-in in [live-tests/](live-tests/README.md). Keep `.env.local`
private, mode0600 and untracked. Do not add an account token to GitHub Actions
secrets or PR workflows. Missing token must produce SKIP, not a login attempt.

## Changes and reports

Explain the user-visible behavior, relevant checks and what still needs phone
verification. Include the app version and sanitized diagnostic stages for bugs;
never attach tokens, signed URLs or private API responses. Keep the backlog
current and avoid closing physical-device bugs based only on fixtures.

Release packaging and upload instructions are in [RELEASING.md](docs/RELEASING.md).
