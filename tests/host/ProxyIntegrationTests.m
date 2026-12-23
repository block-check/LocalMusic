#import <Foundation/Foundation.h>
#import "LMStreamProxy.h"
#import "LMAPIClient.h"
#import "LMHTTPTransport.h"
#import "LMDiskCache.h"
#import "LMCredentials.h"
#include "LMTransportRules.h"
#include <sys/socket.h>
#include <sys/time.h>
#include <netinet/in.h>
#include <arpa/inet.h>
#include <unistd.h>
#include <errno.h>
#include <signal.h>
#include <Block.h>
#include <execinfo.h>

static LMDiskCache *fixtureCache;
static NSString *fixtureToken=@"proxy-cache-fixture-only";
@implementation LMDiskCache (ProxyFixture)
+ (LMDiskCache *)sharedCache { return fixtureCache; }
@end
@implementation LMCredentials
+ (NSString *)token { return fixtureToken; }
+ (BOOL)setToken:(NSString *)token error:(NSError **)error {(void)error;fixtureToken=token;return YES;}
+ (void)deleteToken { fixtureToken=nil; }
@end

static NSObject *lock;
static NSString *mode;
static NSMutableArray *requests;
static int dataCallbacks, cancellationObserved, failures, checks;
static NSString *refreshMode;
static int refreshCalls, refreshCompletions, refreshCancellations;
static LMStreamProxy *fixtureProxyToStop;
static void CrashTrace(int number) { void *frames[64]; int count = backtrace(frames, 64); backtrace_symbols_fd(frames, count, STDERR_FILENO); _exit(128 + number); }
#define CHECK(x, message) do { ++checks; if (!(x)) { ++failures; fprintf(stderr, "FAIL: %s\n", message); } } while (0)

/* External HTTPS is the only transport effect replaced. The actual production
 * LMStreamProxy .m, sockets, NSOperationQueue, header parser, validation and
 * chunk relay execute in this process. Blocks run synchronously and are never
 * copied by this fixture (GNU runtime block ownership differs from Apple). */
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wincomplete-implementation"
@implementation LMAPIRequest
- (void)cancel {}
- (BOOL)isCancelled { return NO; }
@end
@interface LMRefreshFixture : LMAPIRequest {
    LMAPICompletion _callback;
    NSString *_fixtureMode;
    BOOL _fixtureCancelled, _fixtureFinished;
}
- (id)initWithCompletion:(LMAPICompletion)callback mode:(NSString *)fixtureMode;
- (void)deliver;
@end
@implementation LMRefreshFixture
- (id)initWithCompletion:(LMAPICompletion)callback mode:(NSString *)fixtureMode {
    if ((self = [super init])) { _callback = Block_copy(callback); _fixtureMode = [fixtureMode copy]; }
    return self;
}
- (BOOL)isCancelled { @synchronized(self) { return _fixtureCancelled; } }
- (void)cancel {
    LMAPICompletion callback = NULL;
    @synchronized(self) {
        if (_fixtureCancelled || _fixtureFinished) return;
        _fixtureCancelled = YES;
        if (![_fixtureMode isEqualToString:@"late"]) { callback = _callback; _callback = NULL; }
    }
    @synchronized(lock) { ++refreshCancellations; }
    if (callback) Block_release(callback);
}
- (void)deliver {
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    if (![_fixtureMode isEqualToString:@"synchronous"]) usleep(([_fixtureMode isEqualToString:@"slow"] || [_fixtureMode isEqualToString:@"late"]) ? 1000000 : 250000);
    LMAPICompletion callback = NULL;
    @synchronized(self) { callback = _callback; _callback = NULL; _fixtureFinished = YES; }
    if (callback) {
        if ([_fixtureMode isEqualToString:@"failure"]) callback(nil, [NSError errorWithDomain:@"Fixture" code:1 userInfo:nil]);
        else callback([NSURL URLWithString:[_fixtureMode isEqualToString:@"hostile"] ? @"https://untrusted.example.org/file.mp3" : @"https://test.storage.yandex.net/fresh.mp3"], nil);
        @synchronized(lock) { ++refreshCompletions; }
        Block_release(callback);
    }
    [pool drain];
}
- (void)dealloc { if (_callback) Block_release(_callback); [_fixtureMode release]; [super dealloc]; }
@end
@implementation LMAPIClient
+ (LMAPIClient *)sharedClient { static LMAPIClient *client; @synchronized(self) { if (!client) client = [[self alloc] init]; } return client; }
- (LMAPIRequest *)streamURLForTrackID:(NSString *)trackID completion:(LMAPICompletion)completion {
    NSString *fixtureMode;
    @synchronized(lock) { ++refreshCalls; fixtureMode = [[refreshMode copy] autorelease]; }
    CHECK([trackID isEqualToString:@"fixture-track"], "refresh requests only the proxy's track ID");
    LMRefreshFixture *fixture = [[[LMRefreshFixture alloc] initWithCompletion:completion mode:fixtureMode] autorelease];
    if ([fixtureMode isEqualToString:@"synchronous"]) [fixture deliver];
    else [NSThread detachNewThreadSelector:@selector(deliver) toTarget:fixture withObject:nil];
    if ([fixtureMode isEqualToString:@"stop-before-return"]) [fixtureProxyToStop stop];
    return fixture;
}
+ (BOOL)isAllowedMediaURL:(NSURL *)url {
    return [[url scheme] isEqualToString:@"https"] && ![url user] && ![url password] &&
        (![url port] || [[url port] integerValue] == 443) && LMTransportMediaHostAllowed([[url host] UTF8String]);
}
@end

@implementation LMHTTPTransport
+ (void)allowMediaRedirectsForRequest:(NSMutableURLRequest *)request { [NSURLProtocol setProperty:[NSNumber numberWithBool:YES] forKey:@"ProxyFixture.MediaRedirects" inRequest:request]; }
+ (BOOL)streamRequest:(NSURLRequest *)request response:(BOOL (^)(NSHTTPURLResponse *))response data:(BOOL (^)(NSData *))data cancelled:(BOOL (^)(void))cancelled error:(NSError **)error {
    NSString *fixture;
    @synchronized(lock) { fixture = [[mode copy] autorelease]; [requests addObject:[[request copy] autorelease]]; }
    if([fixture isEqual:@"transport-error"] || [fixture isEqual:@"unknown-error"]) {
        if(error)*error=[NSError errorWithDomain:[fixture isEqual:@"unknown-error"]?@"PRIVATE-DOMAIN":@"LocalMusic.Transport" code:308 userInfo:[NSDictionary dictionaryWithObjectsAndKeys:@"PRIVATE https://host/PRIVATE?signature=PRIVATE",NSLocalizedDescriptionKey,@"OAuth PRIVATE",@"Authorization",nil]];
        return NO;
    }
    NSMutableDictionary *headers = [NSMutableDictionary dictionaryWithObjectsAndKeys:@"audio/mpeg", @"Content-Type", @"10", @"Content-Length", @"bytes", @"Accept-Ranges", nil];
    NSInteger status = 200;
    NSString *body = @"HELLOWORLD";
    NSString *range = [request valueForHTTPHeaderField:@"Range"];
    if ([range isEqualToString:@"bytes=0-1"]) { status = 206; body = @"HE"; [headers setObject:@"bytes 0-1/10" forKey:@"Content-Range"]; }
    else if ([range isEqualToString:@"bytes=0-9"]) { status = 206; [headers setObject:@"bytes 0-9/10" forKey:@"Content-Range"]; }
    else if ([range isEqualToString:@"bytes=5-9"]) { status = 206; body = @"WORLD"; [headers setObject:@"bytes 5-9/10" forKey:@"Content-Range"]; }
    else if ([range isEqualToString:@"bytes=-3"]) { status = 206; body = @"RLD"; [headers setObject:@"bytes 7-9/10" forKey:@"Content-Range"]; }
    [headers setObject:[NSString stringWithFormat:@"%lu", (unsigned long)[body length]] forKey:@"Content-Length"];
    if ([fixture isEqualToString:@"badmime"]) [headers setObject:@"text/html" forKey:@"Content-Type"];
    if ([fixture isEqualToString:@"badlength"]) { status = 206; [headers setObject:@"bytes 0-9/10" forKey:@"Content-Range"]; [headers setObject:@"2" forKey:@"Content-Length"]; }
    if ([fixture isEqualToString:@"416"]) { status = 416; [headers setObject:@"bytes */10" forKey:@"Content-Range"]; }
    NSHTTPURLResponse *reply = [[[NSHTTPURLResponse alloc] initWithURL:request.URL statusCode:status HTTPVersion:@"HTTP/1.1" headerFields:headers] autorelease];
    if ([fixture isEqual:@"clear-before-response"]) [fixtureCache clear];
    if (!response(reply)) return NO;
    if([fixture isEqual:@"partialbody"] || [fixture isEqual:@"truncated"] || [fixture isEqual:@"clear-mid"]) {
        if(!data([@"HELLO" dataUsingEncoding:NSASCIIStringEncoding]))return NO;
        if([fixture isEqual:@"partialbody"])return YES;
        if([fixture isEqual:@"truncated"]){if(error)*error=[NSError errorWithDomain:@"LocalMusic.Transport" code:20 userInfo:nil];return NO;}
        [fixtureCache clear];return data([@"WORLD" dataUsingEncoding:NSASCIIStringEncoding]);
    }
    if ([fixture isEqualToString:@"progressive"] || [fixture isEqualToString:@"slow"]) {
        if (!data([@"HELLO" dataUsingEncoding:NSASCIIStringEncoding])) return NO;
        @synchronized(lock) { ++dataCallbacks; }
        for (int i = 0; i < 18; ++i) {
            usleep(50000);
            if (cancelled()) { @synchronized(lock) { ++cancellationObserved; } return NO; }
        }
        if (!data([@"WORLD" dataUsingEncoding:NSASCIIStringEncoding])) return NO;
        @synchronized(lock) { ++dataCallbacks; }
    } else {
        if (!data([body dataUsingEncoding:NSASCIIStringEncoding])) return NO;
        @synchronized(lock) { ++dataCallbacks; }
    }
    return YES;
}
@end
#pragma clang diagnostic pop

static double Now(void) { struct timeval time; gettimeofday(&time, NULL); return time.tv_sec + time.tv_usec / 1000000.0; }
static void Mode(NSString *value) { @synchronized(lock) { mode = value; [requests removeAllObjects]; dataCallbacks = cancellationObserved = 0; } }
static LMStreamProxy *Proxy(void) {
    NSError *error = nil;
    LMStreamProxy *proxy = [[LMStreamProxy alloc] initWithURL:[NSURL URLWithString:@"https://test.storage.yandex.net/test.mp3"] error:&error];
    CHECK(proxy && !error, "proxy starts with approved upstream");
    CHECK([[proxy.localURL host] isEqualToString:@"127.0.0.1"] && [proxy.localURL port], "endpoint binds IPv4 loopback ephemeral port");
    CHECK([[proxy.localURL path] length] >= 60, "endpoint contains cryptographic capability path");
    return proxy;
}
static int Connect(LMStreamProxy *proxy) {
    int fd = socket(AF_INET, SOCK_STREAM, 0);
    struct sockaddr_in peer; memset(&peer, 0, sizeof(peer)); peer.sin_family = AF_INET;
    peer.sin_addr.s_addr = htonl(INADDR_LOOPBACK); peer.sin_port = htons([[proxy.localURL port] unsignedShortValue]);
    struct timeval timeout = {3, 0}; setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, sizeof(timeout));
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, sizeof(timeout));
    if (connect(fd, (struct sockaddr *)&peer, sizeof(peer))) { close(fd); return -1; }
    return fd;
}
static BOOL Send(int fd, NSString *text) {
    NSData *data = [text dataUsingEncoding:NSASCIIStringEncoding]; const char *bytes = data.bytes; NSUInteger sent = 0;
    while (sent < data.length) {
        ssize_t count = send(fd, bytes + sent, data.length - sent, MSG_NOSIGNAL);
        if (count < 0 && errno == EINTR) continue;
        if (count <= 0) return NO; sent += count;
    }
    return YES;
}
static NSString *Read(int fd) {
    NSMutableData *data = [NSMutableData data]; char block[1024]; ssize_t count;
    while ((count = recv(fd, block, sizeof(block), 0)) > 0) {
        [data appendBytes:block length:count]; if (data.length > 65536) break;
    }
    return [[[NSString alloc] initWithData:data encoding:NSASCIIStringEncoding] autorelease];
}
static NSString *Request(LMStreamProxy *proxy, NSString *method, NSString *extra) {
    return [NSString stringWithFormat:@"%@ %@ HTTP/1.1\r\nHost: 127.0.0.1:%@\r\n%@\r\n", method, proxy.localURL.path, proxy.localURL.port, extra ?: @""];
}
static NSString *Exchange(LMStreamProxy *proxy, NSString *request) {
    int fd = Connect(proxy); CHECK(fd >= 0, "local TCP client connects");
    CHECK(Send(fd, request), "local client sends request"); NSString *response = Read(fd); close(fd); return response;
}
static BOOL Contains(NSString *text, NSString *part) { return text && [text rangeOfString:part].location != NSNotFound; }
static void Finish(LMStreamProxy *proxy) { [proxy stop]; [proxy release]; usleep(50000); }

static void TestProgressive(void) {
    Mode(@"progressive"); LMStreamProxy *proxy = Proxy(); int fd = Connect(proxy);
    double begin = Now(); CHECK(Send(fd, Request(proxy, @"GET", nil)), "progressive GET sent");
    NSMutableData *received = [NSMutableData data]; char block[1024];
    while (YES) {
        ssize_t count = recv(fd, block, sizeof(block), 0); if (count <= 0) break;
        [received appendBytes:block length:count];
        NSString *partial = [[[NSString alloc] initWithData:received encoding:NSASCIIStringEncoding] autorelease];
        if (Contains(partial, @"HELLO")) break;
    }
    NSString *first = [[[NSString alloc] initWithData:received encoding:NSASCIIStringEncoding] autorelease];
    CHECK(Contains(first, @"200 OK") && Contains(first, @"HELLO") && !Contains(first, @"WORLD"), "first audio bytes delivered before final upstream chunk");
    CHECK(Now() - begin < 0.75, "first chunk delivered before 900ms delayed final chunk");
    NSString *tail = Read(fd); CHECK(Contains(tail, @"WORLD"), "remaining chunk forwarded after delay");
    close(fd); Finish(proxy);
}

static void TestRangesAndHead(void) {
    Mode(@"normal"); LMStreamProxy *proxy = Proxy();
    NSArray *ranges = [NSArray arrayWithObjects:@"bytes=0-1", @"bytes=5-9", @"bytes=-3", nil];
    NSArray *bodies = [NSArray arrayWithObjects:@"HE", @"WORLD", @"RLD", nil];
    for (NSUInteger i = 0; i < ranges.count; ++i) {
        NSString *reply = Exchange(proxy, Request(proxy, @"GET", [NSString stringWithFormat:@"Range: %@\r\nAuthorization: OAuth injected\r\nCookie: injected\r\n", [ranges objectAtIndex:i]]));
        CHECK(Contains(reply, @"206 Partial Content"), "range response status forwarded");
        CHECK([reply hasSuffix:[bodies objectAtIndex:i]], "correct seek/suffix bytes relayed");
        @synchronized(lock) {
            NSURLRequest *upstream = [requests lastObject];
            CHECK([[upstream valueForHTTPHeaderField:@"Range"] isEqual:[ranges objectAtIndex:i]], "exact validated Range forwarded upstream");
            CHECK(![upstream valueForHTTPHeaderField:@"Authorization"] && ![upstream valueForHTTPHeaderField:@"Cookie"], "local auth/cookie never forwarded");
        }
    }
    int before; @synchronized(lock) { before = dataCallbacks; }
    NSString *head = Exchange(proxy, Request(proxy, @"HEAD", nil));
    CHECK(Contains(head, @"200 OK") && [head hasSuffix:@"\r\n\r\n"] && !Contains(head, @"HELLO"), "HEAD sends headers without body");
    @synchronized(lock) { CHECK(before == dataCallbacks, "HEAD stops upstream before body callback"); }
    Mode(@"416"); NSString *unsatisfied = Exchange(proxy, Request(proxy, @"GET", @"Range: bytes=999-\r\n"));
    CHECK(Contains(unsatisfied, @"416 Range Not Satisfiable") && Contains(unsatisfied, @"Content-Range: bytes */10"), "416 and safe unsatisfied content range forwarded");
    Mode(@"badmime"); CHECK(Contains(Exchange(proxy, Request(proxy, @"GET", nil)), @"502"), "non-audio upstream rejected");
    Mode(@"badlength"); CHECK(Contains(Exchange(proxy, Request(proxy, @"GET", @"Range: bytes=0-1\r\n")), @"502"), "inconsistent partial length rejected");
    Finish(proxy);
}

static void TestLocalRejections(void) {
    Mode(@"normal"); LMStreamProxy *proxy = Proxy();
    NSArray *bad = [NSArray arrayWithObjects:
        [NSString stringWithFormat:@"GET /stream/wrong.mp3 HTTP/1.1\r\nHost: 127.0.0.1:%@\r\n\r\n", proxy.localURL.port],
        [NSString stringWithFormat:@"GET %@ HTTP/1.1\r\nHost: evil.test\r\n\r\n", proxy.localURL.path],
        Request(proxy, @"POST", nil), Request(proxy, @"GET", @"Range: bytes=0-1\r\nRange: bytes=2-3\r\n"),
        Request(proxy, @"GET", @"Range: bytes=0-1,3-4\r\n"), Request(proxy, @"GET", @"Transfer-Encoding: chunked\r\n"),
        Request(proxy, @"GET", @"Content-Length: 1\r\n"), [Request(proxy, @"GET", nil) stringByAppendingString:@"smuggled"],
        [NSString stringWithFormat:@"GET %@ HTTP/1.1\r\n\r\n", proxy.localURL.path],
        Request(proxy, @"GET", [NSString stringWithFormat:@"Host: 127.0.0.1:%@\r\n", proxy.localURL.port]),
        [NSString stringWithFormat:@"GET %@ HTTP/1.1%Cextra\r\nHost: 127.0.0.1:%@\r\n\r\n", proxy.localURL.path, (unichar)0, proxy.localURL.port],
        [NSString stringWithFormat:@"GET %@?wrong HTTP/1.1\r\nHost: 127.0.0.1:%@\r\n\r\n", proxy.localURL.path, proxy.localURL.port], nil];
    for (NSString *request in bad) CHECK(Contains(Exchange(proxy, request), @"400"), "unsafe local request rejected");
    @synchronized(lock) { CHECK(requests.count == 0, "rejected requests never contact upstream"); }
    NSMutableString *large = [NSMutableString stringWithString:Request(proxy, @"GET", nil)];
    [large setString:[NSString stringWithFormat:@"GET %@ HTTP/1.1\r\nX: ", proxy.localURL.path]];
    for (NSUInteger i = 0; i < 17000; ++i) [large appendString:@"a"];
    CHECK(Contains(Exchange(proxy, large), @"431"), "oversized headers rejected");
    Finish(proxy);
}

static void TestFragmentedRequestAndOrigins(void) {
    Mode(@"normal");
    NSArray *bad = [NSArray arrayWithObjects:@"http://test.storage.yandex.net/a", @"https://storage.yandex.net.evil.test/a",
        @"https://user:secret@storage.yandex.net/a", @"https://127.0.0.1/a", nil];
    for (NSString *url in bad) {
        NSError *error = nil;
        LMStreamProxy *rejected = [[LMStreamProxy alloc] initWithURL:[NSURL URLWithString:url] error:&error];
        CHECK(!rejected && error, "proxy rejects unsafe upstream before starting listener"); [rejected release];
    }
    LMStreamProxy *proxy = Proxy(), *other = Proxy();
    CHECK(![proxy.localURL.path isEqual:other.localURL.path], "independent proxy capabilities are distinct");
    int fd = Connect(proxy);
    NSString *request = Request(proxy, @"GET", nil);
    CHECK(Send(fd, [request substringToIndex:request.length - 1]), "fragmented request first part sent");
    usleep(50000);
    CHECK(Send(fd, [request substringFromIndex:request.length - 1]), "fragmented final header byte sent");
    NSString *response = Read(fd); close(fd);
    CHECK(Contains(response, @"200 OK") && [response hasSuffix:@"HELLOWORLD"], "CRLF boundary split across TCP reads parsed correctly");
    Finish(other); Finish(proxy);
}

static void TestConcurrencyAndStop(void) {
    Mode(@"normal"); LMStreamProxy *proxy = Proxy(); int clients[4];
    for (int i = 0; i < 4; ++i) { clients[i] = Connect(proxy); CHECK(clients[i] >= 0, "idle client occupies one bounded worker"); usleep(50000); }
    int fifth = Connect(proxy); CHECK(Contains(Read(fifth), @"503"), "fifth concurrent client rejected"); close(fifth);
    double start = Now(); [proxy stop];
    for (int i = 0; i < 4; ++i) { char c; CHECK(recv(clients[i], &c, 1, 0) <= 0, "stop shuts down idle client"); close(clients[i]); }
    CHECK(Now() - start < 1, "stop is nonblocking and promptly wakes clients"); Finish(proxy);
    Mode(@"slow"); proxy = Proxy(); int fd = Connect(proxy); Send(fd, Request(proxy, @"GET", nil));
    char block[1024]; NSMutableData *received = [NSMutableData data];
    while (YES) {
        ssize_t count = recv(fd, block, sizeof(block), 0); if (count <= 0) break;
        [received appendBytes:block length:count];
        if (Contains([[[NSString alloc] initWithData:received encoding:NSASCIIStringEncoding] autorelease], @"HELLO")) break;
    }
    [proxy stop]; CHECK(recv(fd, block, sizeof(block), 0) <= 0, "stop closes active progressive stream"); close(fd);
    for (int i = 0; i < 30; ++i) { int cancelled; @synchronized(lock) { cancelled = cancellationObserved; } if (cancelled) break; usleep(50000); }
    @synchronized(lock) { CHECK(cancellationObserved > 0, "stop propagates cancellation to upstream"); }
    Finish(proxy);
}

static LMStreamProxy *TrackProxy(NSString *fixtureMode, BOOL old) {
    Mode(@"normal");
    @synchronized(lock) { refreshMode = fixtureMode; refreshCalls = refreshCompletions = refreshCancellations = 0; }
    NSError *error = nil;
    LMStreamProxy *proxy = [[LMStreamProxy alloc] initWithTrackID:@"fixture-track" initialURL:[NSURL URLWithString:@"https://test.storage.yandex.net/initial.mp3"] error:&error];
    CHECK(proxy && !error, "track-aware proxy initializes");
    if (old) [proxy setValue:[NSDate dateWithTimeIntervalSinceNow:-120] forKey:@"remoteURLDate"];
    return proxy;
}

static void TestSignedURLRefresh(void) {
    LMStreamProxy *proxy = TrackProxy(@"success", NO);
    CHECK(Contains(Exchange(proxy, Request(proxy, @"GET", nil)), @"200 OK"), "fresh signed URL plays without refresh");
    @synchronized(lock) { CHECK(refreshCalls == 0, "no unnecessary refresh before expiry"); CHECK([[[requests lastObject] URL].path isEqualToString:@"/initial.mp3"], "initial URL used while fresh"); }
    Finish(proxy);

    proxy = TrackProxy(@"success", YES);
    int clients[2];
    for (int i = 0; i < 2; i++) { clients[i] = Connect(proxy); CHECK(Send(clients[i], Request(proxy, @"GET", @"Range: bytes=0-1\r\n")), "concurrent stale-URL range sent"); }
    for (int i = 0; i < 2; i++) { CHECK(Contains(Read(clients[i]), @"206 Partial Content"), "new range succeeds after URL refresh"); close(clients[i]); }
    @synchronized(lock) {
        CHECK(refreshCalls == 1 && refreshCompletions == 1, "simultaneous range clients coalesce one refresh");
        CHECK(requests.count == 2, "both ranges contact upstream only after refresh");
        for (NSURLRequest *request in requests) CHECK([request.URL.path isEqualToString:@"/fresh.mp3"] && ![request valueForHTTPHeaderField:@"Authorization"], "fresh media URL used without OAuth");
    }
    CHECK(Contains(Exchange(proxy, Request(proxy, @"GET", nil)), @"200 OK"), "subsequent request reuses refreshed URL");
    @synchronized(lock) { CHECK(refreshCalls == 1, "recent refreshed URL not refreshed repeatedly"); }
    Finish(proxy);

    for (NSString *fixtureMode in [NSArray arrayWithObjects:@"failure", @"hostile", nil]) {
        proxy = TrackProxy(fixtureMode, YES);
        CHECK(Contains(Exchange(proxy, Request(proxy, @"GET", nil)), @"502"), "failed or hostile refresh produces local502");
        @synchronized(lock) { CHECK(requests.count == 0, "bad refresh never sends stale URL or hostile upstream request"); }
        Finish(proxy);
    }
    proxy = TrackProxy(@"slow", YES);
    int fd = Connect(proxy); CHECK(Send(fd, Request(proxy, @"GET", nil)), "refresh-pending request sent");
    for (int i = 0; i < 30; i++) { int calls; @synchronized(lock) { calls = refreshCalls; } if (calls) break; usleep(10000); }
    double before = Now(); [proxy stop];
    char byte; CHECK(recv(fd, &byte, 1, 0) <= 0 && Now() - before < .5, "stop promptly wakes refresh-pending client"); close(fd);
    usleep(1100000);
    @synchronized(lock) { CHECK(refreshCancellations == 1 && refreshCompletions == 0 && requests.count == 0, "stop cancels pending composite refresh and suppresses completion"); }
    Finish(proxy);
    proxy = TrackProxy(@"synchronous", YES);
    CHECK(Contains(Exchange(proxy, Request(proxy, @"GET", nil)), @"200 OK"), "synchronous refresh completes and plays");
    CHECK([proxy valueForKey:@"refreshRequest"] == nil, "synchronously finished refresh handle never attached");
    Finish(proxy);
    @synchronized(lock) { CHECK(refreshCancellations == 0, "finished synchronous refresh not cancelled again by stop"); }

    proxy = TrackProxy(@"stop-before-return", YES); fixtureProxyToStop = proxy;
    fd = Connect(proxy); CHECK(Send(fd, Request(proxy, @"GET", nil)), "stop-before-return fixture request sent");
    CHECK([Read(fd) length] == 0, "stop before handle return closes local client"); close(fd);
    fixtureProxyToStop = nil;
    usleep(350000);
    CHECK([proxy valueForKey:@"refreshRequest"] == nil, "stopped generation rejects returned refresh handle");
    @synchronized(lock) { CHECK(refreshCancellations == 1 && refreshCompletions == 0 && requests.count == 0, "returned handle cancelled when stop raced API method"); }
    Finish(proxy);

    proxy = TrackProxy(@"late", YES);
    fd = Connect(proxy); CHECK(Send(fd, Request(proxy, @"GET", nil)), "late callback fixture request sent");
    for (int i = 0; i < 30; i++) { int calls; @synchronized(lock) { calls = refreshCalls; } if (calls) break; usleep(10000); }
    [proxy stop]; (void)Read(fd); close(fd); usleep(1100000);
    @synchronized(lock) { CHECK(refreshCancellations == 1 && refreshCompletions == 1 && requests.count == 0, "misbehaving late callback after cancellation cannot restart stopped proxy"); }
    CHECK([proxy valueForKey:@"refreshRequest"] == nil, "late callback leaves refresh handle detached");
    Finish(proxy);
    NSError *error = nil;
    LMStreamProxy *invalid = [[LMStreamProxy alloc] initWithTrackID:@"" initialURL:[NSURL URLWithString:@"https://test.storage.yandex.net/x"] error:&error];
    CHECK(!invalid && error, "empty refresh track ID rejected safely"); [invalid release];
}

static LMStreamProxy *CacheProxy(void) {
    NSError *error=nil;LMStreamProxy *proxy=[[LMStreamProxy alloc] initWithTrackID:@"fixture-track" initialURL:[NSURL URLWithString:@"https://test.storage.yandex.net/cache.mp3"] error:&error];
    CHECK(proxy && !error,"track proxy initializes for actual disk-cache tee");return proxy;
}
static void TestDiskCacheTeeAndErrors(void) {
    NSString *key=[LMDiskCache keyForKind:@"audio" identifier:@"fixture-track" accountToken:fixtureToken];
    for(NSString *range in [NSArray arrayWithObjects:@"",@"Range: bytes=0-9\r\n",nil]) {
        [fixtureCache clear];Mode(@"normal");LMStreamProxy *proxy=CacheProxy();NSString *reply=Exchange(proxy,Request(proxy,@"GET",range));
        CHECK([reply hasSuffix:@"HELLOWORLD"],"complete200 or whole206 reaches local client");
        NSData *bytes=[fixtureCache dataForKey:key maxBytes:20];
        CHECK(bytes && [[[NSString alloc] initWithData:bytes encoding:NSASCIIStringEncoding] autorelease] && [bytes isEqual:[@"HELLOWORLD" dataUsingEncoding:NSASCIIStringEncoding]],"complete200 or whole206 promotes exact bytes into real disk cache");
        CHECK(!proxy.lastError,"successful full media transfer has no proxy error");
        @synchronized(lock){NSURLRequest *request=[requests lastObject];CHECK([[NSURLProtocol propertyForKey:@"ProxyFixture.MediaRedirects" inRequest:request] boolValue] && ![request valueForHTTPHeaderField:@"Authorization"],"proxy opts into media redirects without OAuth");}
        Finish(proxy);
    }
    LMStreamProxy *proxy=nil;
    for(NSString *range in [NSArray arrayWithObjects:@"Range: bytes=0-1\r\n",@"Range: bytes=5-9\r\n",nil]) {
        [fixtureCache clear];Mode(@"normal");proxy=CacheProxy();
        NSString *reply=Exchange(proxy,Request(proxy,@"GET",range));
        CHECK(Contains(reply,@"206 Partial Content"),"probe and seek ranges still relay partial media");
        CHECK(![fixtureCache fileURLForKey:key],"probe and seek partial206 never promote as full audio");Finish(proxy);
    }
    for(NSString *fixture in [NSArray arrayWithObjects:@"partialbody",@"truncated",@"clear-mid",@"clear-before-response",nil]) {
        [fixtureCache clear];Mode(fixture);proxy=CacheProxy();NSUInteger generation=fixtureCache.generation;
        NSString *reply=Exchange(proxy,Request(proxy,@"GET",nil));CHECK(Contains(reply,@"200 OK") && Contains(reply,@"HELLO"),"incomplete or invalidated transfer still exercises real local relay");
        CHECK(![fixtureCache fileURLForKey:key],"partial truncated and cleared-generation writers do not promote");
        if([fixture isEqual:@"clear-mid"] || [fixture isEqual:@"clear-before-response"])CHECK(fixtureCache.generation>generation && [reply hasSuffix:@"HELLOWORLD"] && !proxy.lastError,"clear before headers or during playback prevents stale writer repopulation without breaking relay");
        else CHECK(proxy.lastError!=nil,"incomplete transfer records diagnostic proxy error");
        Finish(proxy);
    }
    [fixtureCache clear];Mode(@"slow");proxy=CacheProxy();int fd=Connect(proxy);CHECK(Send(fd,Request(proxy,@"GET",nil)),"cancellable cache tee request starts");
    NSMutableData *received=[NSMutableData data];char buffer[1024];
    while(YES){ssize_t n=recv(fd,buffer,sizeof(buffer),0);if(n<=0)break;[received appendBytes:buffer length:n];NSString *part=[[[NSString alloc] initWithData:received encoding:NSASCIIStringEncoding] autorelease];if(Contains(part,@"HELLO"))break;}
    [proxy stop];Read(fd);close(fd);usleep(150000);CHECK(![fixtureCache fileURLForKey:key],"cancelled half-written audio never promotes");Finish(proxy);
    for(NSString *fixture in [NSArray arrayWithObjects:@"transport-error",@"unknown-error",nil]) {
        [fixtureCache clear];Mode(fixture);proxy=CacheProxy();NSString *reply=Exchange(proxy,Request(proxy,@"GET",nil));NSError *error=proxy.lastError,*cause=[error.userInfo objectForKey:NSUnderlyingErrorKey];
        CHECK(Contains(reply,@"502") && error && cause.code==308,"upstream failure produces502 and retains underlying status code");
        CHECK([cause.domain isEqual:[fixture isEqual:@"unknown-error"]?@"LocalMusic.StreamCause":@"LocalMusic.Transport"],"upstream error domain is allowlisted or replaced with safe category");
        CHECK([[error.userInfo description] rangeOfString:@"PRIVATE"].location==NSNotFound && !cause.userInfo.count,"proxy error strips original URL body auth headers and arbitrary domain");
        CHECK(![fixtureCache fileURLForKey:key],"transport failure cannot create cached audio");Finish(proxy);
    }
}
int main(void) {
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init]; signal(SIGPIPE, SIG_IGN); signal(SIGSEGV, CrashTrace);
    lock = [[NSObject alloc] init]; requests = [[NSMutableArray alloc] init];
    char template[]="/tmp/localmusic-proxy-cache-XXXXXX";char *temporary=mkdtemp(template);CHECK(temporary!=NULL,"isolated proxy cache directory created");
    NSString *cacheDirectory=[NSString stringWithUTF8String:temporary];fixtureCache=[[LMDiskCache alloc] initWithDirectory:cacheDirectory byteLimit:1024*1024];CHECK(fixtureCache!=nil,"real test disk cache initializes without host-home access");
    TestDiskCacheTeeAndErrors(); TestProgressive(); TestRangesAndHead(); TestLocalRejections(); TestFragmentedRequestAndOrigins(); TestConcurrencyAndStop(); TestSignedURLRefresh();
    printf("Proxy integration: %d checks, %d failures\n", checks, failures);
    usleep(100000); [fixtureCache clear]; [fixtureCache release]; fixtureCache=nil; [[NSFileManager defaultManager] removeItemAtPath:cacheDirectory error:NULL]; [requests release]; [lock release]; [pool drain];
    return failures ? 1 : 0;
}
