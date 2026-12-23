#import "LMHTTPTransport.h"
#import "LMAPIClient.h"
#import "LMTransportRules.h"
#import <dispatch/dispatch.h>
#include <mbedtls/ssl.h>
#include <mbedtls/entropy.h>
#include <mbedtls/ctr_drbg.h>
#include <mbedtls/x509_crt.h>
#include <mbedtls/net_sockets.h>
#include <sys/socket.h>
#include <sys/select.h>
#include <sys/time.h>
#include <netdb.h>
#include <unistd.h>
#include <fcntl.h>
#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <limits.h>
#include <Block.h>

#include <pthread.h>
#include <psa/crypto.h>
#if !defined(MBEDTLS_THREADING_C) || !defined(MBEDTLS_THREADING_PTHREAD)
#error "The transport requires the shared pthread-enabled mbedTLS configuration."
#endif

/* TLS1.3 uses process-global PSA state even with separate SSL contexts.
 * Initialize once before any handshake, and keep that state for app lifetime.
 * Library pthread support must ALSO protect shared PSA operations after init. */
static pthread_once_t LMPSAOnce = PTHREAD_ONCE_INIT;
static psa_status_t LMPSAStatus = PSA_ERROR_BAD_STATE;
static void LMInitializePSA(void) { LMPSAStatus = psa_crypto_init(); }

/* Public client profile needed only by the signed lyrics metadata protocol.
 * The CDN and unrelated API paths must never receive this client header. */
static BOOL LMLyricsMetadataPathAllowed(NSString *host,NSString *method,NSString *target) {
    if (![host isEqual:@"api.music.yandex.net"] || ![method isEqual:@"GET"]) return NO;
    NSRange query=[target rangeOfString:@"?"];NSString *path=query.location==NSNotFound?target:[target substringToIndex:query.location];
    if (![path hasPrefix:@"/tracks/"] || ![path hasSuffix:@"/lyrics"] || path.length<=15) return NO;
    NSString *identifier=[path substringWithRange:NSMakeRange(8,path.length-15)];
    if (!identifier.length || identifier.length>19 || [identifier characterAtIndex:0]=='0') return NO;
    unsigned long long number=0;
    for(NSUInteger i=0;i<identifier.length;i++){unichar c=[identifier characterAtIndex:i];if(c<'0'||c>'9'||number>(0x7fffffffffffffffULL-(c-'0'))/10)return NO;number=number*10+c-'0';}
    return number>0;
}

static BOOL LMLyricsClientHeaderAllowed(NSString *host,NSString *method,NSString *target,NSString *value) {
    return [value isEqual:@"YandexMusicAndroid/24023621"] && LMLyricsMetadataPathAllowed(host,method,target);
}

static NSError *LMHTTPError(NSInteger code, NSString *text) {
    return [NSError errorWithDomain:@"LocalMusic.Transport" code:code userInfo:
        [NSDictionary dictionaryWithObject:text forKey:NSLocalizedDescriptionKey]];
}
static NSError *LMMediaRedirectError(NSInteger code, NSString *reason, NSURL *destination) {
    NSMutableDictionary *info = [NSMutableDictionary dictionaryWithObjectsAndKeys:
        @"A media redirect was rejected.", NSLocalizedDescriptionKey, reason, @"redirectReason", nil];
    NSString *host = [[destination host] lowercaseString];
    NSCharacterSet *invalid = [[NSCharacterSet characterSetWithCharactersInString:@"abcdefghijklmnopqrstuvwxyz0123456789.-"] invertedSet];
    if (host.length && host.length <= 253 && [host rangeOfCharacterFromSet:invalid].location == NSNotFound)
        [info setObject:host forKey:@"host"];
    return [NSError errorWithDomain:@"LocalMusic.Transport" code:code userInfo:info];
}
static BOOL LMMediaRedirectURLAllowedForRole(NSURL *url, BOOL source) {
    NSString *host = [[url host] lowercaseString];
    BOOL apiHost = LMTransportAPIHostAllowed([host UTF8String]);
    /* A direct signed MP3 address can start on the API host. Only this
     * credential-free audio route may hand off to a CDN; normal API paths
     * and all redirect destinations on the API host remain excluded. */
    BOOL signedAudioOrigin = source && [[url path] hasPrefix:@"/get-mp3/"] && [[url path] length] > 9;
    return [[[url scheme] lowercaseString] isEqualToString:@"https"] &&
        ![url user] && ![url password] && ![url fragment] &&
        (![url port] || [[url port] integerValue] == 443) &&
        (!apiHost || signedAudioOrigin) &&
        LMTransportMediaHostAllowed([host UTF8String]) &&
        [[url absoluteString] length] <= 16384;
}
static BOOL LMMediaRedirectURLAllowed(NSURL *url) { return LMMediaRedirectURLAllowedForRole(url, NO); }
static BOOL LMMediaRedirectSourceURLAllowed(NSURL *url) { return LMMediaRedirectURLAllowedForRole(url, YES); }
static double LMNow(void) { struct timeval t; gettimeofday(&t, NULL); return t.tv_sec + t.tv_usec / 1000000.0; }

/* Connect nonblocking so a dead peer cannot hang a worker indefinitely. */
static int LMConnect(const char *host, NSOperation *operation) {
    struct addrinfo hints, *addresses = NULL;
    memset(&hints, 0, sizeof(hints)); hints.ai_socktype = SOCK_STREAM; hints.ai_family = AF_UNSPEC;
    if (getaddrinfo(host, "443", &hints, &addresses)) return -1;
    int connected = -1; unsigned attempts = 0;
    for (struct addrinfo *address = addresses; address && attempts++ < 4 && ![operation isCancelled]; address = address->ai_next) {
        int fd = socket(address->ai_family, SOCK_STREAM, address->ai_protocol);
        if (fd < 0) continue;
        if (fd >= FD_SETSIZE) { close(fd); continue; }
        int flags = fcntl(fd, F_GETFL, 0);
        if (flags < 0 || fcntl(fd, F_SETFL, flags | O_NONBLOCK) < 0) { close(fd); continue; }
        int status = connect(fd, address->ai_addr, (socklen_t)address->ai_addrlen);
        if (status < 0 && errno == EINPROGRESS) {
            double deadline = LMNow() + 15;
            while (LMNow() < deadline && ![operation isCancelled]) {
                fd_set writeSet; FD_ZERO(&writeSet); FD_SET(fd, &writeSet);
                struct timeval wait = {1, 0};
                status = select(fd + 1, NULL, &writeSet, NULL, &wait);
                if (status < 0 && errno == EINTR) continue;
                if (status == 0) continue;
                if (status > 0) {
                    int error = 0; socklen_t length = sizeof(error);
                    status = getsockopt(fd, SOL_SOCKET, SO_ERROR, &error, &length) == 0 && error == 0 ? 0 : -1;
                }
                break;
            }
            if (LMNow() >= deadline || [operation isCancelled]) status = -1;
        }
        if (status == 0 && fcntl(fd, F_SETFL, flags) == 0) {
            struct timeval timeout = {15, 0};
            setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, sizeof(timeout));
            setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, sizeof(timeout));
#ifdef SO_NOSIGPIPE
            int enabled = 1; setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &enabled, sizeof(enabled));
#endif
            connected = fd; break;
        }
        close(fd);
    }
    freeaddrinfo(addresses); return connected;
}

@interface LMHTTPReader : NSObject {
    mbedtls_ssl_context *_ssl;
    NSOperation *_operation;
    NSMutableData *_buffer;
    BOOL _eof;
    double _deadline;
}
- (id)initWithSSL:(mbedtls_ssl_context *)ssl operation:(NSOperation *)operation;
- (BOOL)fill:(NSError **)error;
- (NSData *)line:(NSError **)error;
- (NSData *)newChunkUpTo:(NSUInteger)maximum error:(NSError **)error;
@end
@implementation LMHTTPReader
- (id)initWithSSL:(mbedtls_ssl_context *)ssl operation:(NSOperation *)operation {
    if ((self = [super init])) { _ssl = ssl; _operation = operation; _buffer = [[NSMutableData alloc] init]; _deadline = LMNow() + 600; }
    return self;
}
- (BOOL)fill:(NSError **)error {
    if (_eof) return YES;
    if ([_operation isCancelled] || LMNow() > _deadline) {
        if (error) *error = LMHTTPError(NSURLErrorCancelled, @"The request was cancelled or the download timed out."); return NO;
    }
    unsigned char block[16384];
    int count;
    do {
        if ([_operation isCancelled] || LMNow() > _deadline) { if (error) *error = LMHTTPError(NSURLErrorCancelled, @"Request cancelled."); return NO; }
        count = mbedtls_ssl_read(_ssl, block, sizeof(block));
    } while (count == MBEDTLS_ERR_SSL_WANT_READ || count == MBEDTLS_ERR_SSL_WANT_WRITE);
    if (count == 0 || count == MBEDTLS_ERR_SSL_PEER_CLOSE_NOTIFY) { _eof = YES; return YES; }
    if (count < 0) { if (error) *error = LMHTTPError(count, @"Secure connection failed while reading the response."); return NO; }
    [_buffer appendBytes:block length:(NSUInteger)count]; return YES;
}
- (NSData *)line:(NSError **)error {
    while (YES) {
        const unsigned char *bytes = [_buffer bytes];
        for (NSUInteger i = 1; i < [_buffer length]; i++) if (bytes[i - 1] == '\r' && bytes[i] == '\n') {
            NSData *line = [_buffer subdataWithRange:NSMakeRange(0, i - 1)];
            [_buffer replaceBytesInRange:NSMakeRange(0, i + 1) withBytes:NULL length:0]; return line;
        }
        if ([_buffer length] > 32768 || _eof) { if (error) *error = LMHTTPError(20, @"Invalid HTTP header."); return nil; }
        if (![self fill:error]) return nil;
    }
}
- (NSData *)newChunkUpTo:(NSUInteger)maximum error:(NSError **)error {
    while (![_buffer length] && !_eof) if (![self fill:error]) return nil;
    NSUInteger count = MIN(maximum, [_buffer length]);
    /* Owned result: streaming callers release every chunk before the next read,
     * rather than retaining an entire track in the worker's autorelease pool. */
    NSData *data = [[NSData alloc] initWithBytes:[_buffer bytes] length:count];
    [_buffer replaceBytesInRange:NSMakeRange(0, count) withBytes:NULL length:0]; return data;
}
- (void)dealloc { [_buffer release]; [super dealloc]; }
@end

static NSString *LMLine(LMHTTPReader *reader, NSUInteger *total, NSError **error) {
    NSData *bytes = [reader line:error];
    if (!bytes) return nil;
    *total += [bytes length] + 2;
    if (*total > 65536) { if (error) *error = LMHTTPError(20, @"HTTP header is too large."); return nil; }
    NSString *line = [[[NSString alloc] initWithData:bytes encoding:NSISOLatin1StringEncoding] autorelease];
    return line;
}
static BOOL LMCount(NSString *text, unsigned radix, unsigned long long *result) {
    return LMTransportParseCount([text UTF8String], radix, result);
}

/* Chunk metadata uses a short-lived pool as a server may send many tiny chunks.
 * Preserve the error across its drain without retaining all header strings. */
static BOOL LMChunkSize(LMHTTPReader *reader, unsigned long long *size, NSError **error) {
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    NSError *localError = nil; NSUInteger bytes = 0;
    NSString *line = LMLine(reader, &bytes, &localError);
    NSString *text = line;
    if (line) {
        NSRange extension = [line rangeOfString:@";"];
        if (extension.location != NSNotFound) text = [line substringToIndex:extension.location];
    }
    BOOL valid = line && LMCount(text, 16, size);
    if (!valid && !localError) localError = LMHTTPError(20, @"Invalid HTTP chunk size.");
    [localError retain]; [pool drain];
    if (localError) { if (error) *error = [localError autorelease]; else [localError release]; }
    return valid;
}
static BOOL LMChunkEnd(LMHTTPReader *reader, BOOL trailers, NSError **error) {
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    NSError *localError = nil; NSUInteger bytes = 0;
    NSString *line = nil;
    do { line = LMLine(reader, &bytes, &localError); } while (trailers && line && [line length]);
    BOOL valid = line && ![line length];
    if (!valid && !localError) localError = LMHTTPError(20, @"Invalid HTTP chunk boundary.");
    [localError retain]; [pool drain];
    if (localError) { if (error) *error = [localError autorelease]; else [localError release]; }
    return valid;
}
static BOOL LMWrite(NSData *chunk, FILE *file, NSMutableData *memory, unsigned long long *total,
                    NSUInteger maximum, NSOperation *operation, BOOL (^streamData)(NSData *), NSError **error) {
    if ([operation isCancelled]) { if (error) *error = LMHTTPError(NSURLErrorCancelled, @"Download cancelled."); return NO; }
    if (!LMTransportAppendAllowed(*total, [chunk length], maximum)) { if (error) *error = LMHTTPError(21, @"The response exceeds the size limit."); return NO; }
    if (file && fwrite([chunk bytes], 1, [chunk length], file) != [chunk length]) { if (error) *error = LMHTTPError(22, @"Could not write the file. Check available storage."); return NO; }
    if (memory) [memory appendData:chunk];
    if (streamData && !streamData(chunk)) { if (error) *error = LMHTTPError(NSURLErrorCancelled, @"The stream was stopped by the receiver."); return NO; }
    *total += [chunk length]; return YES;
}

@interface LMHTTPOperation : NSOperation {
    NSURLRequest *_request;
    NSString *_outputPath;
    LMHTTPCompletion _completion;
    BOOL _delivered;
    int _activeSocket; /* Worker owns close; cancel only interrupts I/O. */
    BOOL (^_streamResponse)(NSHTTPURLResponse *);
    BOOL (^_streamData)(NSData *);
    BOOL (^_streamCancelled)(void);
    NSError *_streamError;
    BOOL _streamSuccess;
    BOOL _mediaRedirects;
    NSUInteger _redirectHops;
    NSMutableSet *_redirectVisited;
    NSURLRequest *_redirectRequest;
}
- (id)initWithRequest:(NSURLRequest *)request outputPath:(NSString *)path completion:(LMHTTPCompletion)completion;
- (void)performRequest;
- (void)performSingleRequest;
- (void)deliverData:(NSData *)data response:(NSHTTPURLResponse *)response error:(NSError *)error;
- (BOOL)streamResponse:(BOOL (^)(NSHTTPURLResponse *))response data:(BOOL (^)(NSData *))data cancelled:(BOOL (^)(void))cancelled error:(NSError **)error;
@end

@implementation LMHTTPOperation
- (id)initWithRequest:(NSURLRequest *)request outputPath:(NSString *)path completion:(LMHTTPCompletion)completion {
    if ((self = [super init])) {
        _activeSocket = -1; _request = [request copy]; _outputPath = [path copy]; _completion = completion ? Block_copy(completion) : NULL;
        id marker = [NSURLProtocol propertyForKey:@"LocalMusic.MediaRedirects" inRequest:request];
        _mediaRedirects = [marker isKindOfClass:[NSNumber class]] && [marker boolValue];
        _redirectVisited = [[NSMutableSet alloc] init];
    }
    return self;
}
- (void)main {
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    [self performRequest]; [pool drain];
}
- (BOOL)isCancelled { return [super isCancelled] || (_streamCancelled && _streamCancelled()); }
- (BOOL)streamResponse:(BOOL (^)(NSHTTPURLResponse *))response data:(BOOL (^)(NSData *))data cancelled:(BOOL (^)(void))cancelled error:(NSError **)error {
    _streamResponse = response ? Block_copy(response) : NULL;
    _streamData = data ? Block_copy(data) : NULL;
    _streamCancelled = cancelled ? Block_copy(cancelled) : NULL;
    [self performRequest];
    if (error && _streamError) *error = [[_streamError retain] autorelease];
    return _streamSuccess;
}
- (void)cancel {
    [super cancel];
    @synchronized(self) {
        if (_activeSocket >= 0) shutdown(_activeSocket, SHUT_RDWR);
    }
    if (![self isExecuting]) [self deliverData:nil response:nil error:LMHTTPError(NSURLErrorCancelled, @"Request cancelled.")];
}
- (void)deliverData:(NSData *)data response:(NSHTTPURLResponse *)response error:(NSError *)error {
    @synchronized(self) {
        if (_delivered) return;
        _delivered = YES;
        LMHTTPCompletion callback = _completion;
        dispatch_async(dispatch_get_main_queue(), ^{ if (callback) callback(data, response, error); });
    }
}
- (void)performRequest {
    /* Each hop finishes and frees its TLS/socket state before the next one.
     * The same operation and cancellation callback cover the whole chain. */
    for (;;) {
        if (_mediaRedirects && [_request.URL absoluteString]) [_redirectVisited addObject:[_request.URL absoluteString]];
        [self performSingleRequest];
        if (!_redirectRequest) break;
        NSURLRequest *next = _redirectRequest; _redirectRequest = nil;
        [_request release]; _request = next; ++_redirectHops;
    }
}
- (void)performSingleRequest {
    NSError *error = nil, *lyricsStatusError = nil; NSHTTPURLResponse *response = nil; NSData *result = nil;
    FILE *file = NULL; BOOL createdFile = NO;
    mbedtls_ssl_context ssl; mbedtls_ssl_config config; mbedtls_net_context net;
    mbedtls_entropy_context entropy; mbedtls_ctr_drbg_context random; mbedtls_x509_crt ca;
    mbedtls_ssl_init(&ssl); mbedtls_ssl_config_init(&config); mbedtls_net_init(&net);
    mbedtls_entropy_init(&entropy); mbedtls_ctr_drbg_init(&random); mbedtls_x509_crt_init(&ca);
    @try {
        NSURL *url = [_request URL]; NSString *host = [[url host] lowercaseString];
        BOOL apiHost = LMTransportAPIHostAllowed([host UTF8String]);
        NSData *formBody = [_request HTTPBody];
        if (_mediaRedirects && ([_request valueForHTTPHeaderField:@"Authorization"] ||
            formBody || [_request HTTPBodyStream])) {
            error = LMHTTPError(1, @"Media requests must not carry account authorization or a body."); return;
        }
        BOOL oauthPost = LMTransportOAuthRequestAllowed([host UTF8String], [[_request HTTPMethod] UTF8String],
            [[url path] UTF8String], [formBody length]) && ![url query] && ![url fragment] && !_outputPath && !_streamResponse && !_streamData;
        BOOL likePost = LMTransportLikeRequestAllowed([host UTF8String], [[_request HTTPMethod] UTF8String],
            [[url path] UTF8String], [formBody bytes], [formBody length]) && ![url query] && ![url fragment] && !_outputPath && !_streamResponse && !_streamData;
        BOOL formPost = oauthPost || likePost;
        if (![[[url scheme] lowercaseString] isEqualToString:@"https"] || [url user] || [url password] ||
            ([url port] && [[url port] integerValue] != 443) ||
            (!formPost && ((!apiHost && !LMTransportResourceHostAllowed([host UTF8String])) ||
            ![[_request HTTPMethod] isEqualToString:@"GET"]))) {
            error = LMHTTPError(1, @"An unsafe request address or method was rejected."); return;
        }
        if (oauthPost && (![[[_request valueForHTTPHeaderField:@"Content-Type"] lowercaseString] isEqualToString:@"application/x-www-form-urlencoded"] ||
            [_request HTTPBodyStream] || [_request valueForHTTPHeaderField:@"Authorization"] ||
            [_request valueForHTTPHeaderField:@"Cookie"] || [_request valueForHTTPHeaderField:@"Range"] || [_request valueForHTTPHeaderField:@"If-Range"])) {
            error = LMHTTPError(1, @"Unsupported authorization request parameters."); return;
        }
        if (likePost && (![[[_request valueForHTTPHeaderField:@"Content-Type"] lowercaseString] isEqualToString:@"application/x-www-form-urlencoded"] ||
            [_request HTTPBodyStream] || ![[_request valueForHTTPHeaderField:@"Authorization"] hasPrefix:@"OAuth "] ||
            [[_request valueForHTTPHeaderField:@"Authorization"] length] <= 6 ||
            [_request valueForHTTPHeaderField:@"Cookie"] || [_request valueForHTTPHeaderField:@"Range"] || [_request valueForHTTPHeaderField:@"If-Range"])) {
            error = LMHTTPError(1, @"Unsupported Like request parameters."); return;
        }
        if ([self isCancelled]) { error = LMHTTPError(NSURLErrorCancelled, @"Request cancelled."); return; }
        NSString *path = [url path];
        /* NSURL path is decoded: derive the escaped request-target from the
         * absolute URL so percent-encoded search text stays intact. */
        NSString *absolute = [url absoluteString];
        NSRange start = [absolute rangeOfString:@"/" options:0 range:NSMakeRange(8, [absolute length] - 8)];
        path = start.location == NSNotFound ? @"/" : [absolute substringFromIndex:start.location];
        NSRange fragment = [path rangeOfString:@"#"];
        if (fragment.location != NSNotFound) path = [path substringToIndex:fragment.location];
        if ([path rangeOfCharacterFromSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]].location != NSNotFound) {
            error = LMHTTPError(1, @"Invalid request path."); return;
        }
        if (oauthPost && !LMTransportOAuthRequestAllowed([host UTF8String], "POST", [path UTF8String], [formBody length])) {
            error = LMHTTPError(1, @"Invalid authorization path."); return;
        }
        if (likePost && !LMTransportLikeRequestAllowed([host UTF8String], "POST", [path UTF8String], [formBody bytes], [formBody length])) {
            error = LMHTTPError(1, @"Invalid Like request path."); return;
        }
        NSMutableString *headers = [NSMutableString stringWithFormat:@"%@ %@ HTTP/1.1\r\nHost: %@\r\nConnection: close\r\nAccept-Encoding: identity\r\nUser-Agent: LocalMusic/0.1\r\n", formPost ? @"POST" : @"GET", path, host];
        if (formPost) [headers appendFormat:@"Content-Type: application/x-www-form-urlencoded\r\nContent-Length: %lu\r\n", (unsigned long)[formBody length]];
        for (NSString *name in [_request allHTTPHeaderFields]) {
            NSString *lower = [name lowercaseString], *value = [[_request allHTTPHeaderFields] objectForKey:name];
            BOOL lyricsClient=[lower isEqualToString:@"x-yandex-music-client"] && LMLyricsClientHeaderAllowed(host,[_request HTTPMethod],path,value);
            if (!lyricsClient && ![lower isEqualToString:@"authorization"] && ![lower isEqualToString:@"accept"] && ![lower isEqualToString:@"range"] && ![lower isEqualToString:@"if-range"]) continue;
            if ([lower isEqualToString:@"authorization"] && !apiHost) { error = LMHTTPError(1, @"Sending a token to an audio server is not allowed."); return; }
            if ([value rangeOfCharacterFromSet:[NSCharacterSet newlineCharacterSet]].location != NSNotFound) { error = LMHTTPError(1, @"Invalid request header."); return; }
            [headers appendFormat:@"%@: %@\r\n", name, value];
        }
        [headers appendString:@"\r\n"];
        if (pthread_once(&LMPSAOnce, LMInitializePSA) != 0 || LMPSAStatus != PSA_SUCCESS) {
            error = LMHTTPError(2, @"Could not initialize shared TLS cryptography."); return;
        }
        NSString *caPath = [[NSBundle mainBundle] pathForResource:@"cacert" ofType:@"pem"];
        if (!caPath || mbedtls_x509_crt_parse_file(&ca, [caPath fileSystemRepresentation]) != 0) {
            error = LMHTTPError(2, @"Could not load trusted root certificates."); return;
        }
        const char *personal = "LocalMusic TLS client";
        int code = mbedtls_ctr_drbg_seed(&random, mbedtls_entropy_func, &entropy, (const unsigned char *)personal, strlen(personal));
        if (!code) code = mbedtls_ssl_config_defaults(&config, MBEDTLS_SSL_IS_CLIENT, MBEDTLS_SSL_TRANSPORT_STREAM, MBEDTLS_SSL_PRESET_DEFAULT);
        if (code) { error = LMHTTPError(code, @"Could not initialize TLS."); return; }
        mbedtls_ssl_conf_authmode(&config, MBEDTLS_SSL_VERIFY_REQUIRED);
        mbedtls_ssl_conf_ca_chain(&config, &ca, NULL);
        mbedtls_ssl_conf_rng(&config, mbedtls_ctr_drbg_random, &random);
        mbedtls_ssl_conf_read_timeout(&config, 15000);
        mbedtls_ssl_conf_min_tls_version(&config, MBEDTLS_SSL_VERSION_TLS1_2);
        code = mbedtls_ssl_setup(&ssl, &config);
        if (!code) code = mbedtls_ssl_set_hostname(&ssl, [host UTF8String]);
        if (code) { error = LMHTTPError(code, @"Could not configure TLS for the server."); return; }
        net.fd = LMConnect([host UTF8String], self);
        if (net.fd < 0) { error = LMHTTPError(3, @"Could not connect to the server. Check your network."); return; }
        @synchronized(self) {
            _activeSocket = net.fd;
            if ([self isCancelled]) shutdown(_activeSocket, SHUT_RDWR);
        }
        mbedtls_ssl_set_bio(&ssl, &net, mbedtls_net_send, mbedtls_net_recv, mbedtls_net_recv_timeout);
        double deadline = LMNow() + 45;
        do {
            code = mbedtls_ssl_handshake(&ssl);
            if ([self isCancelled] || LMNow() > deadline) { error = LMHTTPError(NSURLErrorCancelled, @"The connection was cancelled or timed out."); return; }
        } while (code == MBEDTLS_ERR_SSL_WANT_READ || code == MBEDTLS_ERR_SSL_WANT_WRITE);
        if (code || mbedtls_ssl_get_verify_result(&ssl)) { error = LMHTTPError(code ? code : 4, @"The server certificate or secure connection could not be verified."); return; }
        NSMutableData *requestBytes = [NSMutableData dataWithData:[headers dataUsingEncoding:NSUTF8StringEncoding]];
        if (formPost) [requestBytes appendData:formBody];
        NSUInteger offset = 0;
        while (offset < [requestBytes length]) {
            if ([self isCancelled] || LMNow() > deadline) { error = LMHTTPError(NSURLErrorCancelled, @"The request was cancelled or timed out."); return; }
            code = mbedtls_ssl_write(&ssl, (const unsigned char *)[requestBytes bytes] + offset, [requestBytes length] - offset);
            if (code == MBEDTLS_ERR_SSL_WANT_READ || code == MBEDTLS_ERR_SSL_WANT_WRITE) continue;
            if (code <= 0) { error = LMHTTPError(code, @"Could not send the request."); return; }
            offset += (NSUInteger)code;
        }
        LMHTTPReader *reader = [[[LMHTTPReader alloc] initWithSSL:&ssl operation:self] autorelease];
        NSUInteger headerBytes = 0;
        NSString *status = LMLine(reader, &headerBytes, &error);
        if (!status) return;
        if ([status rangeOfCharacterFromSet:[NSCharacterSet controlCharacterSet]].location != NSNotFound) { error = LMHTTPError(20, @"Invalid HTTP status line."); return; }
        NSArray *parts = [status componentsSeparatedByString:@" "];
        if ([parts count] < 2 || (![[parts objectAtIndex:0] isEqualToString:@"HTTP/1.1"] && ![[parts objectAtIndex:0] isEqualToString:@"HTTP/1.0"])) {
            error = LMHTTPError(20, @"Unsupported HTTP response."); return;
        }
        unsigned long long statusNumber;
        if (!LMCount([parts objectAtIndex:1], 10, &statusNumber) || statusNumber < 100 || statusNumber > 599) { error = LMHTTPError(20, @"Invalid HTTP status."); return; }
        NSMutableDictionary *fields = [NSMutableDictionary dictionary];
        while (YES) {
            NSString *line = LMLine(reader, &headerBytes, &error); if (!line) return;
            if (![line length]) break;
            NSRange colon = [line rangeOfString:@":"];
            if (!colon.location || colon.location == NSNotFound) { error = LMHTTPError(20, @"Invalid HTTP header."); return; }
            NSString *key = [[line substringToIndex:colon.location] lowercaseString];
            NSString *value = [[line substringFromIndex:colon.location + 1] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
            NSCharacterSet *badName = [[NSCharacterSet characterSetWithCharactersInString:@"abcdefghijklmnopqrstuvwxyz0123456789!#$%&'*+-.^_`|~"] invertedSet];
            NSMutableCharacterSet *badValue = [[[NSCharacterSet controlCharacterSet] mutableCopy] autorelease];
            [badValue removeCharactersInString:@"\t"];
            if ([key rangeOfCharacterFromSet:badName].location != NSNotFound || [value rangeOfCharacterFromSet:badValue].location != NSNotFound) {
                error = LMHTTPError(20, @"Invalid HTTP header name or value."); return;
            }
            if ([fields objectForKey:key] && (LMTransportFramingHeader([key UTF8String]) || [key isEqualToString:@"location"])) {
                error = LMHTTPError(20, @"Ambiguous HTTP response length."); return;
            }
            [fields setObject:value forKey:key];
        }
        response = [[[NSHTTPURLResponse alloc] initWithURL:url statusCode:(NSInteger)statusNumber HTTPVersion:[parts objectAtIndex:0] headerFields:fields] autorelease];
        if (_mediaRedirects && _streamResponse && _streamData && !_outputPath &&
            [[_request HTTPMethod] isEqualToString:@"GET"] && LMMediaRedirectSourceURLAllowed(url) &&
            (statusNumber == 307 || statusNumber == 308)) {
            NSString *location = [fields objectForKey:@"location"];
            NSURL *destination = nil;
            if (location.length && location.length <= 16384 &&
                [location rangeOfCharacterFromSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]].location == NSNotFound &&
                [location rangeOfCharacterFromSet:[NSCharacterSet controlCharacterSet]].location == NSNotFound)
                destination = [[NSURL URLWithString:location relativeToURL:url] absoluteURL];
            if (_redirectHops >= 3 || !LMMediaRedirectURLAllowed(destination) ||
                [_redirectVisited containsObject:[destination absoluteString]]) {
                NSString *reason = _redirectHops >= 3 ? @"hop-limit" :
                    !LMMediaRedirectURLAllowed(destination) ? @"target-policy" : @"cycle";
                error = LMMediaRedirectError((NSInteger)statusNumber, reason, destination); return;
            }
            NSMutableURLRequest *next = [NSMutableURLRequest requestWithURL:destination];
            /* Construct a fresh GET; do not copy credentials, cookies, client
             * markers, bodies or referrers between origins. */
            for (NSString *name in [NSArray arrayWithObjects:@"Accept", @"Range", @"If-Range", nil]) {
                NSString *value = [_request valueForHTTPHeaderField:name];
                if (value) [next setValue:value forHTTPHeaderField:name];
            }
            _redirectRequest = [next copy]; return;
        }
        if (!(oauthPost ? LMTransportOAuthStatusAllowed((unsigned)statusNumber) : LMTransportStatusAllowed((unsigned)statusNumber, _streamResponse != nil))) {
            if (statusNumber == 307 || statusNumber == 308) {
                error = LMMediaRedirectError((NSInteger)statusNumber,
                    !_mediaRedirects ? @"not-enabled" : !LMMediaRedirectSourceURLAllowed(url) ? @"origin-policy" : @"request-policy", url);
                return;
            }
            NSError *statusError = LMHTTPError((NSInteger)statusNumber, statusNumber >= 300 && statusNumber < 400 ? @"Server redirect rejected." : @"The server rejected the request. Check your token and subscription.");
            if (statusNumber >= 400 && statusNumber <= 599 && !_outputPath && !_streamResponse && !_streamData && LMLyricsMetadataPathAllowed(host,[_request HTTPMethod],path)) lyricsStatusError = statusError;
            else { error = statusError; return; }
        }
        NSString *encoding = [[fields objectForKey:@"content-encoding"] lowercaseString];
        NSString *transfer = [[fields objectForKey:@"transfer-encoding"] lowercaseString];
        NSString *lengthText = [fields objectForKey:@"content-length"];
        NSUInteger maximum = oauthPost ? 65536 : (_outputPath || _streamData ? 100 * 1024 * 1024 : 8 * 1024 * 1024);
        if (apiHost && [[url path] isEqualToString:@"/search"] && [[_request HTTPMethod] isEqualToString:@"GET"])
            maximum = MIN(maximum, 1024 * 1024);
        if (lyricsStatusError) maximum = MIN(maximum, 65536);
        unsigned long long remaining = 0, total = 0;
        enum LMTransportFraming framing;
        if (!LMTransportResponseFraming([lengthText UTF8String], [transfer UTF8String], [encoding UTF8String], maximum, &framing, &remaining)) {
            error = LMHTTPError(20, @"Ambiguous encoding or unsupported HTTP response length."); return;
        }
        BOOL chunked = framing == LMTransportChunked;
        if (_streamResponse && !_streamResponse(response)) { error = LMHTTPError(NSURLErrorCancelled, @"The stream was stopped by the header receiver."); return; }
        if (_outputPath) {
            int descriptor = open([_outputPath fileSystemRepresentation], O_WRONLY | O_CREAT | O_EXCL, 0600);
            if (descriptor >= 0) { createdFile = YES; file = fdopen(descriptor, "wb"); if (!file) close(descriptor); }
            if (!file) { error = LMHTTPError(22, @"Could not create a temporary download file."); return; }
        }
        NSMutableData *memory = _outputPath || _streamData ? nil : [NSMutableData data];
        if (chunked) {
            while (YES) {
                if (!LMChunkSize(reader, &remaining, &error)) return;
                if (remaining > maximum - total) { error = LMHTTPError(20, @"Invalid HTTP chunk size."); return; }
                if (!remaining) {
                    if (!LMChunkEnd(reader, YES, &error)) return;
                    break;
                }
                while (remaining) {
                    NSData *chunk = [reader newChunkUpTo:(NSUInteger)MIN(remaining, 16384) error:&error];
                    if (!chunk || ![chunk length]) { [chunk release]; if (!error) error = LMHTTPError(20, @"The HTTP response was truncated."); return; }
                    NSUInteger count = [chunk length];
                    BOOL written = LMWrite(chunk, file, memory, &total, maximum, self, _streamData, &error);
                    [chunk release]; if (!written) return;
                    remaining -= count;
                }
                if (!LMChunkEnd(reader, NO, &error)) return;
            }
        } else {
            while (!lengthText || remaining) {
                NSData *chunk = [reader newChunkUpTo:lengthText ? (NSUInteger)MIN(remaining, 16384) : 16384 error:&error];
                if (!chunk) return;
                if (![chunk length]) {
                    [chunk release];
                    if (lengthText && remaining) { error = LMHTTPError(20, @"The HTTP response was truncated."); return; }
                    break;
                }
                NSUInteger count = [chunk length];
                BOOL written = LMWrite(chunk, file, memory, &total, maximum, self, _streamData, &error);
                [chunk release]; if (!written) return;
                if (lengthText) remaining -= count;
            }
        }
        if (file && fflush(file)) { error = LMHTTPError(22, @"Could not save the downloaded file."); return; }
        result = memory;
    } @finally {
        if (lyricsStatusError) error = lyricsStatusError; /* Error-body capture is best effort, HTTP failure remains authoritative. */
        if ([self isCancelled]) error = LMHTTPError(NSURLErrorCancelled, @"Request cancelled.");
        /* Clear under the same lock before close so cancel can never shutdown
         * a descriptor subsequently reused by a different request. */
        @synchronized(self) { _activeSocket = -1; }
        if (file && fclose(file) && !error) error = LMHTTPError(22, @"Could not finish writing the file.");
        if (error && createdFile) unlink([_outputPath fileSystemRepresentation]);
        /* Do not block sending close_notify after an error/cancellation. */
        mbedtls_net_free(&net); mbedtls_ssl_free(&ssl); mbedtls_ssl_config_free(&config);
        mbedtls_x509_crt_free(&ca); mbedtls_ctr_drbg_free(&random); mbedtls_entropy_free(&entropy);
        if (error) { [_redirectRequest release]; _redirectRequest = nil; }
        if (!_redirectRequest) {
            if (_streamResponse || _streamData) { _streamSuccess = error == nil; [_streamError release]; _streamError = [error retain]; }
            else [self deliverData:result response:response error:error];
        }
    }
}
- (void)dealloc {
    [_request release]; [_outputPath release];
    [_redirectVisited release]; [_redirectRequest release];
    if (_completion) Block_release(_completion);
    if (_streamResponse) Block_release(_streamResponse);
    if (_streamData) Block_release(_streamData);
    if (_streamCancelled) Block_release(_streamCancelled);
    [_streamError release]; [super dealloc];
}
@end

@implementation LMHTTPTransport
+ (void)allowMediaRedirectsForRequest:(NSMutableURLRequest *)request {
    [NSURLProtocol setProperty:[NSNumber numberWithBool:YES] forKey:@"LocalMusic.MediaRedirects" inRequest:request];
}
+ (BOOL)streamRequest:(NSURLRequest *)request response:(BOOL (^)(NSHTTPURLResponse *))responseHandler data:(BOOL (^)(NSData *))dataHandler cancelled:(BOOL (^)(void))cancelled error:(NSError **)error {
    if (!responseHandler || !dataHandler) { if (error) *error = LMHTTPError(1, @"No stream handlers specified."); return NO; }
    LMHTTPOperation *operation = [[[LMHTTPOperation alloc] initWithRequest:request outputPath:nil completion:nil] autorelease];
    return [operation streamResponse:responseHandler data:dataHandler cancelled:cancelled error:error];
}
+ (NSOperationQueue *)queue {
    static NSOperationQueue *queue = nil;
    @synchronized(self) { if (!queue) { queue = [[NSOperationQueue alloc] init]; [queue setMaxConcurrentOperationCount:2]; } }
    return queue;
}
+ (NSOperationQueue *)playbackQueue {
    static NSOperationQueue *queue = nil;
    @synchronized(self) { if (!queue) { queue = [[NSOperationQueue alloc] init]; [queue setMaxConcurrentOperationCount:2]; } }
    return queue;
}
+ (NSOperation *)sendRequest:(NSURLRequest *)request completion:(LMHTTPCompletion)completion {
    LMHTTPOperation *operation = [[[LMHTTPOperation alloc] initWithRequest:request outputPath:nil completion:completion] autorelease];
    id marker = [NSURLProtocol propertyForKey:@"LocalMusic.PlaybackPreparation" inRequest:request];
    NSOperationQueue *queue = [marker isKindOfClass:[NSNumber class]] && [marker boolValue] ? [self playbackQueue] : [self queue];
    [queue addOperation:operation]; return operation;
}
+ (NSOperation *)downloadURL:(NSURL *)url toPath:(NSString *)path completion:(LMHTTPCompletion)completion {
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url];
    [request setValue:@"audio/mpeg,audio/*;q=0.9" forHTTPHeaderField:@"Accept"];
    LMHTTPOperation *operation = [[[LMHTTPOperation alloc] initWithRequest:request outputPath:path completion:completion] autorelease];
    [[self queue] addOperation:operation]; return operation;
}
@end
