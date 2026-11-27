#include "LMHTTPRules.h"
#include <stddef.h>
#include <string.h>
#include <limits.h>

static int LMNumberRange(const char *start, const char *end, unsigned long long *number) {
    if (!start || !end || end <= start || end - start > 20) return 0;
    unsigned long long value = 0;
    for (const char *p = start; p < end; ++p) {
        if (*p < '0' || *p > '9' || value > (ULLONG_MAX - (*p - '0')) / 10) return 0;
        value = value * 10 + *p - '0';
    }
    if (number) *number = value;
    return 1;
}

int LMParseUnsigned(const char *text, unsigned long long *number) {
    return text && LMNumberRange(text, text + strlen(text), number);
}

int LMValidByteRange(const char *value) {
    if (!value || strncmp(value, "bytes=", 6) || strlen(value) > 48) return 0;
    const char *first = value + 6, *dash = strchr(first, '-');
    if (!dash || strchr(dash + 1, '-')) return 0;
    const char *end = value + strlen(value);
    unsigned long long startNumber = 0, endNumber = 0;
    if (dash == first) return LMNumberRange(dash + 1, end, &endNumber) && endNumber > 0;
    if (!LMNumberRange(first, dash, &startNumber)) return 0;
    return dash + 1 == end || (LMNumberRange(dash + 1, end, &endNumber) && endNumber >= startNumber);
}

int LMParseContentRange(const char *value, int unsatisfied, unsigned long long *length) {
    if (!value || strncmp(value, "bytes ", 6) || strlen(value) > 80) return 0;
    const char *first = value + 6, *slash = strchr(first, '/');
    if (!slash || strchr(slash + 1, '/')) return 0;
    const char *end = value + strlen(value);
    unsigned long long total = 0, startNumber = 0, endNumber = 0;
    if (unsatisfied) return slash - first == 1 && *first == '*' && LMNumberRange(slash + 1, end, &total);
    const char *dash = strchr(first, '-');
    if (!dash || dash >= slash || !LMNumberRange(first, dash, &startNumber) ||
        !LMNumberRange(dash + 1, slash, &endNumber) || endNumber < startNumber || endNumber - startNumber == ULLONG_MAX) return 0;
    if (!(slash + 2 == end && slash[1] == '*') && (!LMNumberRange(slash + 1, end, &total) || total <= endNumber)) return 0;
    if (length) *length = endNumber - startNumber + 1;
    return 1;
}

int LMParseRequestLine(const char *line, const char *capabilityPath, int *head) {
    if (!line || !capabilityPath || strncmp(capabilityPath, "/stream/", 8)) return 0;
    int isHead = !strncmp(line, "HEAD ", 5);
    if (!isHead && strncmp(line, "GET ", 4)) return 0;
    const char *path = line + (isHead ? 5 : 4);
    size_t pathLength = strlen(capabilityPath);
    if (strncmp(path, capabilityPath, pathLength) || path[pathLength] != ' ') return 0;
    const char *version = path + pathLength + 1;
    if (strcmp(version, "HTTP/1.1") && strcmp(version, "HTTP/1.0")) return 0;
    if (head) *head = isHead;
    return 1;
}
