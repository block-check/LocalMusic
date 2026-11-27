# Track Like writes and liked albums

The API layer supports these direct Yandex Music requests, independently of any
UI activation. No separate backend is needed. Primary protocol references:
[Like methods](https://github.com/MarshalX/yandex-music-api/blob/main/yandex_music/_client/likes.py)
and [Like wrapper model](https://github.com/MarshalX/yandex-music-api/blob/main/yandex_music/like.py).
No live account write was performed during implementation/testing.

`setTrackID:liked:forUserID:completion:` sends POST to exactly
`https://api.music.yandex.net/users/{uid}/likes/tracks/add-multiple` for Like,
or `/remove` for Unlike. Its form is exactly `track-ids={id}` with one positive
ASCII decimal ID. UID and ID are canonicalized; malformed values fail locally.
The request requires the existing account OAuth token. A successful result is
NSNumber YES only when the unwrapped response is a dictionary with a nonnegative
numeric integer revision. Generic `"ok"`, missing/boolean/string/fractional
revisions and API errors are not success. Its returned autoreleased LMAPIRequest
can be retained and cancelled like stream preparation. Cancellation cannot undo
a write already processed by the server.

Transport permits only those two exact authenticated API POST routes, bounded
single-ID form bodies, no query/fragment/encoded route aliases, and the form
Content-Type. Cookie, Range, If-Range, body streams, missing OAuth and non-API
origins are rejected. OAuth device/token POST remains a distinct policy that
FORBIDS account Authorization. The common HTTP writer frames the form body with
its own Content-Length. Redirects remain rejected; credentials never go to CDN
hosts. The existing TLS checks and cancellation/socket ownership stay unchanged.

There is NO automatic write retry. Timeout/cancellation means the remote write
outcome may be unknown. Refresh liked IDs to reconcile before another toggle;
do not blindly replay the POST. The UI should disable a pending toggle, retain
the selected track/account identity and guard late results from a different
account or current track. Use the FULL liked-ID set for initial state, not the
first100 displayed records. If state is unknown, fetch it before choosing Like
versus Unlike. Update visible state only after server confirmation or a fresh
read, not merely because transport returned HTTP200.

`likedAlbumsForUserID:completion:` GETs
`/users/{uid}/likes/albums?rich=True` with account authorization. It returns an
NSArray of nested album dictionaries in server order, skipping malformed entries
and duplicate album IDs. The wrapper's own `id` identifies the Like wrapper;
use its nested `album.id`. A raw wrapper does not need `type` because upstream
sets that field locally. Reuse the existing album-tracks API when an album is
selected. A malformed top-level collection fails explicitly.

Validation: API154 checks and real local TLS75 checks passed, with temporary
fixture credentials/certificates only. Tests include exact POST routes/form/auth,
confirmed numeric revision, uncertain timeout without replay, malformed IDs and
response fields, wrapper-vs-album ID, and hostile route/body/header rejection
before network connection. Existing OAuth POST and active-read cancellation
regressions still pass. ARMv7 iOS6.1 SDK -Wall -Wextra -Werror checks passed. These
results do not establish successful Like writes or album collection UI behavior
on a real account/device; those remain integration validation tasks.
