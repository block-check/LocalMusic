# Live Yandex HTTPS probe with application trust roots

Run `python3 tools/probe_live_yandex.py` from the project directory. It builds a
Linux host executable from the actual production `LMHTTPTransport.m` and
`LMTransportRules.c`, linked to the pinned mbedTLS 3.6.8 host library using the
same shared pthread/PSA configuration header as the ARM application.

The probe sends unauthenticated GETs to the real API:

- `/search?text=lil%20peep&type=track&page=0&playlist-in-best=true`
- `/account/status`

It uses real system DNS, port 443, SNI and the production certificate/hostname
verification. There is no DNS linker wrapper, loopback server, fixture CA,
certificate-check bypass, OAuth header or cookie. The sole bundle-resource
adapter returns the exact absolute `App/cacert.pem` path compiled into the
executable, because a command-line bundle does not contain the IPA resource.
This changes resource location, not trust policy. The tool hashes the CA before
and after execution and, when a completed `build/LocalMusic.ipa` is available,
compares its packaged CA bytes with the same file.

Each endpoint reports HTTP status, content type, captured body length, a safe
JSON-shaped/HTML-shaped/other classification, transport result and elapsed time.
It never prints response text. A response object is created by production
transport only after TLS certificate verification and HTTP header parsing;
therefore a verified HTTP401 would still demonstrate a trusted TLS connection.
The transport normally rejects HTTP error statuses before reading their body.
A narrowly scoped exception now captures at most 64 KiB for failed GET lyrics
metadata requests on the exact API origin, while preserving the HTTP error;
CDN, unrelated API, OAuth and redirect behavior remain unchanged. Other errors
explicitly label their missing captured body
`not-read-on-http-error`; zero captured bytes would not mean the server sent no
body. A public successful Search body of at most 1 MiB is saved locally under
ignored `build/live-search/` for parser diagnosis. Account response text is not
saved. No account token or login is requested.

The live report records source SHA256 values, executable/library hashes,
mbedTLS configuration/input fingerprint, exact CA SHA256, optional IPA CA
comparison and timestamps. `--build-only` builds without public requests.
HTTP proxy environment variables are not used by these raw production sockets.

Actual run on 2026-11-28 UTC, from the Lima/Linux environment:

- Search: HTTP200, `application/json;charset=utf-8`, 76,937 captured bytes,
  JSON-shaped, TLS verified, no Authorization header.
- Account status: HTTP200, `application/json`, 406 captured bytes, JSON-shaped,
  TLS verified, no Authorization header.
- Application CA SHA256:
  `427c064216761a1e72a8b30f0d954d08cb6e4435a82091fb865afd20c8497285`.
  It exactly matched the CA extracted from the current IPA.
- Saved public Search body SHA256:
  `53c3fa2bd28f9e766fece19a154845900a69d4a536f0fc622dd59940914d8756`.

Evidence: `build/live-search/report.json` and
`build/live-search/public-search-response.bin`. Public Search responses may
change between runs. HTTP200 account status does not demonstrate an authenticated
account; both requests intentionally had no credentials. This is a live host
transport check, not an iOS6 Foundation/UIKit run, a phone network test, a login
check or a playback test. The cancelled emulator remains untouched.
