# Media cache and next-track prefetch

The cache lives in the app's `Library/Caches/Media` directory. It stores recently
completed MP3 files, cover images and successful parsed lyrics. It is disposable
cache, not an offline-download library; iOS may remove it.

## Settings

In **iPhone Settings → LocalMusic**:

- **Cache Capacity:** Off, 32, 64, 128 or 256 MiB; default 128 MiB. Audio, covers,
  lyrics and temporary writes share this limit. Oldest unused entries go first.
- **Prefetch Next Track:** enabled by default. It fetches one known next item
  from the current queue, following its shuffle/repeat order.
- **Clear Cache on Return:** clears the cache when the app becomes active and
  resets the switch. Settings bundles do not provide a custom action-button
  callback; **Account → Clear Cache** in the app performs immediate clearing.

Changes apply when returning to the app. A currently playing cached file stays
pinned until its player item is released; clear hides it from new lookups and
deletes it after release. Lowering the limit can temporarily retain that pinned
file above the new limit. No new entries are admitted while the pinned bytes
leave insufficient room.

## Streaming and caching

Playback remains progressive. The local proxy forwards incoming bytes to
AVPlayer while writing an optional disk copy in small chunks; a cache write
failure does not stop playback. Only successful complete 200 responses or 206
responses covering the entire representation are committed atomically. Short
probe/seek ranges, truncated streams, canceled requests and stale generations
are discarded. An existing complete audio entry can be played directly through
a pinned local file URL; opaque audio filenames retain an `.mp3` type hint.

Keys are derived from kind/identifier and account token without storing the
token or signed media URL. Audio and lyrics are account-scoped; public cover
images use their canonical resource identifier. Sign-out clears cache state.
Clear invalidates in-flight writers so a late completion cannot refill it.
The cache also bounds entry count and simultaneous temporary writers.

## Prefetch

After the selected track is ready and playing, a delayed background job fetches
the next known track's cover, lyrics and complete MP3 sequentially. Metadata
uses a separate content-client instance. Missing lyrics or artwork do not block
the audio step. Cache hits avoid the corresponding network requests.

New selection, pause, account reset, clear, configuration changes and memory
pressure cancel obsolete prefetch work. Prefetch never advances the queue or
changes the playing item. Repeat One does not prefetch the current track again.
It does not invent a next My Wave batch when the queue has no known next item.
Large files or responses without a usable complete length may skip audio
prefetch. Foreground playback remains available.

## Media redirects and diagnostics

Player also retains one completed current cover while its controller is alive.
Repeated notifications and lock/unlock do not clear that image before a reload.
The current cover remains available if the general content cache is purged or
the network is unavailable. A different cover URI replaces this retained state;
it is not an unbounded history cache. Pending loads are canceled on deactivation
and retried on return, with stale callbacks excluded by request generation.

A real production-transport probe on 2026-12-24 resolved an audio link but
received HTTP 308 instead of audio. The old proxy translated that into 502,
which appeared on iOS as AVFoundationErrorDomain -11800.

Streaming media requests now explicitly opt into at most three 307/308 redirects
within the existing trusted Yandex media-host families. Every target requires
HTTPS/443, no credentials or fragment, and normal CA/hostname validation.
Only Accept, Range and If-Range survive a hop. Signed audio can originate at
`api.music.yandex.net/get-mp3/`; this credential-free route is the sole API-host
exception. Ordinary API/OAuth requests, artwork and lyrics do not opt in, and
the API host remains forbidden as a redirect destination. Marked media requests
reject Authorization and request bodies before networking.
Loops, excessive chains, duplicate/missing Location,
untrusted hosts and HTTP downgrade are rejected.

Player errors include bounded numeric AVFoundation/OSStatus/transport causes
and a fixed proxy failure message. Signed URLs, cookies, token values, server
bodies and arbitrary underlying-error text are not included.

## Verification limits

Host cache, queue, content/prefetch and loopback TLS contracts exercise the
implementation with synthetic data. They are not an iOS emulator. After renewed
user authorization on 2026-12-24, real account/CDN tests exposed the missing
API-host audio exception in 0.2.9. With the correction, the production transport
and loopback proxy passed GET/HEAD Range checks for the first two bytes, 64 KiB
and the final 32 bytes; a direct 64 KiB MP3 sample also passed. This verifies
bounded real audio delivery, not AVPlayer decoding or complete playback.
UIKit, Settings integration and AVPlayer still require phone feedback.
