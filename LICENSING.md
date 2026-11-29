# License scope and third-party material

Original application code, tests, tooling and documentation are licensed under
the [MIT License](LICENSE). This grant covers only material whose rights belong
to this project's contributors. Existing third-party copyright and license
notices remain in effect; this repository does not relicense others' work.

- `App/Assets/*.png` and `App/Icon*.png`: imported from a user-supplied legacy
  Yandex Music IPA. Origin, SHA256 and exact file mappings are documented in
  [docs/ASSETS.md](docs/ASSETS.md) and its manifest. No redistribution license
  for that artwork was supplied. These images are excluded from this project's
  MIT grant; their inclusion does not establish permission to redistribute them.
  For a publicly redistributable IPA, obtain permission or replace this artwork.
- mbedTLS: third-party source is downloaded into ignored `toolchain/`;
  [license](third_party/mbedtls-LICENSE) and
  [notice](third_party/mbedtls-NOTICE.txt) are retained and bundled by the build.
- `App/cacert.pem`: Mozilla-derived certificate bundle, with provenance in
  [third_party/CA_README.md](third_party/CA_README.md) and the accompanying
  [MPL-2.0](third_party/MPL-2.0.txt).
- `docs/screenshots/`: user-supplied app screenshots and device mockups. The
  phone reference by JoBot164 is CC0; screenshot UI and album artwork retain
  their respective rights. Sources and compositing details are recorded in
  [docs/screenshots/README.md](docs/screenshots/README.md).
- Public OAuth compatibility profile: original MIT copyright/license notice
  is preserved in `App/LMOAuthClient.m`; protocol dependency is explained in
  [docs/AUTHORIZATION.md](docs/AUTHORIZATION.md).
- Apple SDK, original IPA, downloaded toolchains and firmware are not included
  in Git. Their availability locally does not grant this project permission
  to redistribute them. See [docs/BUILD_TOOLCHAIN.md](docs/BUILD_TOOLCHAIN.md).

LocalMusic is an independent client. The MIT license grants no rights to
Yandex/Apple trademarks, accounts, service subscriptions or music content.
