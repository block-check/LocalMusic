# Instructions for contributors and coding agents

## Target and architecture

- Target iPhone 3GS, ARMv7, iOS 6.1.6 with jailbreak; minimum deployment iOS 6.0.
- Keep Objective-C manual reference counting and Blocks ownership correct.
  Build against the real iPhoneOS 6.1 headers; avoid newer UIKit APIs.
- Own application text is English. Repository explanations may be Russian.
- Use direct Yandex API/OAuth and validated Yandex media/CDN hosts. Do not add
  a third-party token service, telemetry or application backend.
- Keep TLS certificate/hostname verification, HTTPS and redirect restrictions.
  OAuth belongs only on the API/OAuth request paths that explicitly need it;
  never forward it, cookies or the client marker to signed CDN resources.
- Device login must explicitly request `music:content music:read music:write`.
  Read-only live-test login requests only `music:content music:read`.
  Never omit scope or request payments/messaging/account-wide rights.

## Existing product decisions

- Maintain `docs/USER_BACKLOG.md`; distinguish implemented, released,
  locally tested and confirmed on the phone.
- Preserve the working keyboard swipe behavior; no extra dismissal button.
- Collection uses native UIActionSheet. Repeat belongs in Player, not Collection.
- Restore the last track/queue paused without opening Player on startup.
- Keep completed current artwork across lock/unlock and repeated metadata
  notifications. Cancel stale loads and retry missing artwork on activation;
  do not replace the same already displayed cover with a placeholder.
- Foreground playback recovery must preserve explicit Pause and healthy
  background audio. Rebuild failed AVPlayer items rather than replaying them;
  bound automatic recovery and invalidate delayed work on new user actions.
  An empty-buffer/stall flag alone must not replace advancing audio. Observe
  the playback clock across the foreground grace interval first.
- Player My Wave uses a fixed `track:<seed>` station; continuation queue IDs
  do not replace the seed. Persist the optional seed in the playback session.
  My Wave appears only in portrait Player. Landscape has no My Wave or Shuffle;
  Done and Like/Liked are plain blue text in the same right-side vertical column.
- Artwork flips only on a real track change after replacement loading:
  Previous goes right, other changes left; activation of the same track does
  not animate. Preserve already decoded artwork on repeated updates.
- Build previews consume shared LMPlayerLayout geometry and remain visibly
  labeled approximate/not UIKit. Never represent them as device screenshots.
  `build/previews/` contains only version directories; each contains only PNGs.
  Keep technical manifests outside this directory and preserve earlier versions.
- Fresh Liked Tracks results are separate from the restored playback queue.
  Refresh server refs on cold startup and explicit Liked entry, construct a
  fresh queue on selection, and do not interrupt current audio on list refresh.
- New selections must supersede stalled preparation. My Wave appends history.
  Publish selected-track metadata before audio preparation. The selected page
  exists even without a complete cached MP3; cover/lyrics cache loads run
  independently. Keep the AVPlayer identity stable, detach the previous item,
  guard late completions by generation and publish audio phase separately.
  Ready events must not reset cached artwork or reload the same track's content.
- Local Music is optional behind `--local-library`, excluded by default.
- Media redirects are explicit: only streaming307/308, at most three hops,
  validated HTTPS media families and fresh credential-free request headers.
  Do not enable this flag for API/OAuth, cover or lyrics requests.
  The signed credential-free `/get-mp3/` audio origin on api.music.yandex.net
  is an explicit exception; API hosts remain forbidden redirect destinations.
  Marked media requests must reject Authorization and bodies before networking.
- Cache/audio prefetch must stay bounded and optional. Never cache partial audio
  as complete, advance the queue for lookahead, or let old writers refill a
  cleared cache. Keep disk I/O off the UI thread and invalidate delayed prefetch
  scheduling as well as running jobs on cancel/clear/memory pressure.
- Emulator work was canceled by the user. Do not start/resume QEMU or prepare
  more emulator tooling unless explicitly requested. Preserve existing guests.

## Verification

- `make test-unit`: portable Python checks; some LLVM-dependent tests can skip.
- `make test`: full host contracts and loopback TLS integrations after bootstrap.
- `make build` and `python3 tools/verify_build.py build/LocalMusic.ipa`:
  compile/sign/package checks, not proof of iPhone behavior.
- `python3 tools/analyze.py --file ChangedSource.m`: targeted SDK static analysis.
- `python3 live-tests/run.py --test` contacts real services if a token exists.
  Run only when the task authorizes account network testing. Missing token is
  SKIP; never automatically start login. See `live-tests/README.md`.
- Synthetic responses and host tests do not prove UIKit/AVPlayer behavior or
  complete live lyrics. Report these limits accurately.

## Secrets, files and releases

- Never print, commit or attach account tokens, `.env.local`, Keychain data,
  cookies, device codes, signed URLs or personal API response bodies.
- Use `live-tests/config.py` for private token storage; do not source env files,
  put tokens in command arguments, or open the real env file for inspection.
- Keep SDKs, toolchains, original IPA, firmware, audit dumps, logs and build
  products outside Git. Preserve selected reviewed PNG source assets and their
  provenance manifest. Do not delete local artifacts as part of cleanup.
- Keep third-party notices intact. MIT covers original code; imported graphics
  and other third-party resources retain their own rights (see LICENSING.md).
- Version all necessary source, tests, documentation and these instructions.
  Before a release, freeze inputs, run relevant checks, build once and verify
  the manifest against the exact IPA being distributed.
- Put versioned IPA/checksum/validation attachments in `build/releases/`, not
  Git. Releases attach them separately to a Git tag; see `docs/RELEASING.md`.
- Do not push, publish a release, or contact other people unless requested.
