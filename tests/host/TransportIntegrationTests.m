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
        (strcmp(node, "api.music.yandex.net") && strcmp(node, "oauth.yandex.ru") && strcmp(node, "fixture.storage.yandex.net") && strcmp(node, "alias.storage.yandex.net") && strcmp(node, "avatars.yandex.net") && strcmp(node, "music-lyrics.s3-private.mds.yandex.net") && strcmp(node, "wrong.music.yandex.net"))) return EAI_NONAME;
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

@interface CancelFixture : NSObject
+ (void)cancelLater:(NSArray *)arguments;
@end
@implementation CancelFixture
+ (void)cancelLater:(NSArray *)arguments {
    NSAutoreleasePool *pool=[[NSAutoreleasePool alloc] init];
    usleep([[arguments objectAtIndex:1] unsignedIntValue] * 1000);
    [[arguments objectAtIndex:0] cancel];
    [pool drain];
}
@end

static int ConcurrentTLSScenario(void) {
    NSObject *monitor=[NSObject new];
    __block NSUInteger successes=0,errors=0;
    double started=Now();
    for (NSUInteger round=0;round<4;round++) {
        NSMutableArray *operations=[NSMutableArray array];
        for (NSUInteger i=0;i<4;i++) {
            NSMutableURLRequest *request=[NSMutableURLRequest requestWithURL:[NSURL URLWithString:[NSString stringWithFormat:@"https://api.music.yandex.net/length?stress=%lu-%lu",(unsigned long)round,(unsigned long)i]]];
            if (i>=2) [NSURLProtocol setProperty:[NSNumber numberWithBool:YES] forKey:@"LocalMusic.PlaybackPreparation" inRequest:request];
            NSOperation *operation=[LMHTTPTransport sendRequest:request completion:^(NSData *data,NSHTTPURLResponse *response,NSError *error) {
                @synchronized(monitor) { if (!error && response.statusCode==200 && data.length==5) successes++; else errors++; }
            }];
            [operations addObject:operation];
        }
        for (NSOperation *operation in operations) [operation waitUntilFinished];
    }
    NSDictionary *report=[NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithUnsignedInteger:successes],@"successes",[NSNumber numberWithUnsignedInteger:errors],@"errors",[NSNumber numberWithDouble:Now()-started],@"elapsed",nil];
    NSData *json=[NSJSONSerialization dataWithJSONObject:report options:0 error:NULL];fwrite(json.bytes,1,json.length,stdout);fputc('\n',stdout);
    [monitor release];return 0;
}

static int PlaybackLaneScenario(void) {
    __block BOOL headersA=NO,headersB=NO,playbackSuccess=NO,ordinarySuccess=NO;
    __block NSInteger blockerErrorA=0,blockerErrorB=0;
    NSURL *blocked=[NSURL URLWithString:@"https://api.music.yandex.net/lane-block"];
    NSOperation *a=[[LMHTTPTransport sendRequest:[NSURLRequest requestWithURL:blocked] completion:^(NSData *data,NSHTTPURLResponse *response,NSError *error){ (void)data;blockerErrorA=error.code;headersA=response.statusCode==200; }] retain];
    NSOperation *b=[[LMHTTPTransport sendRequest:[NSURLRequest requestWithURL:blocked] completion:^(NSData *data,NSHTTPURLResponse *response,NSError *error){ (void)data;blockerErrorB=error.code;headersB=response.statusCode==200; }] retain];
    /* Wait for the real fixture to send both blocked responses, not a fixed
     * scheduling sleep which can cancel workers before they even start. */
    const char *ready=getenv("LMTEST_LANE_READY"); double deadline=Now()+5;
    while (ready && access(ready,F_OK)!=0 && Now()<deadline) usleep(10000);
    BOOL occupied=ready && access(ready,F_OK)==0 && [a isExecuting] && [b isExecuting];
    NSOperation *ordinary=[[LMHTTPTransport sendRequest:[NSURLRequest requestWithURL:[NSURL URLWithString:@"https://api.music.yandex.net/lane-unmarked"]] completion:^(NSData *data,NSHTTPURLResponse *response,NSError *error){ ordinarySuccess=!error && response.statusCode==200 && data.length==5; }] retain];
    NSMutableURLRequest *request=[NSMutableURLRequest requestWithURL:[NSURL URLWithString:@"https://api.music.yandex.net/lane-playback"]];
    [NSURLProtocol setProperty:[NSNumber numberWithBool:YES] forKey:@"LocalMusic.PlaybackPreparation" inRequest:request];
    double started=Now();
    NSOperation *playback=[[LMHTTPTransport sendRequest:request completion:^(NSData *data,NSHTTPURLResponse *response,NSError *error){ playbackSuccess=!error && response.statusCode==200 && data.length==5; }] retain];
    [playback waitUntilFinished]; double elapsed=Now()-started;
    BOOL ordinaryWaited=![ordinary isExecuting] && ![ordinary isFinished];
    [a cancel];[b cancel];[a waitUntilFinished];[b waitUntilFinished];[ordinary waitUntilFinished];
    NSDictionary *report=[NSDictionary dictionaryWithObjectsAndKeys:
        [NSNumber numberWithInteger:blockerErrorA],@"blockerErrorA",[NSNumber numberWithInteger:blockerErrorB],@"blockerErrorB",[NSNumber numberWithBool:[a isFinished]],@"blockerAFinished",[NSNumber numberWithBool:occupied],@"twoDefaultWorkersOccupied",[NSNumber numberWithBool:headersA&&headersB],@"blockerHeadersSeen",
        [NSNumber numberWithBool:playbackSuccess],@"playbackSuccess",[NSNumber numberWithDouble:elapsed],@"playbackElapsed",
        [NSNumber numberWithBool:ordinaryWaited],@"ordinaryWaited",[NSNumber numberWithBool:ordinarySuccess],@"ordinaryRecovered",nil];
    NSData *json=[NSJSONSerialization dataWithJSONObject:report options:0 error:NULL];fwrite(json.bytes,1,json.length,stdout);fputc('\n',stdout);
    [a release];[b release];[ordinary release];[playback release];return 0;
}

int main(int argc, char **argv) {
    signal(SIGSEGV, CrashTrace);
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    if (argc != 2 || !getenv("LMTEST_CA") || !getenv("LMTEST_PORT")) return 2;
    Method method = class_getInstanceMethod([NSBundle class], @selector(pathForResource:ofType:));
    originalBundlePath = method_setImplementation(method, (IMP)BundleCA);
    NSDictionary *options = [NSJSONSerialization JSONObjectWithData:[[NSString stringWithUTF8String:argv[1]] dataUsingEncoding:NSUTF8StringEncoding] options:0 error:NULL];
    if ([[options objectForKey:@"concurrentTLSScenario"] boolValue]) { int status=ConcurrentTLSScenario();[pool drain];return status; }
    if ([[options objectForKey:@"playbackLaneScenario"] boolValue]) { int status=PlaybackLaneScenario();[pool drain];return status; }
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:[options objectForKey:@"url"]]];
    NSDictionary *headers = [options objectForKey:@"headers"];
    for (NSString *key in headers) [request setValue:[headers objectForKey:key] forHTTPHeaderField:key];
    if ([options objectForKey:@"method"]) [request setHTTPMethod:[options objectForKey:@"method"]];
    if ([options objectForKey:@"body"]) [request setHTTPBody:[[options objectForKey:@"body"] dataUsingEncoding:NSUTF8StringEncoding]];
    if ([[options objectForKey:@"mediaRedirects"] boolValue]) [LMHTTPTransport allowMediaRedirectsForRequest:request];
    __block NSUInteger responseCount = 0, chunks = 0, bytes = 0;
    __block NSInteger status = 0;
    __block double firstChunk = -1;
    __block BOOL sawRange = NO, intermediateHeader = NO;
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
        if ([[options objectForKey:@"cancelAfterMilliseconds"] unsignedIntegerValue])
            [NSThread detachNewThreadSelector:@selector(cancelLater:) toTarget:[CancelFixture class]
                withObject:[NSArray arrayWithObjects:operation,[options objectForKey:@"cancelAfterMilliseconds"],nil]];
        [operation waitUntilFinished];
    } else success = [LMHTTPTransport streamRequest:request response:^BOOL(NSHTTPURLResponse *response) {
        responseCount++; status = response.statusCode;
        intermediateHeader = [[response allHeaderFields] objectForKey:@"x-intermediate"] != nil;
        sawRange = [[response allHeaderFields] objectForKey:@"content-range"] != nil;
        return ![[options objectForKey:@"abortHeaders"] boolValue];
    } data:^BOOL(NSData *data) {
        if (firstChunk < 0) firstChunk = Now() - started;
        chunks++; bytes += data.length;
        return ![[options objectForKey:@"abortData"] boolValue];
    } cancelled:^BOOL {
        return [[options objectForKey:@"cancelled"] boolValue] || ([[options objectForKey:@"cancelAfterElapsedMilliseconds"] doubleValue]>0 && (Now()-started)*1000 >= [[options objectForKey:@"cancelAfterElapsedMilliseconds"] doubleValue]);
    } error:&error];
    double requestElapsed = Now() - started;
    __block NSUInteger recoveryCount = 0;
    for (NSUInteger i = 0; i < [[options objectForKey:@"recoveryRequests"] unsignedIntegerValue] && i < 3; i++) {
        NSURLRequest *recovery = [NSURLRequest requestWithURL:[NSURL URLWithString:@"https://api.music.yandex.net/length"]];
        NSOperation *next = [LMHTTPTransport sendRequest:recovery completion:^(NSData *data, NSHTTPURLResponse *response, NSError *failure) {
            if (!failure && response.statusCode == 200 && data.length == 5) recoveryCount++;
        }];
        [next waitUntilFinished];
    }
    NSDictionary *report = [NSDictionary dictionaryWithObjectsAndKeys:
        [NSNumber numberWithBool:success], @"success", [NSNumber numberWithInteger:status], @"status",
        [NSNumber numberWithUnsignedInteger:responseCount], @"responses", [NSNumber numberWithUnsignedInteger:chunks], @"chunks",
        [NSNumber numberWithUnsignedInteger:bytes], @"bytes", [NSNumber numberWithDouble:firstChunk], @"firstChunk",
        [NSNumber numberWithDouble:requestElapsed], @"elapsed", [NSNumber numberWithUnsignedInteger:recoveryCount], @"recoveryCount", [NSNumber numberWithBool:sawRange], @"contentRange", [NSNumber numberWithBool:intermediateHeader], @"intermediateHeader",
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
