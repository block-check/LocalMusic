#ifndef LOCALMUSIC_MBEDTLS_USER_CONFIG_H
#define LOCALMUSIC_MBEDTLS_USER_CONFIG_H

/* Shared by every library and consumer: these macros change public context ABI.
 * mbedTLS 3.6 PSA/TLS1.3 globals require threading even for separate TLS contexts.
 * Transport separately serializes first psa_crypto_init with pthread_once. */
#ifndef MBEDTLS_THREADING_C
#define MBEDTLS_THREADING_C
#endif
#ifndef MBEDTLS_THREADING_PTHREAD
#define MBEDTLS_THREADING_PTHREAD
#endif
#if !defined(MBEDTLS_SSL_PROTO_TLS1_3) || !defined(MBEDTLS_PSA_CRYPTO_C)
#error "LocalMusic retains TLS1.3 and PSA; do not silently disable the affected path"
#endif
#endif
