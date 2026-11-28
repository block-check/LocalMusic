# Lyrics checks

`python3 tests/run_lyrics_integration.py` builds the actual LMContentClient,
LMContentParser, LMHTTPTransport and transport rules. Requests traverse verified
loopback TLS from the real signed API metadata GET to a second hostname for the
signed lyrics resource, then through real LRC/TEXT parsing and session caching.
The fixture independently validates the public Android HMAC-SHA256/base64
signature and timestamp. Only synthetic account tokens and original fixture
text are used. No copyrighted song lyrics or real account tokens are committed.

The suite reuses Search's explicit host MRC Block ownership bridge, queued main
callbacks and worker-autorelease-pool sentinel. Results arrive on the real host
main thread only after the producing transport worker pool has drained. These
are GNUstep adapters, not a claim of UIKit/iOS6 runtime coverage.

Cases cover timed LRC, UTF8 BOM, plain TEXT fallback after metadata or CDN404,
missing lyrics, metadata401/403, expired/forbidden CDN responses, redirects,
hostile download origins, malformed/HTML metadata, HTML or JSON masquerading as
raw lyrics, oversized resources, cache hits, account changes, and purge while a
request is in flight. Authorization and the fixed client-profile header must
appear only on API metadata requests; the signed CDN GET must receive neither.
Valid text-only metadata must start directly with TEXT; available sync lyrics
keep LRC first, and the cache distinguishes their initial format.
Metadata requests must carry Accept: application/json and the actual production
signer output. Only an explicit missing404 triggers format fallback;403 does not.

Cancellation tests observe the real NSOperation returned by production
transport, cancel it while metadata/CDN requests are pending, and verify a
single cancellation result followed by a successful uncached retry. This tests
underlying transport cancellation, not a new public cancellation API on
LMContentClient: its existing void APIs and purgePlayerCache do not themselves
cancel network requests. Account switches suppress previous-account data; a
purge prevents a pending response from repopulating the cache.

`tests/run_transport_integration.py` additionally verifies the public
X-Yandex-Music-Client profile on the real TLS wire. It is forwarded only for
GET on exact api.music.yandex.net `/tracks/<positive numeric ID>/lyrics`,
with optional query and the exact value YandexMusicAndroid/24023621. It is
stripped for encoded aliases, invalid IDs, other API paths, other values, CDN
and OAuth. Redirects are never followed.

The same narrow metadata GET endpoint can retain at most 64 KiB of an HTTP
error body for safe diagnosis while still returning the original HTTP NSError.
Oversized, malformed or truncated error-body capture cannot convert a403 into
success. Other API endpoints, signed resource requests and OAuth error handling
retain their existing policies. App errors expose a stage and format, HTTP
status and optional clock skew; raw messages, tokens and signed URLs must not
be displayed or logged.

## Live unauthenticated protocol check

`python3 tools/probe_live_yandex.py --lyrics` selects known tracks from the
ignored public Search capture that advertise available lyrics (currently nuts,
97332925, and Save That Shit,48299832). The native executable calls the actual
LMContentParser signing method, not a Python reimplementation, then sends LRC
and TEXT metadata GETs both without and with the fixed public Android profile.
It uses real DNS/443/SNI and the exact App/cacert.pem through production transport.
No OAuth header or cookie is sent; it never attempts login or uses a phone token.
Only safe fixed API error categories and metadata-presence flags are reported;
response text and signed download URLs are not printed or saved.

The first live comparison received verified HTTP401 for both formats/tracks,
with and without the client header. This demonstrates TLS reachability and the
unauthenticated authorization boundary; it cannot establish why the user's
already authenticated phone receives403 or that adding a header fixes it.
The service metadata advertises lyric availability, which does not guarantee
that an arbitrary unauthenticated request can obtain the signed resource.
Final live evidence is in ignored `build/live-lyrics/report.json`.

Primary protocol reference: the current
[MarshalX/yandex-music-api client](https://github.com/MarshalX/yandex-music-api/blob/main/yandex_music/client.py)
and its
[request headers](https://github.com/MarshalX/yandex-music-api/blob/main/yandex_music/utils/request_base.py).
The public client profile is a protocol identifier, not a user's credential.
No blind403 fallback or certificate-verification bypass is introduced.

Final local receipts for this implementation: connected Lyrics **227 checks,
0 failures,27 cases**; production transport TLS suite **102 checks,0 failures**;
ARMv7/iPhoneOS6.1 transport compilation with `-Werror` succeeds. The connected
report includes pre/post execution source SHA256 guards at
`build/lyrics-integration-report.json`. No UIKit or physical-device success is
implied.

The final live comparison, after bounded metadata error-body capture was added,
again returned401 for all eight unauthenticated requests. Each error body was
small JSON (164–166 bytes); its server category was outside the probe's fixed
allowlist and is reported only as `other-api-error`. No signed download metadata
was available, and no response text or resource URL was persisted. Certificate
verification succeeded for every request, using the exact application CA whose
SHA256 is
`427c064216761a1e72a8b30f0d954d08cb6e4435a82091fb865afd20c8497285`.
This result is an authorization boundary, not evidence of successful lyrics
retrieval or of the cause of an authenticated phone's403.

A later user-approved authenticated live check identified the actual current
resource host as `music-lyric.s3-private.mds.yandex.net` (singular `lyric`). The
previous plural exact-host pin was therefore wrong for that real response.
The replacement reuses existing trusted Yandex media families, excluding API
and OAuth endpoints, and keeps TLS verification and CDN header isolation.
Representative MDS aliases and the exact observed singular hostname are covered
by local TLS fixtures. No speculative YandexCloud suffix was added; no signed
URL or user token is recorded in this documentation.

Authenticated checks returned nonempty LRC with 59 characters/two timed lines.
That establishes the request/host/parser chain, not full lyrics quality; the
small response could be a service placeholder. The user then logged out of all
sessions, and no further external diagnostics were performed by this agent.
See `live-tests/README.md` for the opt-in account test framework and limits.

Final host-compatibility regression receipt after the observed singular-host
case was added: **257 checks,0 failures,30 local TLS cases**. The exact observed
singular hostname and two representative existing MDS aliases are exercised
through production metadata parsing, hostname verification and CDN header
isolation. This run used synthetic fixture credentials only; no external
requests were made after the user's logout.
