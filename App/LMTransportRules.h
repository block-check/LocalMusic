#ifndef LM_TRANSPORT_RULES_H
#define LM_TRANSPORT_RULES_H
#include <stddef.h>

enum LMTransportFraming { LMTransportClose = 0, LMTransportLength = 1, LMTransportChunked = 2 };
int LMTransportParseCount(const char *text, unsigned radix, unsigned long long *result);
int LMTransportMediaHostAllowed(const char *host);
int LMTransportResourceHostAllowed(const char *host);
int LMTransportAPIHostAllowed(const char *host);
/* Exact OAuth origin/endpoints; form bodies are bounded and never streamed. */
int LMTransportOAuthRequestAllowed(const char *host, const char *method, const char *path, size_t bodyLength);
int LMTransportOAuthStatusAllowed(unsigned status);
/* Single-track Like POST only: exact route, UID and form-body validation. */
int LMTransportLikeRequestAllowed(const char *host, const char *method, const char *path, const void *body, size_t bodyLength);
/* HTTP field names and encoding values supplied here are normalized lowercase.
 * Duplicate Content-Length / Transfer-Encoding must be rejected before calling. */
int LMTransportFramingHeader(const char *lowercaseName);
int LMTransportResponseFraming(const char *length, const char *transfer, const char *encoding,
    size_t maximum, enum LMTransportFraming *framing, unsigned long long *remaining);
int LMTransportStatusAllowed(unsigned status, int streaming);
int LMTransportAppendAllowed(unsigned long long total, size_t count, size_t maximum);
#endif
