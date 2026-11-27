/* Host harness executes the same portable rules used by the iOS transport. */
#include <assert.h>
#include <limits.h>
#include <stdio.h>
#include "../App/LMTransportRules.h"

int main(void) {
    unsigned long long n = 0;
    assert(LMTransportParseCount("0", 10, &n) && n == 0);
    assert(LMTransportParseCount("18446744073709551615", 10, &n) && n == ULLONG_MAX);
    assert(LMTransportParseCount("aF", 16, &n) && n == 175);
    assert(!LMTransportParseCount("18446744073709551616", 10, &n));
    assert(!LMTransportParseCount("fffffffffffffffff", 16, &n));
    assert(!LMTransportParseCount("-1", 10, &n));
    assert(!LMTransportParseCount("+1", 10, &n));
    assert(!LMTransportParseCount("1 ", 10, &n));
    assert(!LMTransportParseCount(" 1", 10, &n));
    assert(!LMTransportParseCount("1\r\n", 10, &n));
    assert(!LMTransportParseCount("1,1", 10, &n));
    assert(!LMTransportParseCount("0x10", 16, &n));
    assert(!LMTransportParseCount("", 10, &n));
    assert(!LMTransportParseCount(NULL, 10, &n));
    assert(!LMTransportParseCount("1", 8, &n));
    assert(!LMTransportParseCount("1", 10, NULL));
    assert(LMTransportAPIHostAllowed("api.music.yandex.net"));
    assert(LMTransportAPIHostAllowed("API.MUSIC.YANDEX.NET"));
    assert(!LMTransportAPIHostAllowed("api.music.yandex.net.attacker.org"));
    assert(!LMTransportAPIHostAllowed("x.api.music.yandex.net"));
    assert(!LMTransportAPIHostAllowed(NULL));
    assert(LMTransportMediaHostAllowed("s763sas.storage.yandex.net"));
    assert(LMTransportMediaHostAllowed("STORAGE.YANDEX.NET"));
    assert(LMTransportMediaHostAllowed("storage.mds.yandex.net"));
    assert(!LMTransportMediaHostAllowed("storage.yandex.net.attacker.org"));
    assert(!LMTransportMediaHostAllowed("attackerstorage.yandex.net"));
    assert(!LMTransportMediaHostAllowed("storage.yandex.net."));
    assert(!LMTransportMediaHostAllowed("a..storage.yandex.net"));
    assert(!LMTransportMediaHostAllowed("user@storage.yandex.net"));
    assert(!LMTransportMediaHostAllowed("storage.yandex.net:443"));
    assert(!LMTransportMediaHostAllowed("https://storage.yandex.net"));
    assert(!LMTransportMediaHostAllowed("untrusted.example.org"));
    assert(!LMTransportMediaHostAllowed("127.0.0.1"));
    assert(!LMTransportMediaHostAllowed(NULL));
    assert(LMTransportResourceHostAllowed("avatars.yandex.net"));
    assert(!LMTransportMediaHostAllowed("avatars.yandex.net"));
    assert(!LMTransportResourceHostAllowed("x.avatars.yandex.net"));
    assert(!LMTransportResourceHostAllowed("avatars.yandex.net.evil.test"));
    assert(LMTransportResourceHostAllowed("music-lyrics.s3-private.mds.yandex.net"));
    enum LMTransportFraming mode;
    assert(LMTransportResponseFraming(NULL, NULL, NULL, 100, &mode, &n) && mode == LMTransportClose);
    assert(LMTransportResponseFraming("0", NULL, NULL, 100, &mode, &n) && mode == LMTransportLength && n == 0);
    assert(LMTransportResponseFraming("100", NULL, "identity", 100, &mode, &n) && n == 100);
    assert(!LMTransportResponseFraming("101", NULL, NULL, 100, &mode, &n));
    assert(!LMTransportResponseFraming("", NULL, NULL, 100, &mode, &n));
    assert(!LMTransportResponseFraming("1, 1", NULL, NULL, 100, &mode, &n));
    assert(!LMTransportResponseFraming("18446744073709551616", NULL, NULL, 100, &mode, &n));
    assert(LMTransportResponseFraming(NULL, "chunked", NULL, 100, &mode, &n) && mode == LMTransportChunked);
    assert(!LMTransportResponseFraming("0", "chunked", NULL, 100, &mode, &n));
    assert(!LMTransportResponseFraming(NULL, "gzip, chunked", NULL, 100, &mode, &n));
    assert(!LMTransportResponseFraming(NULL, "chunked, chunked", NULL, 100, &mode, &n));
    assert(!LMTransportResponseFraming(NULL, NULL, "gzip", 100, &mode, &n));
    assert(!LMTransportResponseFraming(NULL, NULL, "br", 100, &mode, &n));
    assert(LMTransportFramingHeader("content-length"));
    assert(LMTransportFramingHeader("transfer-encoding"));
    assert(!LMTransportFramingHeader("content-type"));
    assert(LMTransportStatusAllowed(200, 0));
    assert(LMTransportStatusAllowed(206, 1));
    assert(LMTransportStatusAllowed(416, 1));
    assert(!LMTransportStatusAllowed(416, 0));
    assert(!LMTransportStatusAllowed(302, 1));
    assert(!LMTransportStatusAllowed(401, 0));
    assert(LMTransportAppendAllowed(0, 100, 100));
    assert(LMTransportAppendAllowed(100, 0, 100));
    assert(!LMTransportAppendAllowed(100, 1, 100));
    assert(!LMTransportAppendAllowed(101, 0, 100));
    assert(!LMTransportAppendAllowed(ULLONG_MAX, 1, 100));
    puts("transport_rules: all assertions passed");
    return 0;
}
