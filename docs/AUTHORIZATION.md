# Authorization: verified behavior and implementation choices

Initial research date: 2026-11-27; scope review updated 2026-11-28. No application secret value is reproduced here.

## Explicit music-only access (0.2.8)

The compatibility profile registers many unrelated rights, including payments,
messaging, Disk and account changes. Earlier versions omitted `scope`, which
requests all registered rights. The app now explicitly sends only
`music:content music:read music:write` in its device-code request. The write right
supports liking/unliking tracks. No optional rights are requested. The read-only
live-test client requests just `music:content music:read`. This subset behavior
is documented in the [official device-flow reference](https://www.yandex.ru/dev/id/doc/ru/codes/screen-code-oauth).

When a token response includes its optional `scope` field, the app requires
exactly its requested set before saving anything to Keychain; extra, missing or
malformed authority is rejected without replacing a previous credential.
134 host state-machine checks pass, including the actual form scope and returned
payments/messaging/mobile scopes. Existing credentials are not narrowed by an
app update. Signing out/in obtains a fresh scoped token; local sign-out does
not itself revoke a token at the provider. Manual token import retains the
authority of the supplied token and cannot narrow it.

The user approved a music-only test token on 2026-11-28. Actual read-only search,
account, catalog, artwork and bounded streaming requests succeeded through the
production transport and exact bundled CA. Lyrics reached the actual CDN, but
the short parsed response does not prove complete lyrics. See
`../live-tests/README.md`. The user then logged out of all sessions; no new login
was started. No token is committed or included in the IPA.

## Current application

The application implements direct Yandex device-code authorization using an explicitly public Android compatibility profile, with manual token entry retained as a fallback. The browser confirmation happens on Yandex; access tokens and expiration metadata go only to Keychain. Refresh tokens are not retained and automatic refresh is not implemented: repeat authorization after expiration. The user confirmed successful phone login in 0.2.1; the narrowed phone flow in 0.2.8 still needs device confirmation. A fallback token should be entered only in the application, never posted in a chat, issue, screenshot or test report.

## Browser login and device codes

Yandex officially documents a device flow: the app requests a device/user code pair from `POST https://oauth.yandex.ru/device/code`, the user confirms in a Yandex browser page, and the app polls `POST https://oauth.yandex.ru/token`. Polling must respect the returned interval and expiration, and stop on cancellation, denial or expiry. The token exchange authenticates the OAuth application. These are different credentials from the user's password. [Official device flow](https://yandex.ru/dev/id/doc/ru/codes/screen-code-oauth).

The current public MarshalX implementation supplies an Android Music client profile by default, including a static application credential, and allows a configurable profile. Its polling body uses `grant_type=device_code`, `code`, `client_id`, `client_secret`. A publicly distributed mobile application's static credential does not become a user's private credential merely because it is called `client_secret`. It is nevertheless an application identity controlled by its registrant, so rotation, revocation, consent wording and availability remain outside this project's control. Source structure was inspected with that constant redacted. [Implementation](https://github.com/MarshalX/yandex-music-api/blob/main/yandex_music/_client/device_auth.py).

An initial probe accepted a code request but polling without an application credential returned `invalid_client`. A subsequent unconfirmed-code probe with the pinned public profile received HTTP 200 for code acquisition and HTTP 400 `authorization_pending` after the returned five-second interval: the compatibility credential was accepted on 2026-11-27. No user signed in or received a token; this was Linux Python verified HTTPS, not iOS execution. Sanitized evidence is in ignored `audit/oauth-compat-probe.json`, without device/user codes or credential values. The current service returns exact `https://ya.ru/device`; the client accepts that official alias and exact documented ru/com verification URLs, rejecting other origins/paths/query/fragment/userinfo.

For iOS 6, device confirmation in a modern browser on another device is practical: the iPhone only needs HTTPS POST and a short code screen. It avoids depending on modern Yandex login JavaScript in iOS 6 WebKit. A local companion or third-party token server is not required by the protocol.

## PKCE exists; Music permission is a separate question

Official Yandex authorization-code documentation supports `code_challenge_method=S256` and `code_verifier`, and explicitly permits omitting `client_secret` when using PKCE. Browser code login can therefore be implemented without a confidential client secret **in principle**. However, redirects must match the registered client's allowed URIs. A code displayed in the browser requires `https://oauth.yandex.ru/verification_code` to be registered. This project cannot assume the published Music client permits its own callback or that particular display-code redirect. [Official authorization code and PKCE](https://yandex.ru/dev/id/doc/ru/codes/screen-code).

Ordinary Yandex ID app registration is documented, but that does not grant every Yandex service's permissions automatically. An identity token is not evidence of Music API entitlement. The current Music library's token documentation says self-service creation of a Music OAuth app is unavailable and documents a published Music client's implicit browser flow as a fallback. No own-client Music authorization or shared-client PKCE exchange has been validated here. [Yandex registration](https://yandex.ru/dev/id/doc/ru/register-client), [Music library token guidance](https://github.com/MarshalX/yandex-music-api/blob/main/docs/source/token.md).

## Concrete next implementation

`App/LMOAuthClient.m` contains an independent device-code state machine and the public compatibility profile from the MIT-licensed [token project, pinned revision 4d90e6b25cccf99d53893b0597272ddb5c3651bf](https://github.com/MarshalX/yandex-music-token/blob/4d90e6b25cccf99d53893b0597272ddb5c3651bf/web-app/src/api.ts). Its full copyright/license notice is preserved in that file. No original IPA application secret was used. The Python API library is LGPLv3, not MIT; no library implementation code was copied. The profile's third-party application identity remains an explicit compatibility dependency. An own Music-capable client can replace it if available; ordinary registration alone is not a verified solution. PKCE remains an alternative after validating permitted redirects.

The existing transport now permits bounded form POST only to exact `oauth.yandex.ru/device/code` and `/token`. It rejects account Authorization, Cookie, Range, query/fragment aliases, oversized bodies and redirects. OAuth error JSON is returned to the state machine; server descriptions are not exposed in errors. Device codes stay transient; system randomness generates the device ID. Issued access tokens and expiry metadata use private Keychain records; no password or refresh token is persisted. New sessions/cancellation invalidate previous callbacks before storage.

Validation: the actual Foundation state machine passed 103 host contract checks; actual production mbedTLS/HTTP code passed 53 local TLS integration checks, including POST bytes/framing and OAuth error handling; the client, transport and endpoint rules compiled for ARMv7 against iPhoneOS 6.1 SDK. Host fixtures replace randomness/Keychain for state tests; separate TLS tests use a temporary local CA and dummy profile values. These checks do not establish a real account exchange. User-controlled Yandex browser confirmation remains necessary; no token or password needs to be sent to the developer.
