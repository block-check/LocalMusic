# Cancelling stream preparation

`streamURLForTrackID:completion:` now returns an autoreleased `LMAPIRequest`.
A UI owner that stores it must retain it and cancel/release the previous handle
before selecting another track, resetting its account or tearing down. Keep the
existing generation guards: cancellation does not undo an already delivered
callback or a completed playback action.

The composite covers authenticated download-info and unauthenticated CDN metadata.
Cancellation stops its current transport, prevents a late API response from
starting a CDN request, and suppresses its completion. The handle owns the user
completion separately from transport callbacks, releasing it on cancellation or
terminal completion. Stage identities handle synchronous fixture callbacks as
well as asynchronous production delivery; an older stage cannot overwrite the
new current child operation. Successful or failed terminal completion runs once
on the main thread. Existing callers may ignore the return value.

The transport worker owns SSL state and socket closure. `cancel` sets the normal
NSOperation flag and calls `shutdown(SHUT_RDWR)` on the active socket while
holding the same lock used to clear that descriptor before worker cleanup. It
never frees SSL state or closes a descriptor from the cancelling thread. Clearing
before close prevents a later cancellation from shutting down a descriptor reused
by another request. Cancellation after socket connect but before registration is
checked when registering the descriptor. The worker reports cancellation as
NSURLErrorCancelled rather than successful truncated/empty data.

Cancellation can interrupt an established TLS read instead of waiting for its
15-second read timeout. Connection establishment polls cancellation at roughly
one-second intervals. `getaddrinfo` remains a blocking system call without a
portable cancellation mechanism here; a stalled resolver can still occupy a
worker until it returns. Do not describe this as guaranteed instant cancellation
in all network states. Proxy media streaming uses its existing stop callback;
this change targets queued API/metadata preparation, not a new streaming protocol.

The working XML/JSON download parser, HEX timestamp handling, signed URL MD5,
HTTPS/CDN checks, authorization isolation and header profile were left unchanged.

Validation executes production code:

- API contract suite:120 checks passed. Deferred transport fixtures model two
  occupied slots; cancelling old handles admits the latest request, cancels the
  metadata child after stage transition, ignores late API/CDN callbacks, prevents
  unwanted CDN stages and delivers terminal success once.
- Local TLS suite:57 checks passed. A real mbedTLS response with an eight-second
  delayed body was cancelled after500ms and returned -999 in less than three
  seconds, with HTTP200 response headers already received. Three subsequent requests in the same process succeeded. This uses
  temporary local certificates/DNS wrapping only in the test executable.
- ARMv7 iOS6.1 SDK syntax checks with -Wall -Wextra -Werror passed for API and
  transport implementations.

These are host/compile results. Interactive rapid track switching on iOS still
requires verification. No user token or external music service was used by the
new tests.

## Reserved playback preparation capacity

Cover/lyrics requests still use the ordinary two-worker HTTP queue. They are not
owned by the stream preparation handle and can occupy both workers after a page
or track change. Therefore cancelling obsolete stream handles alone did not
reserve capacity for the next selection.

Stream resolution handles now carry an internal immutable playback flag. Their
API and metadata requests receive a private NSURLProtocol request property,
`LocalMusic.PlaybackPreparation`. The SAME sendRequest entry point routes only
marked requests to a reserved queue with at most two workers; the ordinary queue
remains bounded at two. This allows a new UI preparation beside one current
proxy URL refresh. Account, search, Like writes, cover/lyrics and downloads remain
ordinary work. The property is never serialized as an HTTP header, and changes
no origin, body, authentication, redirect or TLS policy. The two asynchronous
queues together permit at most four operations; existing synchronous proxy media
workers are separate and are not included in that count.

Current proxy refreshes also use stream resolution, so their own composite handle
must be cancelled when their proxy stops. Caller generation guards remain
necessary. Queued/active obsolete UI preparations must still be cancelled, rather
than accumulating inside the reserved queue. Blocking getaddrinfo remains
uncancellable, and a genuinely stalled playback resolver can still occupy its
reserved worker. This does not promise instantaneous switching in every network
state or establish real-device performance/memory budgets.

Additional host proof: API158 checks and real local TLS80 checks passed. Two
ordinary TLS responses received HTTP200 headers and then held their bodies for
eight seconds. A marked playback request finished in under three seconds before
the blockers were released; an unmarked third request stayed queued and recovered
after cancellation freed ordinary capacity. Actual server request order was
blocked, blocked, playback, ordinary, and no scheduling property appeared on the
wire. API tests verify BOTH stream stages are marked and Like writes are not.
ARMv7 iOS6 SDK -Werror syntax checks passed; the working download parser remained
byte-identical. Interactive iOS P01 confirmation remains outstanding.
