#import "LMStreamProxy.h"
#import "LMHTTPTransport.h"
#import "LMAPIClient.h"
#import "LMHTTPRules.h"
#import "LMDiskCache.h"
#import "LMCredentials.h"
#import <dispatch/dispatch.h>
#import <Security/Security.h>
#include <sys/socket.h>
#include <sys/select.h>
#include <sys/time.h>
#include <netinet/in.h>
#include <arpa/inet.h>
#include <unistd.h>
#include <fcntl.h>
#include <errno.h>
#include <limits.h>
#include <string.h>

static NSError *LMProxyError(void) {
    return [NSError errorWithDomain:@"LocalMusic.Stream" code:1 userInfo:
        [NSDictionary dictionaryWithObject:@"Could not prepare local playback." forKey:NSLocalizedDescriptionKey]];
}

static BOOL LMProxySend(int fd, NSData *data) {
    const unsigned char *bytes = [data bytes];
    NSUInteger sent = 0;
    while (sent < [data length]) {
        int flags = 0;
#ifdef MSG_NOSIGNAL
        flags = MSG_NOSIGNAL;
#endif
        ssize_t count = send(fd, bytes + sent, [data length] - sent, flags);
        if (count < 0 && errno == EINTR) continue;
        if (count <= 0) return NO;
        sent += (NSUInteger)count;
    }
    return YES;
}

static BOOL LMProxySendText(int fd, NSString *text) {
    return LMProxySend(fd, [text dataUsingEncoding:NSASCIIStringEncoding]);
}

static void LMProxyReject(int fd, NSInteger status) {
    LMProxySendText(fd, [NSString stringWithFormat:
        @"HTTP/1.1 %ld Error\r\nConnection: close\r\nContent-Length: 0\r\nCache-Control: no-store\r\n\r\n", (long)status]);
}

static BOOL LMProxyNumber(NSString *text, unsigned long long *number) {
    return LMParseUnsigned([text UTF8String], number);
}

static BOOL LMProxyRange(NSString *value) {
    return LMValidByteRange([value UTF8String]);
}

static NSString *LMProxyField(NSHTTPURLResponse *response, NSString *name) {
    NSDictionary *fields = [response allHeaderFields];
    for (id key in fields) if ([key isKindOfClass:[NSString class]] && [key caseInsensitiveCompare:name] == NSOrderedSame) {
        id value = [fields objectForKey:key];
        return [value isKindOfClass:[NSString class]] ? value : nil;
    }
    return nil;
}

/* Validate Content-Range independently rather than copying server text into
 * the local response. Includes the unsatisfied-range form used by HTTP 416. */
static BOOL LMProxyContentRange(NSString *value, BOOL unsatisfied, unsigned long long *length) {
    return LMParseContentRange([value UTF8String], unsatisfied, length);
}

@interface LMStreamProxy ()
- (void)acceptLoop;
- (void)serveClient:(int)fd;
- (void)serveClientNumber:(NSNumber *)client;
- (BOOL)isStopped;
- (NSURL *)remoteURLForNewRequest;
- (void)completeRefresh:(NSURL *)url error:(NSError *)error generation:(NSUInteger)generation;
- (void)recordFailure:(NSInteger)code message:(NSString *)message cause:(NSError *)cause;
@end

@implementation LMStreamProxy
@synthesize localURL = _localURL;
- (NSError *)lastError { @synchronized(self) { return [[_lastError retain] autorelease]; } }
- (void)recordFailure:(NSInteger)code message:(NSString *)message cause:(NSError *)cause {
    NSMutableDictionary *info = [NSMutableDictionary dictionaryWithObject:message forKey:NSLocalizedDescriptionKey];
    if (cause) {
        NSSet *domains = [NSSet setWithObjects:@"LocalMusic.Transport", @"LocalMusic.API", NSURLErrorDomain, NSOSStatusErrorDomain, nil];
        NSString *domain = [domains containsObject:cause.domain] ? cause.domain : @"LocalMusic.StreamCause";
        [info setObject:[NSError errorWithDomain:domain code:cause.code userInfo:nil] forKey:NSUnderlyingErrorKey];
    }
    NSError *failure = [NSError errorWithDomain:@"LocalMusic.Stream" code:code userInfo:info];
    @synchronized(self) { [_lastError release]; _lastError = [failure retain]; }
}

- (id)initWithURL:(NSURL *)remote error:(NSError **)error {
    if (!(self = [super init])) return nil;
    _listener = -1;
    _refreshCondition = [[NSCondition alloc] init];
    if (![LMAPIClient isAllowedMediaURL:remote]) {
        if (error) *error = LMProxyError(); [self release]; return nil;
    }
    unsigned char random[24];
    if (SecRandomCopyBytes(kSecRandomDefault, sizeof(random), random) != errSecSuccess) {
        if (error) *error = LMProxyError(); [self release]; return nil;
    }
    NSMutableString *token = [NSMutableString string];
    for (NSUInteger i = 0; i < sizeof(random); ++i) [token appendFormat:@"%02x", random[i]];
    _capabilityPath = [[NSString stringWithFormat:@"/stream/%@.mp3", token] copy];
    _remoteURL = [remote copy];
    _remoteURLDate = [[NSDate date] retain];
    _clients = [[NSMutableSet alloc] init];
    _listener = socket(AF_INET, SOCK_STREAM, 0);
    struct sockaddr_in address;
    memset(&address, 0, sizeof(address));
#ifdef __APPLE__
    address.sin_len = sizeof(address);
#endif
    address.sin_family = AF_INET;
    address.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    address.sin_port = 0;
    int flags = _listener < 0 ? -1 : fcntl(_listener, F_GETFL, 0);
    if (_listener < 0 || _listener >= FD_SETSIZE || flags < 0 || fcntl(_listener, F_SETFL, flags | O_NONBLOCK) < 0 ||
        bind(_listener, (struct sockaddr *)&address, sizeof(address)) || listen(_listener, 4)) {
        if (_listener >= 0) close(_listener); _listener = -1;
        if (error) *error = LMProxyError(); [self release]; return nil;
    }
    socklen_t size = sizeof(address);
    if (getsockname(_listener, (struct sockaddr *)&address, &size)) {
        close(_listener); _listener = -1;
        if (error) *error = LMProxyError(); [self release]; return nil;
    }
    _localURL = [[NSURL URLWithString:[NSString stringWithFormat:@"http://127.0.0.1:%u%@", ntohs(address.sin_port), _capabilityPath]] retain];
    _workers = [[NSOperationQueue alloc] init]; [_workers setMaxConcurrentOperationCount:4];
    _acceptQueue = [[NSOperationQueue alloc] init]; [_acceptQueue setMaxConcurrentOperationCount:1];
    NSInvocationOperation *accept = [[[NSInvocationOperation alloc] initWithTarget:self selector:@selector(acceptLoop) object:nil] autorelease];
    [_acceptQueue addOperation:accept];
    return self;
}

- (id)initWithTrackID:(NSString *)trackID initialURL:(NSURL *)remote error:(NSError **)error {
    _listener = -1;
    if (![trackID isKindOfClass:[NSString class]] || ![trackID length]) {
        if (error) *error = LMProxyError(); [self release]; return nil;
    }
    if ((self = [self initWithURL:remote error:error])) _trackID = [trackID copy];
    return self;
}

/* A new AVPlayer Range request may arrive after the signed upstream URL has
 * expired. Coalesce refreshes on workers, never block the main run loop, and
 * keep an already active transfer on its original immutable NSURL snapshot. */
- (NSURL *)remoteURLForNewRequest {
    if ([NSThread isMainThread]) return nil;
    [_refreshCondition lock];
    if ([self isStopped]) { [_refreshCondition unlock]; return nil; }
    BOOL stale = _trackID && (!_remoteURLDate || -[_remoteURLDate timeIntervalSinceNow] >= 45.0);
    if (!stale) {
        NSURL *snapshot = [[_remoteURL retain] autorelease];
        [_refreshCondition unlock]; return snapshot;
    }
    BOOL start = !_refreshing;
    NSUInteger generation = _refreshGeneration;
    if (start) {
        _refreshing = YES; generation = ++_refreshGeneration;
        [_refreshError release]; _refreshError = nil;
    }
    [_refreshCondition unlock];
    if (start) {
        NSString *track = [[_trackID copy] autorelease];
        dispatch_async(dispatch_get_main_queue(), ^{
            [_refreshCondition lock];
            BOOL active = _refreshing && _refreshGeneration == generation && ![self isStopped];
            [_refreshCondition unlock];
            if (!active) return;
            LMAPIRequest *request = [[[LMAPIClient sharedClient] streamURLForTrackID:track completion:^(id result, NSError *error) {
                NSURL *url = [result isKindOfClass:[NSURL class]] ? result : nil;
                [self completeRefresh:url error:error generation:generation];
            }] retain];
            /* A fixture can complete synchronously, or stop/timeout can run
             * before the API method returns. Never attach its stale handle. */
            [_refreshCondition lock];
            active = _refreshing && _refreshGeneration == generation && ![self isStopped];
            if (active) { _refreshRequest = request; request = nil; }
            [_refreshCondition unlock];
            [request cancel]; [request release];
        });
    }
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:30.0];
    LMAPIRequest *timedOutRequest = nil;
    [_refreshCondition lock];
    while (_refreshing && _refreshGeneration == generation && ![self isStopped]) {
        if (![_refreshCondition waitUntilDate:deadline]) {
            /* Ignore a late completion after timeout or stop. */
            if (_refreshing && _refreshGeneration == generation) {
                _refreshing = NO; ++_refreshGeneration;
                timedOutRequest = _refreshRequest; _refreshRequest = nil;
                [_refreshError release]; _refreshError = [LMProxyError() retain];
                [_refreshCondition broadcast];
            }
            break;
        }
    }
    BOOL fresh = _remoteURLDate && -[_remoteURLDate timeIntervalSinceNow] < 45.0;
    NSURL *snapshot = (![self isStopped] && !_refreshError && !_refreshing && fresh) ? [[_remoteURL retain] autorelease] : nil;
    [_refreshCondition unlock];
    [timedOutRequest cancel]; [timedOutRequest release];
    return snapshot;
}

- (void)completeRefresh:(NSURL *)url error:(NSError *)error generation:(NSUInteger)generation {
    LMAPIRequest *completedRequest = nil;
    [_refreshCondition lock];
    if (_refreshing && _refreshGeneration == generation) {
        completedRequest = _refreshRequest; _refreshRequest = nil;
        if (![self isStopped] && !error && [LMAPIClient isAllowedMediaURL:url]) {
            [_remoteURL release]; _remoteURL = [url copy];
            [_remoteURLDate release]; _remoteURLDate = [[NSDate date] retain];
        } else {
            [_refreshError release]; _refreshError = [(error ?: LMProxyError()) retain];
        }
        _refreshing = NO; [_refreshCondition broadcast];
    }
    [_refreshCondition unlock];
    [completedRequest release];
}

- (BOOL)isStopped { @synchronized(self) { return _stopped; } }

- (void)stop {
    @synchronized(self) {
        if (_stopped) return;
        _stopped = YES;
        /* Owners close descriptors. shutdown wakes blocked reads/writes without
         * allowing a stale worker to close a subsequently reused descriptor. */
        if (_listener >= 0) shutdown(_listener, SHUT_RDWR);
        for (NSNumber *client in _clients) shutdown([client intValue], SHUT_RDWR);
    }
    [_refreshCondition lock];
    LMAPIRequest *request = _refreshRequest; _refreshRequest = nil;
    _refreshing = NO; ++_refreshGeneration;
    [_refreshCondition broadcast]; [_refreshCondition unlock];
    /* Cancellation can synchronously release a callback retaining this proxy. */
    [request cancel]; [request release];
}

- (void)acceptLoop {
    NSAutoreleasePool *listenerPool = [[NSAutoreleasePool alloc] init];
    int listener;
    @synchronized(self) { listener = _listener; }
    while (![self isStopped]) {
        fd_set readable; FD_ZERO(&readable); FD_SET(listener, &readable);
        struct timeval timeout = {1, 0};
        int ready = select(listener + 1, &readable, NULL, NULL, &timeout);
        if (ready < 0 && errno == EINTR) continue;
        if (ready < 0) break;
        if (!ready) continue;
        struct sockaddr_in peer; socklen_t size = sizeof(peer);
        int fd = accept(listener, (struct sockaddr *)&peer, &size);
        if (fd < 0) { if (errno == EWOULDBLOCK || errno == EAGAIN || errno == EINTR) continue; break; }
        NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
        int flags = fcntl(fd, F_GETFL, 0);
        struct timeval wait = {30, 0};
        BOOL configured = flags >= 0 && fcntl(fd, F_SETFL, flags & ~O_NONBLOCK) == 0 &&
            setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &wait, sizeof(wait)) == 0 &&
            setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &wait, sizeof(wait)) == 0;
#ifdef SO_NOSIGPIPE
        int noSignal = 1;
        configured = configured && setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, sizeof(noSignal)) == 0;
#endif
        BOOL accepted = NO;
        @synchronized(self) {
            if (configured && !_stopped && [_clients count] < 4 &&
                peer.sin_family == AF_INET && peer.sin_addr.s_addr == htonl(INADDR_LOOPBACK)) {
                [_clients addObject:[NSNumber numberWithInt:fd]]; accepted = YES;
            }
        }
        if (!accepted) { if (configured) LMProxyReject(fd, 503); close(fd); [pool drain]; continue; }
        NSInvocationOperation *worker = [[[NSInvocationOperation alloc] initWithTarget:self selector:@selector(serveClientNumber:) object:[NSNumber numberWithInt:fd]] autorelease];
        [_workers addOperation:worker];
        [pool drain];
    }
    @synchronized(self) { close(listener); if (_listener == listener) _listener = -1; }
    [listenerPool drain];
}

- (void)serveClientNumber:(NSNumber *)client {
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    int fd = [client intValue];
    @try { [self serveClient:fd]; }
    @finally {
        @synchronized(self) { [_clients removeObject:client]; close(fd); }
        [pool drain];
    }
}

- (void)serveClient:(int)fd {
    NSMutableData *bytes = [NSMutableData data];
    NSUInteger end = 0;
    while (!end && ![self isStopped]) {
        unsigned char block[1024];
        ssize_t count = recv(fd, block, sizeof(block), 0);
        if (count < 0 && errno == EINTR) continue;
        if (count <= 0) return;
        [bytes appendBytes:block length:(NSUInteger)count];
        if ([bytes length] > 16384) { LMProxyReject(fd, 431); return; }
        const unsigned char *raw = [bytes bytes];
        for (NSUInteger i = 3; i < [bytes length]; ++i) {
            if (raw[i-3] == '\r' && raw[i-2] == '\n' && raw[i-1] == '\r' && raw[i] == '\n') { end = i + 1; break; }
        }
    }
    if ([self isStopped]) return;
    if (end != [bytes length]) { LMProxyReject(fd, 400); return; }
    const unsigned char *rawHeader = [bytes bytes];
    for (NSUInteger i = 0; i < [bytes length]; ++i) {
        unsigned char c = rawHeader[i];
        if ((c < 32 && c != '\r' && c != '\n' && c != '\t') || c == 127) { LMProxyReject(fd, 400); return; }
    }
    NSString *text = [[[NSString alloc] initWithData:bytes encoding:NSASCIIStringEncoding] autorelease];
    if (!text) { LMProxyReject(fd, 400); return; }
    NSArray *lines = [text componentsSeparatedByString:@"\r\n"];
    int head = 0;
    if (!LMParseRequestLine([[lines objectAtIndex:0] UTF8String], [_capabilityPath UTF8String], &head)) {
        LMProxyReject(fd, 400); return;
    }
    NSString *range = nil;
    BOOL hasHost = NO, hasLength = NO;
    if ([lines count] > 104) { LMProxyReject(fd, 431); return; }
    NSCharacterSet *headerNameCharacters = [NSCharacterSet characterSetWithCharactersInString:@"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789!#$%&'*+-.^_`|~"];
    for (NSUInteger i = 1; i + 2 < [lines count]; ++i) {
        NSString *line = [lines objectAtIndex:i];
        NSRange colon = [line rangeOfString:@":"];
        if (!colon.location || colon.location == NSNotFound) { LMProxyReject(fd, 400); return; }
        NSString *name = [line substringToIndex:colon.location];
        if ([name rangeOfCharacterFromSet:[headerNameCharacters invertedSet]].location != NSNotFound) { LMProxyReject(fd, 400); return; }
        NSString *value = [[line substringFromIndex:colon.location + 1] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        for (NSUInteger j = 0; j < [value length]; ++j) {
            unichar c = [value characterAtIndex:j];
            if (c < 32 || c == 127) { LMProxyReject(fd, 400); return; }
        }
        name = [name lowercaseString];
        if ([name isEqualToString:@"range"]) {
            if (range || !LMProxyRange(value)) { LMProxyReject(fd, 400); return; }
            range = value;
        } else if ([name isEqualToString:@"host"]) {
            if (hasHost || ![value isEqualToString:[NSString stringWithFormat:@"127.0.0.1:%@", [_localURL port]]]) { LMProxyReject(fd, 400); return; }
            hasHost = YES;
        } else if ([name isEqualToString:@"transfer-encoding"]) { LMProxyReject(fd, 400); return; }
        else if ([name isEqualToString:@"content-length"]) {
            if (hasLength || ![value isEqualToString:@"0"]) { LMProxyReject(fd, 400); return; }
            hasLength = YES;
        }
    }
    if ([[lines objectAtIndex:0] hasSuffix:@"HTTP/1.1"] && !hasHost) { LMProxyReject(fd, 400); return; }
    LMDiskCache *cache = [LMDiskCache sharedCache];
    NSUInteger cacheGeneration = cache.generation;
    NSURL *remote = [self remoteURLForNewRequest];
    if (!remote) {
        if (![self isStopped]) {
            [_refreshCondition lock]; NSError *cause = [[_refreshError retain] autorelease]; [_refreshCondition unlock];
            [self recordFailure:7 message:@"Could not refresh the audio link." cause:cause]; LMProxyReject(fd, 502);
        }
        return;
    }
    NSMutableURLRequest *upstream = [NSMutableURLRequest requestWithURL:remote];
    [upstream setHTTPMethod:@"GET"];
    [LMHTTPTransport allowMediaRedirectsForRequest:upstream];
    [upstream setValue:@"audio/mpeg,audio/*;q=0.9" forHTTPHeaderField:@"Accept"];
    if (range) [upstream setValue:range forHTTPHeaderField:@"Range"];
    __block BOOL sentHeaders = NO;
    __block BOOL rejected = NO;
    __block BOOL hasExpected = NO;
    __block unsigned long long expected = 0, received = 0;
    __block LMDiskCacheWriter *writer = nil;
    NSString *account = [[LMCredentials token] copy];
    NSString *numericID = [[_trackID componentsSeparatedByString:@":"] objectAtIndex:0];
    NSString *audioKey = account.length ? [LMDiskCache keyForKind:@"audio" identifier:numericID accountToken:account] : nil;
    NSError *error = nil;
    BOOL success = [LMHTTPTransport streamRequest:upstream response:^BOOL(NSHTTPURLResponse *response) {
        if ([self isStopped]) return NO;
        NSInteger status = response.statusCode;
        NSString *contentRange = LMProxyField(response, @"Content-Range");
        if (status == 416) {
            unsigned long long unused = 0;
            if (!LMProxyContentRange(contentRange, YES, &unused)) { rejected = YES; return NO; }
            sentHeaders = YES;
            LMProxySendText(fd, [NSString stringWithFormat:@"HTTP/1.1 416 Range Not Satisfiable\r\nContent-Range: %@\r\nContent-Length: 0\r\nConnection: close\r\n\r\n", contentRange]);
            return NO;
        }
        NSString *contentType = LMProxyField(response, @"Content-Type");
        NSString *mime = [[[[contentType componentsSeparatedByString:@";"] objectAtIndex:0]
            stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]] lowercaseString];
        if ((status != 200 && status != 206) || !([mime hasPrefix:@"audio/"] || [mime isEqualToString:@"application/octet-stream"])) {
            [self recordFailure:status != 200 && status != 206 ? status : 4 message:status != 200 && status != 206 ? @"The audio server rejected playback." : @"The audio server returned an unsupported content type." cause:nil];
            rejected = YES; return NO;
        }
        NSString *length = LMProxyField(response, @"Content-Length");
        if (length) {
            if (!LMProxyNumber(length, &expected)) { rejected = YES; return NO; }
            hasExpected = YES;
        }
        if (status == 206) {
            unsigned long long span = 0;
            if (!range || !LMProxyContentRange(contentRange, NO, &span) || (hasExpected && expected != span)) { rejected = YES; return NO; }
            expected = span; hasExpected = YES;
        } else if (contentRange) { rejected = YES; return NO; }
        /* MIMEType comes from Foundation but still reject control characters. */
        if ([mime rangeOfCharacterFromSet:[NSCharacterSet controlCharacterSet]].location != NSNotFound) { rejected = YES; return NO; }
        NSMutableString *headers = [NSMutableString stringWithFormat:@"HTTP/1.1 %ld %@\r\nContent-Type: %@\r\nConnection: close\r\nCache-Control: no-store\r\n", (long)status, status == 206 ? @"Partial Content" : @"OK", mime];
        if (hasExpected) [headers appendFormat:@"Content-Length: %llu\r\n", expected];
        if (status == 206) [headers appendFormat:@"Content-Range: %@\r\n", contentRange];
        NSString *acceptRanges = [[LMProxyField(response, @"Accept-Ranges") lowercaseString] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        if ([acceptRanges isEqualToString:@"bytes"] || [acceptRanges isEqualToString:@"none"]) [headers appendFormat:@"Accept-Ranges: %@\r\n", acceptRanges];
        /* Cache only an entire representation, never an AVPlayer probe or
         * seek fragment. A 206 is complete only for bytes 0-(total-1)/total. */
        BOOL entire = status == 200;
        if (status == 206 && hasExpected && expected) {
            NSString *full = [NSString stringWithFormat:@"bytes 0-%llu/%llu", expected - 1, expected];
            entire = [contentRange isEqualToString:full];
        }
        if (!head && entire && audioKey) @synchronized(cache) {
            if (cacheGeneration == cache.generation && ![cache fileURLForKey:audioKey])
                writer = [[cache writerForKey:audioKey] retain];
        }
        [headers appendString:@"\r\n"];
        sentHeaders = YES;
        return LMProxySendText(fd, headers) && !head;
    } data:^BOOL(NSData *chunk) {
        if ([self isStopped] || head || !sentHeaders || rejected || (hasExpected && [chunk length] > expected - received)) return NO;
        received += [chunk length];
        if (writer && (![account isEqual:[LMCredentials token]] || ![writer appendData:chunk])) { [writer cancel]; [writer release]; writer = nil; }
        return LMProxySend(fd, chunk);
    } cancelled:^BOOL { return [self isStopped]; } error:&error];
    BOOL complete = success && !rejected && ![self isStopped] && (!hasExpected || received == expected);
    if (writer) {
        if (complete && [account isEqual:[LMCredentials token]]) [writer finish]; else [writer cancel];
        [writer release];
    }
    [account release];
    if (complete) @synchronized(self) { [_lastError release]; _lastError = nil; }
    if (!complete && (!head || !sentHeaders || rejected) && ![self isStopped] && ![self lastError]) {
        if (rejected) [self recordFailure:5 message:@"The audio response has invalid range or length headers." cause:nil];
        else [self recordFailure:2 message:@"The audio connection failed or the stream was incomplete." cause:error];
    }
    if (!sentHeaders && ![self isStopped]) LMProxyReject(fd, 502);
}

- (void)dealloc {
    [self stop];
    [_acceptQueue release]; [_workers release]; [_clients release];
    [_remoteURL release]; [_localURL release]; [_capabilityPath release];
    [_trackID release]; [_remoteURLDate release]; [_refreshCondition release]; [_refreshError release];
    [_lastError release];
    [super dealloc];
}
@end
