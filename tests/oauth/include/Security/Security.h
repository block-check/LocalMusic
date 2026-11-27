#ifndef LM_OAUTH_TEST_SECURITY_H
#define LM_OAUTH_TEST_SECURITY_H
#include "../../../credentials/include/Security/Security.h"
#include <stddef.h>
typedef const void *SecRandomRef;
#define kSecRandomDefault ((SecRandomRef)0)
OSStatus SecRandomCopyBytes(SecRandomRef source, size_t count, unsigned char *bytes);
#endif
