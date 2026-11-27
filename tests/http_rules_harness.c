#include "LMHTTPRules.h"
#include <stdio.h>
#include <string.h>
#define CHECK(x) do { if (!(x)) { fprintf(stderr, "FAIL line %d: %s\n", __LINE__, #x); return 1; } } while (0)
int main(void) {
 unsigned long long n = 0; int head = 0;
 CHECK(LMParseUnsigned("0", &n) && n == 0);
 CHECK(LMParseUnsigned("18446744073709551615", &n) && n == 18446744073709551615ULL);
 CHECK(!LMParseUnsigned("18446744073709551616", &n));
 CHECK(!LMParseUnsigned("-1", &n)); CHECK(!LMParseUnsigned("+1", &n)); CHECK(!LMParseUnsigned("", &n));
 CHECK(!LMParseUnsigned("1 2", &n)); CHECK(!LMParseUnsigned("1\r\nAuthorization:x", &n));
 CHECK(LMValidByteRange("bytes=0-1")); CHECK(LMValidByteRange("bytes=1024-"));
 CHECK(LMValidByteRange("bytes=-512")); CHECK(!LMValidByteRange("bytes=-0"));
 CHECK(!LMValidByteRange("bytes=10-9")); CHECK(!LMValidByteRange("bytes=0-1,3-4"));
 CHECK(!LMValidByteRange("bytes=0--1")); CHECK(!LMValidByteRange("bytes=0-1\r\nX:y"));
 CHECK(!LMValidByteRange("items=0-1")); CHECK(!LMValidByteRange("bytes=+0-1"));
 CHECK(LMParseContentRange("bytes 0-1/100", 0, &n) && n == 2);
 CHECK(LMParseContentRange("bytes 50-99/100", 0, &n) && n == 50);
 CHECK(LMParseContentRange("bytes 0-1/*", 0, &n) && n == 2);
 CHECK(LMParseContentRange("bytes */100", 1, &n));
 CHECK(!LMParseContentRange("bytes */100", 0, &n));
 CHECK(!LMParseContentRange("bytes 0-100/100", 0, &n));
 CHECK(!LMParseContentRange("bytes 10-9/100", 0, &n));
 CHECK(!LMParseContentRange("bytes 0-18446744073709551615/*", 0, &n));
 CHECK(!LMParseContentRange("bytes 0-1/2\r\nX:y", 0, &n));
 const char *cap = "/stream/0123456789abcdef0123456789abcdef.mp3";
 CHECK(LMParseRequestLine("GET /stream/0123456789abcdef0123456789abcdef.mp3 HTTP/1.1", cap, &head) && !head);
 CHECK(LMParseRequestLine("HEAD /stream/0123456789abcdef0123456789abcdef.mp3 HTTP/1.0", cap, &head) && head);
 CHECK(!LMParseRequestLine("POST /stream/0123456789abcdef0123456789abcdef.mp3 HTTP/1.1", cap, &head));
 CHECK(!LMParseRequestLine("GET /stream/wrong.mp3 HTTP/1.1", cap, &head));
 CHECK(!LMParseRequestLine("GET /stream/0123456789abcdef0123456789abcdef.mp3?x HTTP/1.1", cap, &head));
 CHECK(!LMParseRequestLine("GET  /stream/0123456789abcdef0123456789abcdef.mp3 HTTP/1.1", cap, &head));
 CHECK(!LMParseRequestLine("GET / HTTP/1.1", cap, &head));
 CHECK(!LMParseRequestLine("GET /stream/0123456789abcdef0123456789abcdef.mp3 HTTP/1.1\r\nX:y", cap, &head));
 CHECK(!LMParseRequestLine("GET http://127.0.0.1/stream/0123456789abcdef0123456789abcdef.mp3 HTTP/1.1", cap, &head));
 puts("HTTP range/request rules: all native checks passed"); return 0;
}
