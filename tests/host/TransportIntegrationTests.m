/* Real Objective-C transport, real mbedTLS, real TLS/HTTP bytes from loopback.
 * Linker DNS wrapper and bundle-CA swizzle exist ONLY in this test executable.
 * Production domain/port/TLS/certificate checks remain unchanged. */
#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import "LMHTTPTransport.h"
#import "LMTransportRules.h"
#include <netdb.h>
#include <stdlib.h>
#include <string.h>
#include <sys/time.h>
#include <signal.h>
#include <execinfo.h>
#include <unistd.h>

static void CrashTrace(int signalNumber) {
    void *frames[64]; int count = backtrace(frames, 64);
    backtrace_symbols_fd(frames, count, STDERR_FILENO); _exit(128 + signalNumber);
}

int __real_getaddrinfo(const char *, const char *, const struct addrinfo *, struct addrinfo **);
int __wrap_getaddrinfo(const char *node, const char *service, const struct addrinfo *hints, struct addrinfo **result) {
    if (!node || !service || strcmp(service, "443") ||
        (strcmp(node, "api.music.yandex.net") && strcmp(node, "oauth.yandex.ru") && strcmp(node, "fixture.storage.yandex.net") && strcmp(node, "avatars.yandex.net") && strcmp(node, "wrong.music.yandex.net"))) return EAI_NONAME;
    return __real_getaddrinfo("127.0.0.1", getenv("LMTEST_PORT"), hints, result);
}
static IMP originalBundlePath;
@interface LMAPIClient : NSObject
+ (BOOL)isAllowedMediaURL:(NSURL *)url;
@end
static NSString *BundleCA(id self, SEL selector, NSString *name, NSString *type) {
    if ([name isEqualToString:@"cacert"] && [type isEqualToString:@"pem"]) return [NSString stringWithUTF8String:getenv("LMTEST_CA")];
    return ((NSString *(*)(id, SEL, NSString *, NSString *))originalBundlePath)(self, selector, name, type);
}
@implementation LMAPIClient
+ (BOOL)isAllowedMediaURL:(NSURL *)url {
    return [[[url scheme] lowercaseString] isEqualToString:@"https"] && ![url user] && ![url password] &&
        (![url port] || [[url port] integerValue] == 443) && LMTransportMediaHostAllowed([[[url host] lowercaseString] UTF8String]);
}
@end
static double Now(void) { struct timeval t; gettimeofday(&t, NULL); return t.tv_sec + t.tv_usec / 1000000.0; }

int main(int argc, char **argv) {
    signal(SIGSEGV, CrashTrace);
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    if (argc != 2 || !getenv("LMTEST_CA") || !getenv("LMTEST_PORT")) return 2;
    Method method = class_getInstanceMethod([NSBundle class], @selector(pathForResource:ofType:));
    originalBundlePath = method_setImplementation(method, (IMP)BundleCA);
    NSDictionary *options = [NSJSONSerialization JSONObjectWithData:[[NSString stringWithUTF8String:argv[1]] dataUsingEncoding:NSUTF8StringEncoding] options:0 error:NULL];
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:[options objectForKey:@"url"]]];
    NSDictionary *headers = [options objectForKey:@"headers"];
    for (NSString *key in headers) [request setValue:[headers objectForKey:key] forHTTPHeaderField:key];
    if ([options objectForKey:@"method"]) [request setHTTPMethod:[options objectForKey:@"method"]];
    if ([options objectForKey:@"body"]) [request setHTTPBody:[[options objectForKey:@"body"] dataUsingEncoding:NSUTF8StringEncoding]];
    __block NSUInteger responseCount = 0, chunks = 0, bytes = 0;
    __block NSInteger status = 0;
    __block double firstChunk = -1;
    __block BOOL sawRange = NO;
    double started = Now();
    __block NSError *error = nil;
    __block NSString *returnedBody = nil;
    __block BOOL success = NO;
    if ([[options objectForKey:@"async"] boolValue]) {
        NSOperation *operation = [LMHTTPTransport sendRequest:request completion:^(NSData *data, NSHTTPURLResponse *response, NSError *failure) {
            responseCount = response ? 1 : 0; status = response.statusCode;
            bytes = data.length; success = failure == nil; error = [failure retain];
            returnedBody = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
        }];
        [operation waitUntilFinished];
    } else success = [LMHTTPTransport streamRequest:request response:^BOOL(NSHTTPURLResponse *response) {
        responseCount++; status = response.statusCode;
        sawRange = [[response allHeaderFields] objectForKey:@"content-range"] != nil;
        return ![[options objectForKey:@"abortHeaders"] boolValue];
    } data:^BOOL(NSData *data) {
        if (firstChunk < 0) firstChunk = Now() - started;
        chunks++; bytes += data.length;
        return ![[options objectForKey:@"abortData"] boolValue];
    } cancelled:^BOOL {
        return [[options objectForKey:@"cancelled"] boolValue];
    } error:&error];
    NSDictionary *report = [NSDictionary dictionaryWithObjectsAndKeys:
        [NSNumber numberWithBool:success], @"success", [NSNumber numberWithInteger:status], @"status",
        [NSNumber numberWithUnsignedInteger:responseCount], @"responses", [NSNumber numberWithUnsignedInteger:chunks], @"chunks",
        [NSNumber numberWithUnsignedInteger:bytes], @"bytes", [NSNumber numberWithDouble:firstChunk], @"firstChunk",
        [NSNumber numberWithDouble:Now() - started], @"elapsed", [NSNumber numberWithBool:sawRange], @"contentRange",
        [NSNumber numberWithInteger:error ? error.code : 0], @"errorCode", nil];
    if (returnedBody) {
        NSMutableDictionary *withBody = [NSMutableDictionary dictionaryWithDictionary:report];
        [withBody setObject:returnedBody forKey:@"body"]; report = withBody;
    }
    NSData *json = [NSJSONSerialization dataWithJSONObject:report options:0 error:NULL];
    fwrite(json.bytes, 1, json.length, stdout); fputc('\n', stdout);
    [returnedBody release]; if ([[options objectForKey:@"async"] boolValue]) [error release];
    [pool drain]; return 0;
}
