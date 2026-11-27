# Mozilla CA certificate bundle

`App/cacert.pem` is the unmodified Mozilla root CA bundle converted to PEM by curl.

- Source: https://curl.se/ca/cacert-2026-11-05.pem
- Current-distribution URL: https://curl.se/ca/cacert.pem
- Mozilla data timestamp: 2026-11-05 04:12:01 GMT
- SHA256: `427c064216761a1e72a8b30f0d954d08cb6e4435a82091fb865afd20c8497285`
- Conversion and licensing documentation: https://curl.se/docs/caextract.html
- License: Mozilla Public License 2.0, https://www.mozilla.org/MPL/2.0/

The curl CA Extract documentation states that the converted PEM keeps the MPL 2.0
license of Mozilla's source file. The bundled PEM itself is included in the source
repository and is not modified. Original source certdata location is preserved in
its initial comments. Its trust data should be reviewed and updated explicitly.
The PEM does not carry all domain constraints enforced by Firefox (as curl notes).
