#ifndef LM_HOST_COMMON_HMAC_H
#define LM_HOST_COMMON_HMAC_H
#include <stddef.h>
/* Test-only CommonCrypto ABI adapter using independent system OpenSSL HMAC. */
typedef unsigned int CCHmacAlgorithm;
#define kCCHmacAlgSHA256 ((CCHmacAlgorithm)2)
struct evp_md_st;
extern const struct evp_md_st *EVP_sha256(void);
extern unsigned char *HMAC(const struct evp_md_st *, const void *, int, const unsigned char *, size_t, unsigned char *, unsigned int *);
static inline void CCHmac(CCHmacAlgorithm algorithm, const void *key, size_t keyLength, const void *data, size_t dataLength, void *output) {
    unsigned int count = 0;
    (void)algorithm;
    HMAC(EVP_sha256(), key, (int)keyLength, data, dataLength, output, &count);
}
#endif
