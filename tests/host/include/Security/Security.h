/* Host tests only: Apple Security random API backed by the Linux kernel. */
#ifndef LM_TEST_SECURITY_H
#define LM_TEST_SECURITY_H
#include <sys/random.h>
#include <stddef.h>
#include <errno.h>
typedef const void *SecRandomRef;
#define kSecRandomDefault ((SecRandomRef)0)
#define errSecSuccess 0
static inline int SecRandomCopyBytes(SecRandomRef source, size_t count, unsigned char *bytes) {
    (void)source;
    size_t offset = 0;
    while (offset < count) {
        ssize_t result = getrandom(bytes + offset, count - offset, 0);
        if (result < 0 && errno == EINTR) continue;
        if (result <= 0) return -1;
        offset += (size_t)result;
    }
    return 0;
}
#endif
