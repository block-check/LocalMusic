#include "LMTransportRules.h"
#include <string.h>
#include <limits.h>

static unsigned lower(unsigned c) { return c >= 'A' && c <= 'Z' ? c + ('a' - 'A') : c; }
static int equal(const char *a, const char *b) {
    if (!a || !b) return 0;
    while (*a && *b) if (lower((unsigned char)*a++) != lower((unsigned char)*b++)) return 0;
    return *a == *b;
}
int LMTransportParseCount(const char *text, unsigned radix, unsigned long long *result) {
    if (!text || !*text || !result || (radix != 10 && radix != 16)) return 0;
    unsigned long long value = 0; size_t count = 0;
    for (const unsigned char *p = (const unsigned char *)text; *p; p++) {
        if (++count > 20) return 0;
        unsigned c = lower(*p);
        unsigned digit = c >= '0' && c <= '9' ? c - '0' : c >= 'a' && c <= 'f' ? c - 'a' + 10 : 99;
        if (digit >= radix || value > (ULLONG_MAX - digit) / radix) return 0;
        value = value * radix + digit;
    }
    *result = value; return 1;
}
int LMTransportAPIHostAllowed(const char *host) { return equal(host, "api.music.yandex.net"); }
int LMTransportOAuthRequestAllowed(const char *host, const char *method, const char *path, size_t bodyLength) {
    return equal(host, "oauth.yandex.ru") && method && !strcmp(method, "POST") && path &&
        (!strcmp(path, "/device/code") || !strcmp(path, "/token")) && bodyLength > 0 && bodyLength <= 65536;
}
static int positiveID(const char *start, size_t length) {
    if (!start || !length || length > 20 || start[0] == '0') return 0;
    for (size_t i = 0; i < length; i++) if (start[i] < '0' || start[i] > '9') return 0;
    return 1;
}
int LMTransportLikeRequestAllowed(const char *host, const char *method, const char *path, const void *body, size_t bodyLength) {
    if (!LMTransportAPIHostAllowed(host) || !method || strcmp(method, "POST") || !path ||
        strncmp(path, "/users/", 7) || !body || bodyLength <= 10 || bodyLength > 30) return 0;
    const char *uid = path + 7, *slash = strchr(uid, '/');
    if (!slash || !positiveID(uid, (size_t)(slash - uid)) ||
        (strcmp(slash, "/likes/tracks/add-multiple") && strcmp(slash, "/likes/tracks/remove"))) return 0;
    return !memcmp(body, "track-ids=", 10) && positiveID((const char *)body + 10, bodyLength - 10);
}
int LMTransportOAuthStatusAllowed(unsigned status) {
    return status == 200 || status == 400 || status == 401 || status == 403 || status == 429;
}
int LMTransportMediaHostAllowed(const char *host) {
    static const char *suffixes[] = {"storage.yandex.net", "storage.yandex.ru", "mds.yandex.net", "music.yandex.net", "music.yandex.ru", "strm.yandex.net", "strm.yandex.ru"};
    if (!host || !*host) return 0;
    size_t count = strlen(host);
    if (count > 253) return 0;
    /* Reject URL syntax, trailing dots, empty labels, and non-ASCII hostnames. */
    for (size_t i = 0; i < count; i++) {
        unsigned c = lower((unsigned char)host[i]);
        if (!((c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '-' || c == '.')) return 0;
        if (c == '.' && (!i || i == count - 1 || host[i - 1] == '.')) return 0;
    }
    for (size_t i = 0; i < sizeof(suffixes) / sizeof(suffixes[0]); i++) {
        size_t length = strlen(suffixes[i]);
        if (count == length && equal(host, suffixes[i])) return 1;
        if (count > length && host[count - length - 1] == '.' && equal(host + count - length, suffixes[i])) return 1;
    }
    return 0;
}
int LMTransportResourceHostAllowed(const char *host) {
    return equal(host, "avatars.yandex.net") || LMTransportMediaHostAllowed(host);
}
int LMTransportFramingHeader(const char *name) {
    return name && (!strcmp(name, "content-length") || !strcmp(name, "transfer-encoding"));
}
int LMTransportResponseFraming(const char *length, const char *transfer, const char *encoding,
    size_t maximum, enum LMTransportFraming *framing, unsigned long long *remaining) {
    if (!framing || !remaining) return 0;
    if (encoding && *encoding && strcmp(encoding, "identity")) return 0;
    if (transfer && *transfer) {
        if (strcmp(transfer, "chunked") || length) return 0;
        *framing = LMTransportChunked; *remaining = 0; return 1;
    }
    if (length) {
        if (!LMTransportParseCount(length, 10, remaining) || *remaining > maximum) return 0;
        *framing = LMTransportLength; return 1;
    }
    *framing = LMTransportClose; *remaining = 0; return 1;
}
int LMTransportStatusAllowed(unsigned status, int streaming) {
    return (status >= 200 && status < 300) || (streaming && status == 416);
}
int LMTransportAppendAllowed(unsigned long long total, size_t count, size_t maximum) {
    return total <= maximum && count <= maximum - total;
}
