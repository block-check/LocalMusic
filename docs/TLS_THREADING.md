# Shared mbedTLS threading configuration

The earlier default mbedTLS3.6.8 configuration enabled TLS1.3 and PSA without
MBEDTLS_THREADING_C. Its own [configuration documentation](https://github.com/Mbed-TLS/mbedtls/blob/mbedtls-3.6.8/include/mbedtls/mbedtls_config.h)
requires threading support when TLS functions run on multiple threads, even
when each thread has a separate SSL context. The app has concurrent ordinary,
reserved preparation and proxy streaming workers.

A cold concurrent host TLS run actually terminated with SIGSEGV in
mbedtls_sha512_finish → entropy → DRBG seed → psa_crypto_init → TLS1.3 client
hello. Earlier cold concurrent attempts failed before response headers. The
transcribed observation is in build/test-results/tls-concurrency-before.txt.
This establishes a real production-transport/configuration fault on the host;
it does NOT identify the cause of a particular phone termination without its
native crash report or a confirmed physical-device reproduction.

The fix keeps TLS1.3 and normal certificate/hostname verification. One shared
App/mbedtls_user_config.h enables MBEDTLS_THREADING_C and
MBEDTLS_THREADING_PTHREAD. All library objects and consumers must compile with
MBEDTLS_USER_CONFIG_FILE="mbedtls_user_config.h" and the App include directory.
These macros change public context layouts, so an old archive and new headers
must NEVER be mixed. Build helpers fingerprint configuration/source/compiler
inputs and reject stale libraries. The transport also fails compilation if the
required pthread configuration is absent.

The transport calls psa_crypto_init through pthread_once before certificate/TLS
operations. Initialization failure becomes an explicit request error. Shared PSA
state lives for the process lifetime; the transport never frees it while another
worker may use it. Library pthread mutexes protect shared PSA operations AFTER
initialization too. Merely serializing the first initialization would not cover
those later global operations. No application lock is held across network I/O;
TLS state, cancellation, socket ownership and cleanup remain per request.

The local regression includes four fresh processes, each performing16 requests
across four concurrent ordinary/reserved workers, as well as real blocked-body
cancellation and reservation scenarios. It uses local certificates/fixture data
only. Final validation counts and rebuilt archive hashes are recorded separately
after those builds/tests complete; this document alone is not a PASS receipt.

The corrected host transport suite subsequently passed89 checks, including64
successful cold/concurrent TLS requests across four fresh processes. Real queue
reservation, body-read cancellation, OAuth/Like policies and search-specific
Content-Length/chunked size caps passed together. ARMv7 transport syntax checking
passed with the shared threaded configuration and -Werror. The host archive/config
hashes and test source hashes are recorded in
build/test-results/tls-threading-search-guards.json. Final ARM archive/release
validation is maintained by the build owner; a real-device follow-up is still
required.

Search also has an independent1MiB raw-response limit and a64-level UTF-8 JSON
nesting guard before Foundation JSON parsing. Tests accept both exact boundaries,
ignore braces inside escaped strings, reject UTF-16/NUL bypasses and preserve
ordinary API limits. These are resource bounds, not proof that memory pressure
caused the reported phone crash. They may return an explicit error for unusually
large/deep search responses instead of displaying them.
