#ifndef LM_HOST_COMMON_DIGEST_H
#define LM_HOST_COMMON_DIGEST_H
#include <stddef.h>
/* Test-only ABI adapter to the independently supplied system OpenSSL MD5.
   Production still compiles against Apple's CommonCrypto implementation. */
typedef unsigned int CC_LONG;
#define CC_MD5_DIGEST_LENGTH 16
extern unsigned char *MD5(const unsigned char *, size_t, unsigned char *);
static inline unsigned char *CC_MD5(const void *data, CC_LONG length, unsigned char *digest) {
    return MD5((const unsigned char *)data, (size_t)length, digest);
}
extern unsigned char *SHA256(const unsigned char *, size_t, unsigned char *);
static inline unsigned char *CC_SHA256(const void *data, CC_LONG length, unsigned char *digest) {
    return SHA256((const unsigned char *)data, (size_t)length, digest);
}
#endif
