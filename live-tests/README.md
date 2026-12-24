# Read-only live account checks

These are opt-in checks against real Yandex endpoints. Without a token,
`python3 live-tests/run.py --test` emits SKIP for every component and exits0
without network requests. Local fixture suites do not use this account.

The runner loads `YANDEX_MUSIC_TOKEN` from the environment first, otherwise from
repository `.env.local`. An explicitly empty environment value disables the
file fallback. Edit that file privately; do not paste its contents into chat or
pass a token as a command-line argument. Its only setting is:

```dotenv
YANDEX_MUSIC_TOKEN=your_private_token_here
```

The file is gitignored and must be an owner-owned regular0600 file. The shared
`config.py` loader/writer rejects symlinks, hardlinks, unsafe permissions and
malformed input. Saves use an fsynced private temporary and atomic replacement.
The native process receives the token over an unnamed pipe, not in argv or its
environment. Token values, authorization headers, cookies and response bodies
are never printed or written to test reports. Core dumps are disabled.

## Authorization

`python3 live-tests/run.py --login` explicitly delegates to `login.py`. That
bootstrap reads the public client profile from production source and requests
only `music:content music:read`, not all permissions registered for the client.
It prints only the verification URL, short user code and expiry. The user
confirms in their own browser. Returned scope, when present, must match the
requested subset. Both login and tests use the same token configuration.

The Python bootstrap verifies HTTPS with exact `App/cacert.pem` using Python's
SSL stack. This is not a claim that the OAuth exchange itself ran through the
app's transport. The app now explicitly requests `music:content music:read
music:write`; the last right is needed for liking/unliking tracks. Native test
login remains blocked so the read-only test client cannot request write access.
The subsequent native account/component checks run
actual production LMHTTPTransport and the shared pthread-enabled mbedTLS build,
with the exact same App CA bytes, real DNS, port443 and SNI. No test CA, DNS
wrapper or certificate-verification bypass is linked into this executable.

An existing token is preferred over starting another login. There is no
automatic reauthorization or retry after revocation. Remove a stale token
privately before explicitly requesting a new code. Starting a second code flow
while another is pending is unnecessary.

## Checks

```sh
python3 live-tests/run.py --test
python3 live-tests/run.py --test --track-id 97332925
python3 live-tests/run.py --build-only
```

The default search selects a track advertising lyrics. The native client uses
production search normalization and LMContentClient's signed metadata request,
validated signed CDN resource request and LRC/TEXT parser. It reports only
nonempty character/timed-line counts and format, never text. A positive parse
is not proof of full song lyrics: a service placeholder can also be nonempty.
Validated resource hostnames are recorded without paths or URL signatures.

The other checks exercise account status, liked-track references and a bounded
hydration sample, liked albums, playlists, discovered album/artist/playlist
content, a bounded cover download, fresh stream-URL resolution and a 64 KiB media
Range sample. There are no Like/unlike actions, playlist edits, feedback writes
or complete-track downloads. Empty collections are successful reads; dependent
checks explicitly skip. A track supplied only by ID has no discovered album,
artist or cover metadata, so those dependent checks can skip.

Callbacks use a dedicated queued main-thread adapter plus NSRunLoop pumping and
an explicit GNU MRC Block ownership bridge. They do not use the synchronous
adapter from older local contract tests. This host setup does not establish
UIKit layout, keyboard behavior or iOS6 runtime performance.

Safe JSON results are saved under ignored `build/live-tests/report.json`;
`manifest.json` records source, executable, TLS-library and exact CA hashes.
The first complete authenticated run is archived as
`report-first-authenticated.json`; the subsequent known-track run is archived
as `report-known-track.json`. These report files contain counts/statuses and
hostnames, not account names, email, user IDs, collection titles or content.

## Observed results and limits

On 2026-11-28, a user-approved read-only token completed actual search 20 results,
account status, empty collection reads, album 14 tracks, artist 88 tracks, cover
8,336 bytes, stream resolution and 65,536 media bytes. Lyrics parsed as LRC with
59 characters/two timed lines; a second known-track request returned the same
small counts. These are parsed-response successes, not a claim that complete
song lyrics were delivered. Further placeholder diagnosis requires a valid token
and renewed permission after logout; no response text was emitted.

The actual authenticated metadata returned
`music-lyric.s3-private.mds.yandex.net` (singular `lyric`). This directly explains
why the previous exact plural `music-lyrics...` restriction rejected the server.
The app now reuses its existing trusted Yandex media-host families, with HTTPS,
certificate verification, URL checks and no OAuth/client header on the CDN.
No new speculative cloud-domain family was added. A local TLS regression covers
the exact observed singular hostname.

The user subsequently logged out of all Yandex sessions. All authenticated child
processes had already completed; no further external requests or reauthorization
were started by this test runner. Stored-token validity after logout must be
checked separately under the user's direction.

The playback diagnostic also exercises the actual production LMStreamProxy with
loopback GET/HEAD Range requests `bytes=0-1`, `bytes=0-65535` and `bytes=-32`.
It checks206 status, byte counts, Content-Length and Content-Range consistency,
using bounded socket reads rather than downloading a complete track. Reports
omit the loopback capability path and all signed upstream URLs. The direct
media probe opts into the production media-only redirect policy when that API
is available; other API requests do not receive that flag.

On2026-12-24 the existing direct live probe reached a media HTTP308 after stream
resolution succeeded. An attempt to run the new authenticated proxy diagnostic
was rejected by automatic approval review because current reuse authorization
was not established after the prior logout. The new harness was therefore only
compiled offline; no proxy live pass is claimed until renewed authorization.

Later on2026-12-24 the user renewed authorization. Live requests exposed a missing
case in0.2.9: a signed MP3 origin can be `api.music.yandex.net/get-mp3/` before
redirecting to a CDN. Version0.2.10 permits only this credential-free audio route,
with normal API/OAuth redirect rejection unchanged. The diagnostic Host header
was also corrected to include the loopback port.

The known-track probe passed after the correction. A final search-selected run
passed search20, album14, artist88, cover8336 bytes, stream resolution, all four
proxy GET/HEAD Range checks and a direct65536-byte MP3 sample. Earlier runs
recorded intermittent proxy502 and TLS -26624 (read timeout); a later explicit
rerun passed unchanged. These earlier failures remain in ignored report archives.
There is no automatic retry hiding them. Content may come from the host cache;
the short59-character/two-line LRC does not establish complete song lyrics.
Empty collections skip dependent checks. These are read-only host network tests,
not verification of AVPlayer decoding or physical iPhone playback.

Version0.2.12 adds two read-only track-radio checks: the fixed `track:<seed>`
station and its continuation with a separate queue cursor. The production
transport/CA live run returned5 tracks for each, with all proxy Range and direct
audio samples passing. No station feedback, preference or account-write calls
are issued. Legacy radio may repeat tracks; duplicate filtering remains local.
