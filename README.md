# LocalMusic

Native Yandex Music client for jailbroken iOS 6 devices, with streaming,
collections, artwork and lyrics.

Built for **iPhone 3GS running iOS 6.1.6**. The application uses independent
Objective-C/C sources, manual reference counting and an ARMv7 build targeting
iOS 6.0. It talks directly to Yandex's API and media servers; no companion
backend or third-party token service is required.

This is an independent project, not an official Yandex application. The API and
public OAuth compatibility profile are external dependencies that may change.

## Download and install

Current build: **0.2.8** (build 10).

Locally, the versioned IPA is `build/releases/LocalMusic-0.2.8.ipa`.
Published IPAs belong in the repository's **Releases** section, as attached
files. GitHub's automatically generated source archives are not installable apps.
No GitHub release has been published from this checkout yet.

SHA256 of the current IPA:

```text
b3159fd5394a097334d30436e89b767822830122cace4bfa44dd8a59b44403a8
```

Installation requires a jailbroken device configured to run ad-hoc signed apps.
See [device installation and checks](docs/DEVICE_TEST.md). Successful compilation
and signature checks do not establish installation or playback on every device.

## Features

- Direct search for tracks, artists, albums and playlists.
- Liked tracks and albums, collection browsing, and artist/album/playlist pages.
- Progressive MP3 streaming, seek controls, shuffle, repeat and headset controls.
- My Wave batches append to the queue, preserving previous-track history.
- Cover artwork, LRC/TEXT lyrics, timed-line highlighting and navigation.
- Portrait and landscape Player, with artist navigation.
- Last track, queue and position restore paused without opening Player at startup.
- Optional local Documents library, excluded from the default build and enabled
  with `--local-library`.

Full playback requires the appropriate Yandex service entitlement. The client
uses supported full-track responses rather than substituting previews. See the
[feature/test matrix](docs/TEST_MATRIX.md) and [user backlog](docs/USER_BACKLOG.md)
for incomplete features and device feedback.

## Sign-in and privacy

**No third-party proxy servers or token forwarding.** LocalMusic connects
directly to Yandex's API/OAuth endpoints and Yandex media CDNs; it does not send
your authentication token to a project-operated or third-party server. Tokens
obtained through built-in sign-in have an explicit music-only scope
(`music:content music:read music:write`), without payment or messaging access.
In contrast, [static analysis of YMusic6 version 1.1.60](docs/ORIGINAL_AUDIT.md)
shows that its track/artist search sends the user's Yandex authentication token
in the `Authorization: OAuth ...` header to its own server at
`https://ymusic6.sixlabs.ru/v1/search`.

Choose device-code sign-in and confirm the code on Yandex in a modern browser
on another device. iOS 6 does not need to run the modern login page. The app
explicitly requests only:

```text
music:content music:read music:write
```

The write permission supports liking/unliking tracks. PaymentSDK, messaging,
Disk and unrelated account rights are not requested. Updating the app does not
narrow an existing token: sign out and sign in again to obtain a scoped token.
Manual token import retains the permissions of the token supplied.

The access token is stored in the device's private Keychain. It is never sent to
media CDNs; signed resource requests do not carry account authorization or
cookies. HTTPS certificate and hostname verification remain enabled. The local
`127.0.0.1` streaming proxy runs on the phone itself, not on an external server.
See [authorization details](docs/AUTHORIZATION.md).

## Current status

The user confirmed sign-in and music playback on a physical iPhone 3GS in 0.2.2.
Later fixes still require device feedback. Build 0.2.8 includes music-only OAuth
and accepts the actual singular `music-lyric.s3-private.mds.yandex.net` lyrics
host, which the previous plural-only check rejected.

The full local suite passes, including 134 OAuth checks and 30 connected lyrics
scenarios. Actual read-only requests with the app's CA and production TLS reached
search, account, catalog, artwork and streaming endpoints. Live lyrics produced
a very short LRC response: complete song lyrics are **not yet verified**.
Local/host checks do not establish UIKit, AVPlayer, backgrounding or phone memory
behavior. See [validation records](docs/VALIDATION.md).

## Build

The documented development environment is Ubuntu 24.04 x86_64, including Lima on
an Apple silicon Mac. Python 3.10+ is required. Build dependencies are downloaded
locally into the ignored `toolchain/` directory; an iPhoneOS 6.1 SDK is required.
Review [toolchain sources, SDK requirements and hashes](docs/BUILD_TOOLCHAIN.md).

```sh
python3 tools/bootstrap_toolchain.py
python3 tools/build_mbedtls.py
python3 tools/build.py --check
python3 tools/build.py
python3 tools/verify_build.py build/LocalMusic.ipa
```

Output: `build/LocalMusic.ipa`, ARMv7, minimum iOS 6.0, ad-hoc signed.
Override `SDKROOT`, `CLANG`, `LD64` and `LDID` if using your own tools.
The optional local-library variant is built separately:

```sh
python3 tools/build.py --local-library
```

It writes `build/local-library/LocalMusic.ipa`.

## Tests

Portable Python checks, without an account or SDK:

```sh
python3 tools/test_all.py --unit-only
```

LLVM-dependent C harness tests skip when their tools are absent. GitHub Actions
also executes the production C rules using the host compiler. Full Foundation,
queue, transport and loopback TLS contracts require bootstrapped host libraries:

```sh
python3 tools/bootstrap_toolchain.py
python3 tools/bootstrap_host_tests.py
python3 tools/test_all.py
```

These tests use synthetic credentials and local fixtures. They do not start an
iOS emulator or contact a real account. See [test coverage](docs/TEST_MATRIX.md).
Emulator work was canceled by project decision.

Real read-only API checks are opt-in:

```sh
python3 live-tests/run.py --test
```

Without a token, each component reports **SKIP** and sends no requests. With a
token, the suite contacts Yandex. Store `YANDEX_MUSIC_TOKEN` privately in the
environment or an ignored, mode 0600 `.env.local`; never commit or paste it into
issues. The test login requests only `music:content music:read`. See
[live-test setup and limits](live-tests/README.md).

## Repository and releases

Source, reviewed assets, tests, documentation and [agent instructions](AGENTS.md)
are tracked. Original IPAs, SDKs, downloaded toolchains, build products, audit
dumps and credentials are excluded. Release IPAs and checksum/validation files
are uploaded separately as GitHub Release attachments, not committed to Git.

- [Contributing](CONTRIBUTING.md)
- [Creating and uploading releases](docs/RELEASING.md)
- [Release notes for 0.2.8](docs/releases/0.2.8.md)
- [Original application audit](docs/ORIGINAL_AUDIT.md)
- [Asset provenance](docs/ASSETS.md)

Some historical research and device-feedback documents are in Russian; the
application's own interface text and this README are English.

## License

Original code, tests, tooling and documentation use the [MIT License](LICENSE).
Imported graphics and other third-party material are excluded from that grant
and retain their own rights. In particular, a redistribution license for the
imported legacy artwork has not been supplied. See [license scope and notices](LICENSING.md)
before distributing source or IPA packages. The project grants no rights to
Yandex/Apple trademarks or music content.
