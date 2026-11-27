/* Execute the actual linked ARMv7 crypto implementation, not a host substitute. */
#include <stdio.h>
#include <unistd.h>
#include <mbedtls/aes.h>
#include <mbedtls/gcm.h>
#include <mbedtls/sha256.h>
#include <mbedtls/sha512.h>
#include <mbedtls/ecp.h>
#include <mbedtls/rsa.h>
#include <mbedtls/ctr_drbg.h>
#include <mbedtls/entropy.h>
#include <mbedtls/platform_time.h>
#include <mbedtls/ssl.h>

static unsigned checks, failures;
static void check(const char *name, int status) {
    checks++;
    if (status) failures++;
    printf("%s: %s (%d)\n", name, status ? "FAIL" : "PASS", status);
    fflush(stdout);
}
int main(void) {
    check("AES published vectors", mbedtls_aes_self_test(0));
    check("GCM published vectors", mbedtls_gcm_self_test(0));
    check("SHA256 published vectors", mbedtls_sha256_self_test(0));
    check("SHA512 published vectors", mbedtls_sha512_self_test(0));
    check("ECC arithmetic", mbedtls_ecp_self_test(0));
    check("RSA arithmetic", mbedtls_rsa_self_test(0));
    check("CTR-DRBG published vectors", mbedtls_ctr_drbg_self_test(0));
    mbedtls_entropy_context entropy;
    mbedtls_ctr_drbg_context random;
    mbedtls_entropy_init(&entropy); mbedtls_ctr_drbg_init(&random);
    const unsigned char context[] = "LocalMusic isolated runtime test";
    int status = mbedtls_ctr_drbg_seed(&random, mbedtls_entropy_func, &entropy, context, sizeof(context) - 1);
    check("iOS entropy source", status);
    unsigned char bytes[32];
    if (!status) check("native DRBG output", mbedtls_ctr_drbg_random(&random, bytes, sizeof(bytes)));
    mbedtls_ctr_drbg_free(&random); mbedtls_entropy_free(&entropy);
    mbedtls_ssl_config config;
    mbedtls_ssl_config_init(&config);
    check("TLS client configuration", mbedtls_ssl_config_defaults(&config, MBEDTLS_SSL_IS_CLIENT, MBEDTLS_SSL_TRANSPORT_STREAM, MBEDTLS_SSL_PRESET_DEFAULT));
    mbedtls_ssl_config_free(&config);
    mbedtls_ms_time_t before = mbedtls_ms_time();
    usleep(20000);
    check("iOS 6 monotonic adapter", mbedtls_ms_time() > before ? 0 : -1);
    printf("Crypto runtime checks: %u, failures: %u\n", checks, failures);
    return failures ? 1 : 0;
}
