# LocalMusic

[Download IPA — v0.2.14](https://github.com/block-check/LocalMusic/releases/download/v0.2.14/LocalMusic-0.2.14.ipa)

Native Yandex Music client for jailbroken iOS 6 devices, with streaming,
collections, artwork and lyrics.

Built for **iPhone 3GS running iOS 6.1.6**. The application uses independent
Objective-C/C sources, manual reference counting and an ARMv7 build targeting
iOS 6.0. It talks directly to Yandex's API and media servers; no companion
backend or third-party token service is required.

## Features

Sign-in and music playback tested on a physical **iPhone 3GS running iOS 6.1.6**.

| Collection | Liked tracks | Player |
| :---: | :---: | :---: |
| <img src="docs/screenshots/collection.png" alt="Collection menu on iPhone 3GS" width="240"> | <img src="docs/screenshots/liked-tracks.png" alt="Liked tracks on iPhone 3GS" width="240"> | <img src="docs/screenshots/player.png" alt="Player on iPhone 3GS" width="240"> |

<p align="center">
  <img src="docs/screenshots/player-landscape.png" alt="Landscape Player on iPhone 3GS" width="760">
</p>

- Direct search for tracks, artists, albums and playlists.
- Liked tracks and albums, collection browsing, and artist/album/playlist pages.
- Progressive MP3 streaming, seek controls, shuffle, repeat and headset controls.
- My Wave batches append to the queue, preserving previous-track history;
  portrait Player can start track-based radio from the current track.
- Cover artwork, LRC/TEXT lyrics, timed-line highlighting and navigation.
- Portrait and landscape Player, with artist navigation.
- Bounded on-device audio, artwork and lyrics cache, with next-track prefetch
  and controls in iPhone Settings → LocalMusic.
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
your authentication token to a project-operated or third-party server.

**Warning**: Static analysis of another popular project [YMusic6](https://github.com/kvertizol/YMusic6)
shows that it sends user's Yandex authentication token
in the `Authorization: OAuth ...` header to its own server at
`https://ymusic6.sixlabs.ru/v1/search`. OAuth token may grant access to PaymentsSDK. I strongly recommend **NOT USING YMusic6**.

Choose device-code sign-in and confirm the code on Yandex in a modern browser
on another device. iOS 6 does not need to run the modern login page. The app
explicitly requests only:

```text
music:content music:read music:write
```

Music write access enables likes; no payment or unrelated account permissions
are requested. The token stays in the device's Keychain and is never sent to
media CDNs.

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
Builds also generate [Player layout previews](docs/UI_PREVIEWS.md) in
`build/previews/` for review without installing the app.
PNG generation requires ImageMagick `convert`.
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

## License

Original code, tests, tooling and documentation use the [MIT License](LICENSE).
Imported graphics and other third-party material are excluded from that grant
and retain their own rights. In particular, a redistribution license for the
imported legacy artwork has not been supplied. See [license scope and notices](LICENSING.md)
before distributing source or IPA packages. The project grants no rights to
Yandex/Apple trademarks or music content.
