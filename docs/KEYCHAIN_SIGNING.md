# iOS 6 Keychain signing

The original locally built IPA used `ldid -S` with no entitlement plist.
`ldid -e` confirmed its executable had no entitlement dictionary. The physical
iOS 6.1.6 user subsequently reported failure while saving the OAuth token.
That message alone does not identify the OSStatus; runtime diagnostics must
preserve the actual result before declaring the device failure resolved.

Apple's historical Security source builds access groups from the signed
`keychain-access-groups` array and `application-identifier` string, then rejects
`SecItemAdd` when that list is missing or empty:

- [Access group construction](https://github.com/apple-oss-distributions/Security/blob/Security-55179.13/sec/ipc/server.c#L164)
- [SecItemAdd empty-group rejection](https://github.com/apple-oss-distributions/Security/blob/Security-55179.13/sec/securityd/SecItemServer.c#L4417)
- [Apple's iOS-era signing note](https://developer.apple.com/library/archive/technotes/tn2250/)
- [Apple's current missing-entitlement explanation](https://developer.apple.com/documentation/security/errsecmissingentitlement)

This historic public source is evidence of the authorization mechanism, not a
claim that it is byte-identical to the private iOS 6.1.6 securityd binary. The
historical IPC code can map missing-entitlement errors to interaction-not-allowed;
record the actual numeric error rather than assuming it must be -34018.
[AppSync's author documentation](https://github.com/akemin-dayo/AppSync#how-it-works)
describes installation signature checks; it does not promise to create an
application's private Keychain namespace. iCloud is not needed for the local
non-synchronizing generic-password item used here.

The builders now sign each of the four app targets with only:

```xml
<key>application-identifier</key><string>ACTUAL_BUNDLE_IDENTIFIER</string>
<key>keychain-access-groups</key><array><string>ACTUAL_BUNDLE_IDENTIFIER</string></array>
```

The namespace is exactly that target's own bundle identifier. Release, profile,
smoke and smoke-profile remain separate; no wildcard, foreign application's
group, fabricated Apple team identifier or device-global Keychain entitlement
is requested. This ad-hoc namespace is for the explicitly jailbroken installation
path; it is not a substitute for Apple provisioning on a stock device.

`tools/signing.py` checks the bundle allowlist and requires exact `ldid -e`
readback after signing. The build manifest records the dictionary. A signing
probe modified only a disposable executable copy, verified both CodeDirectories
and left the prior release untouched (`build/signing-validation/result.json`).
The existing immutable IPA is not repaired in place. A newly built successor
requires an actual create/read/update/delete check and relaunch persistence on
iOS before Keychain functionality can be reported as passed. Tokens remain in
Keychain; no plaintext fallback is introduced.
