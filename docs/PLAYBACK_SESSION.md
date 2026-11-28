# Playback session restoration

At launch, a valid saved session restores the current track, source queue,
shuffle permutation/history, repeat mode and playback position. The app stays on its ordinary collection screen; the Player opens only when
the user presses Player. Restoration creates an empty, paused AVPlayer: it neither resolves a
stream URL nor starts audio. Cover/lyrics and account metadata can still load
normally. Playback starts only after an explicit playback control action.

Pressing Play resolves a fresh signed media URL. Once its AVPlayerItem is ready,
the app seeks to the checkpoint and starts playback only if that same playback
generation is still current. Pause, track switches, account reset and other
playback invalidate late completions. The portrait Player displays the restored
time while no player item exists; its seek slider stays disabled until an item
has a known duration. A failed or externally cancelled seek leaves playback paused.

Sessions are saved after successful track setup, pause, resume, background and
termination notifications. During an in-progress track switch, a queue index
that does not match the actual current track cannot overwrite the checkpoint.
There is no continuous disk-write timer, so an unexpected foreground crash may
lose progress since the last checkpoint. Explicit account reset deletes the file.

Storage is a version-1 binary property list at
`Library/Application Support/LocalMusic/playback-session.plist`. Each save uses
a unique mode-0600 temporary file, bounded writes, fsync and atomic rename;
failed saves leave the previous complete snapshot intact. Loading uses
O_NOFOLLOW and checks a regular owner-owned single-link file, positive length
and a 2 MiB maximum. The destination directory itself must be a real directory
owned by the current process user, not a symlink. Caller-provided absolute test
directories use the same code path.

A binary-plist object-graph preflight rejects invalid offsets, cycles, nesting
deeper than eight levels and excessive references before Foundation parses the
file. Validation then requires at most 1,000 tracks, valid numeric track IDs,
a consistent queue permutation/current index/position, supported repeat/shuffle
values, a finite position from zero through seven days, a short origin label,
and the version/account discriminator. Artists/albums have fixed nested schemas
and at most 16 entries each, with a 20,000-record aggregate metadata budget. Malformed snapshots are ignored without autoplay.

Saved track metadata is allowlisted: id, title, artists (id/name), albums
(id/title/artists/coverUri), and coverUri, plus the two optional boolean lyricsInfo availability hints. Malformed hints are ignored. Only public HTTPS avatars.yandex.net
cover addresses without credentials/query/fragment are retained; title/name
lengths are bounded. OAuth/header fields, API payloads, signed stream/download
URLs, cookies, audio and lyrics are not persisted. Account name/email shown in
the Account menu are separate memory-only values and never enter this file.

The account binding is a 32-byte HMAC-SHA256 discriminator of the current
Keychain token with a fixed public version label. The token itself is not
stored. Another token or a missing token cannot load this session; token renewal
may conservatively discard restoration even for the same user. This binding is
not an encryption or a tamper-proof signature. All loaded metadata is validated
as untrusted input. The app never logs session contents.

`LMPlaybackQueue -sessionState` and `-initWithTracks:sessionState:` preserve the
exact existing order and position, so previous/next and repeat-all traversal
continue identically. `LMPlaybackSession` accepts a directory parameter for
isolated tests; the UI always uses `+defaultDirectory`.

Validation uses `tools/run_host_session_tests.py` for actual Foundation model
and real temporary-filesystem operations, plus the existing queue suite. Cases
include roundtrip/shuffle traversal, account boundary, metadata stripping,
invalid times/IDs/types, corrupt/truncated/oversized/deep plists, invalid queue
permutations, symlinks, deletion and failed-write preservation. UI is compiled
against iPhoneOS 6.1 for ARMv7; no emulator or device playback verification is
claimed by these tests.
