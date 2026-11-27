# Player session cache

`LMContentClient` keeps exactly one successful cover and one successful lyrics
result in memory. Reopening the player for the same track reuses them without
an HTTP request. Title, artists and other track metadata already remain in the
online controller's current-track dictionary. Nothing is restored after an app
restart, and this change does not add offline playback or a disk cache.

The cover entry is an immutable `NSData` snapshot, keyed by the validated,
canonical HTTPS cover URL, limited to 2 MiB. Lyrics use the normalized numeric
track ID and an account discriminator derived with HMAC-SHA256 from the current
Keychain token. The fixed HMAC label is public, not a credential. Only the
32-byte discriminator enters cache state; the cache never retains the raw token,
writes files, preferences or logs. Token changes invalidate the lyrics entry
when accessed; explicit account reset also purges both entries.

Lyrics are held as an immutable binary property-list byte buffer, at most
2 MiB, and decoded to immutable Foundation objects on a cache hit. This keeps
the retained cache within 4 MiB of content bytes, plus short keys and small
object overhead. The existing lyrics parser's input and event limits continue
to apply. Serialization also prevents a consumer mutating its original parsed
result from changing a later cache hit. Errors, empty/oversized covers and
unsuccessful lyrics are not cached.

Each request advances its cache generation. Late responses still complete for
the original consumer, whose UI has its own generation checks, but cannot
replace an entry requested more recently. Lyrics additionally validate the
account before metadata processing, fallback requests, CDN processing and
result delivery. A response from a previous account is rejected instead of
being displayed or cached, and cannot trigger a fallback using another account.
Cover requests remain public and contain no OAuth header.

`-purgePlayerCache` releases both entries and invalidates pending cache writes.
Call it on memory warning and explicit account reset; the app delegate and
account-reset flow provide these hooks. It does not cancel requests or stop
playback. A response already in flight may still reach its consumer but cannot
repopulate the cache following a purge.

Validation: `python3 tools/run_host_content_tests.py` executes the actual client
and parser with fixture-only transport. Cache cases cover canonical keys,
immutable snapshots, bounded covers, misses/errors, single-entry replacement,
out-of-order responses, account changes during metadata/CDN loading, logout,
and purge during requests. This is a host Foundation contract test, not a
physical-device playback or TLS test. The implementation is compiled separately
against the iPhoneOS 6.1 SDK for ARMv7.
