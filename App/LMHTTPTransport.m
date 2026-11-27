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

static NSError *LMHTTPError(NSInteger code, NSString *text) {
    return [NSError errorWithDomain:@"LocalMusic.Transport" code:code userInfo:
        [NSDictionary dictionaryWithObject:text forKey:NSLocalizedDescriptionKey]];
}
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
        if (error) *error = LMHTTPError(NSURLErrorCancelled, @"Запрос отменён или превышено время загрузки."); return NO;
    }
    unsigned char block[16384];
    int count;
    do {
        if ([_operation isCancelled] || LMNow() > _deadline) { if (error) *error = LMHTTPError(NSURLErrorCancelled, @"Запрос отменён."); return NO; }
        count = mbedtls_ssl_read(_ssl, block, sizeof(block));
    } while (count == MBEDTLS_ERR_SSL_WANT_READ || count == MBEDTLS_ERR_SSL_WANT_WRITE);
    if (count == 0 || count == MBEDTLS_ERR_SSL_PEER_CLOSE_NOTIFY) { _eof = YES; return YES; }
    if (count < 0) { if (error) *error = LMHTTPError(count, @"Ошибка защищённого соединения при чтении ответа."); return NO; }
    [_buffer appendBytes:block length:(NSUInteger)count]; return YES;
}
- (NSData *)line:(NSError **)error {
    while (YES) {
        const unsigned char *bytes = [_buffer bytes];
        for (NSUInteger i = 1; i < [_buffer length]; i++) if (bytes[i - 1] == '\r' && bytes[i] == '\n') {
            NSData *line = [_buffer subdataWithRange:NSMakeRange(0, i - 1)];
            [_buffer replaceBytesInRange:NSMakeRange(0, i + 1) withBytes:NULL length:0]; return line;
        }
        if ([_buffer length] > 32768 || _eof) { if (error) *error = LMHTTPError(20, @"Некорректный HTTP-заголовок."); return nil; }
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
    if (*total > 65536) { if (error) *error = LMHTTPError(20, @"Слишком большой HTTP-заголовок."); return nil; }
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
    if (!valid && !localError) localError = LMHTTPError(20, @"Некорректный размер блока HTTP.");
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
    if (!valid && !localError) localError = LMHTTPError(20, @"Некорректная граница блока HTTP.");
    [localError retain]; [pool drain];
    if (localError) { if (error) *error = [localError autorelease]; else [localError release]; }
    return valid;
}
static BOOL LMWrite(NSData *chunk, FILE *file, NSMutableData *memory, unsigned long long *total,
                    NSUInteger maximum, NSOperation *operation, BOOL (^streamData)(NSData *), NSError **error) {
    if ([operation isCancelled]) { if (error) *error = LMHTTPError(NSURLErrorCancelled, @"Загрузка отменена."); return NO; }
    if (!LMTransportAppendAllowed(*total, [chunk length], maximum)) { if (error) *error = LMHTTPError(21, @"Ответ превышает допустимый размер."); return NO; }
    if (file && fwrite([chunk bytes], 1, [chunk length], file) != [chunk length]) { if (error) *error = LMHTTPError(22, @"Не удалось записать файл. Проверьте свободное место."); return NO; }
    if (memory) [memory appendData:chunk];
    if (streamData && !streamData(chunk)) { if (error) *error = LMHTTPError(NSURLErrorCancelled, @"Поток остановлен получателем."); return NO; }
    *total += [chunk length]; return YES;
}

@interface LMHTTPOperation : NSOperation {
    NSURLRequest *_request;
    NSString *_outputPath;
    LMHTTPCompletion _completion;
    BOOL _delivered;
    BOOL (^_streamResponse)(NSHTTPURLResponse *);
    BOOL (^_streamData)(NSData *);
    BOOL (^_streamCancelled)(void);
    NSError *_streamError;
    BOOL _streamSuccess;
}
- (id)initWithRequest:(NSURLRequest *)request outputPath:(NSString *)path completion:(LMHTTPCompletion)completion;
- (void)performRequest;
- (void)deliverData:(NSData *)data response:(NSHTTPURLResponse *)response error:(NSError *)error;
- (BOOL)streamResponse:(BOOL (^)(NSHTTPURLResponse *))response data:(BOOL (^)(NSData *))data cancelled:(BOOL (^)(void))cancelled error:(NSError **)error;
@end

@implementation LMHTTPOperation
- (id)initWithRequest:(NSURLRequest *)request outputPath:(NSString *)path completion:(LMHTTPCompletion)completion {
    if ((self = [super init])) { _request = [request copy]; _outputPath = [path copy]; _completion = completion ? Block_copy(completion) : NULL; }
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
    if (![self isExecuting]) [self deliverData:nil response:nil error:LMHTTPError(NSURLErrorCancelled, @"Запрос отменён.")];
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
    NSError *error = nil; NSHTTPURLResponse *response = nil; NSData *result = nil;
    FILE *file = NULL; BOOL createdFile = NO;
    mbedtls_ssl_context ssl; mbedtls_ssl_config config; mbedtls_net_context net;
    mbedtls_entropy_context entropy; mbedtls_ctr_drbg_context random; mbedtls_x509_crt ca;
    mbedtls_ssl_init(&ssl); mbedtls_ssl_config_init(&config); mbedtls_net_init(&net);
    mbedtls_entropy_init(&entropy); mbedtls_ctr_drbg_init(&random); mbedtls_x509_crt_init(&ca);
    @try {
        NSURL *url = [_request URL]; NSString *host = [[url host] lowercaseString];
        BOOL apiHost = LMTransportAPIHostAllowed([host UTF8String]);
        NSData *formBody = [_request HTTPBody];
        BOOL oauthPost = LMTransportOAuthRequestAllowed([host UTF8String], [[_request HTTPMethod] UTF8String],
            [[url path] UTF8String], [formBody length]) && ![url query] && ![url fragment] && !_outputPath && !_streamResponse && !_streamData;
        if (![[[url scheme] lowercaseString] isEqualToString:@"https"] || [url user] || [url password] ||
            ([url port] && [[url port] integerValue] != 443) ||
            (!oauthPost && ((!apiHost && !LMTransportResourceHostAllowed([host UTF8String])) ||
            ![[_request HTTPMethod] isEqualToString:@"GET"]))) {
            error = LMHTTPError(1, @"Небезопасный адрес или метод запроса отклонён."); return;
        }
        if (oauthPost && (![[[_request valueForHTTPHeaderField:@"Content-Type"] lowercaseString] isEqualToString:@"application/x-www-form-urlencoded"] ||
            [_request HTTPBodyStream] || [_request valueForHTTPHeaderField:@"Authorization"] ||
            [_request valueForHTTPHeaderField:@"Cookie"] || [_request valueForHTTPHeaderField:@"Range"] || [_request valueForHTTPHeaderField:@"If-Range"])) {
            error = LMHTTPError(1, @"Неподдерживаемые параметры запроса авторизации."); return;
        }
        if ([self isCancelled]) { error = LMHTTPError(NSURLErrorCancelled, @"Запрос отменён."); return; }
        NSString *path = [url path];
        /* NSURL path is decoded: derive the escaped request-target from the
         * absolute URL so percent-encoded search text stays intact. */
        NSString *absolute = [url absoluteString];
        NSRange start = [absolute rangeOfString:@"/" options:0 range:NSMakeRange(8, [absolute length] - 8)];
        path = start.location == NSNotFound ? @"/" : [absolute substringFromIndex:start.location];
        NSRange fragment = [path rangeOfString:@"#"];
        if (fragment.location != NSNotFound) path = [path substringToIndex:fragment.location];
        if ([path rangeOfCharacterFromSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]].location != NSNotFound) {
            error = LMHTTPError(1, @"Некорректный путь запроса."); return;
        }
        if (oauthPost && !LMTransportOAuthRequestAllowed([host UTF8String], "POST", [path UTF8String], [formBody length])) {
            error = LMHTTPError(1, @"Некорректный путь авторизации."); return;
        }
        NSMutableString *headers = [NSMutableString stringWithFormat:@"%@ %@ HTTP/1.1\r\nHost: %@\r\nConnection: close\r\nAccept-Encoding: identity\r\nUser-Agent: LocalMusic/0.1\r\n", oauthPost ? @"POST" : @"GET", path, host];
        if (oauthPost) [headers appendFormat:@"Content-Type: application/x-www-form-urlencoded\r\nContent-Length: %lu\r\n", (unsigned long)[formBody length]];
        for (NSString *name in [_request allHTTPHeaderFields]) {
            NSString *lower = [name lowercaseString], *value = [[_request allHTTPHeaderFields] objectForKey:name];
            if (![lower isEqualToString:@"authorization"] && ![lower isEqualToString:@"accept"] && ![lower isEqualToString:@"range"] && ![lower isEqualToString:@"if-range"]) continue;
            if ([lower isEqualToString:@"authorization"] && !apiHost) { error = LMHTTPError(1, @"Передача токена на сервер аудио запрещена."); return; }
            if ([value rangeOfCharacterFromSet:[NSCharacterSet newlineCharacterSet]].location != NSNotFound) { error = LMHTTPError(1, @"Некорректный заголовок запроса."); return; }
            [headers appendFormat:@"%@: %@\r\n", name, value];
        }
        [headers appendString:@"\r\n"];
        NSString *caPath = [[NSBundle mainBundle] pathForResource:@"cacert" ofType:@"pem"];
        if (!caPath || mbedtls_x509_crt_parse_file(&ca, [caPath fileSystemRepresentation]) != 0) {
            error = LMHTTPError(2, @"Не удалось загрузить доверенные корневые сертификаты."); return;
        }
        const char *personal = "LocalMusic TLS client";
        int code = mbedtls_ctr_drbg_seed(&random, mbedtls_entropy_func, &entropy, (const unsigned char *)personal, strlen(personal));
        if (!code) code = mbedtls_ssl_config_defaults(&config, MBEDTLS_SSL_IS_CLIENT, MBEDTLS_SSL_TRANSPORT_STREAM, MBEDTLS_SSL_PRESET_DEFAULT);
        if (code) { error = LMHTTPError(code, @"Не удалось инициализировать TLS."); return; }
        mbedtls_ssl_conf_authmode(&config, MBEDTLS_SSL_VERIFY_REQUIRED);
        mbedtls_ssl_conf_ca_chain(&config, &ca, NULL);
        mbedtls_ssl_conf_rng(&config, mbedtls_ctr_drbg_random, &random);
        mbedtls_ssl_conf_read_timeout(&config, 15000);
        mbedtls_ssl_conf_min_tls_version(&config, MBEDTLS_SSL_VERSION_TLS1_2);
        code = mbedtls_ssl_setup(&ssl, &config);
        if (!code) code = mbedtls_ssl_set_hostname(&ssl, [host UTF8String]);
        if (code) { error = LMHTTPError(code, @"Не удалось настроить TLS для сервера."); return; }
        net.fd = LMConnect([host UTF8String], self);
        if (net.fd < 0) { error = LMHTTPError(3, @"Не удалось подключиться к серверу. Проверьте сеть."); return; }
        mbedtls_ssl_set_bio(&ssl, &net, mbedtls_net_send, mbedtls_net_recv, mbedtls_net_recv_timeout);
        double deadline = LMNow() + 45;
        do {
            code = mbedtls_ssl_handshake(&ssl);
            if ([self isCancelled] || LMNow() > deadline) { error = LMHTTPError(NSURLErrorCancelled, @"Соединение отменено или превышено время ожидания."); return; }
        } while (code == MBEDTLS_ERR_SSL_WANT_READ || code == MBEDTLS_ERR_SSL_WANT_WRITE);
        if (code || mbedtls_ssl_get_verify_result(&ssl)) { error = LMHTTPError(code ? code : 4, @"Сертификат или защищённое соединение сервера не прошли проверку."); return; }
        NSMutableData *requestBytes = [NSMutableData dataWithData:[headers dataUsingEncoding:NSUTF8StringEncoding]];
        if (oauthPost) [requestBytes appendData:formBody];
        NSUInteger offset = 0;
        while (offset < [requestBytes length]) {
            if ([self isCancelled] || LMNow() > deadline) { error = LMHTTPError(NSURLErrorCancelled, @"Запрос отменён или превышено время ожидания."); return; }
            code = mbedtls_ssl_write(&ssl, (const unsigned char *)[requestBytes bytes] + offset, [requestBytes length] - offset);
            if (code == MBEDTLS_ERR_SSL_WANT_READ || code == MBEDTLS_ERR_SSL_WANT_WRITE) continue;
            if (code <= 0) { error = LMHTTPError(code, @"Не удалось отправить запрос."); return; }
            offset += (NSUInteger)code;
        }
        LMHTTPReader *reader = [[[LMHTTPReader alloc] initWithSSL:&ssl operation:self] autorelease];
        NSUInteger headerBytes = 0;
        NSString *status = LMLine(reader, &headerBytes, &error);
        if (!status) return;
        if ([status rangeOfCharacterFromSet:[NSCharacterSet controlCharacterSet]].location != NSNotFound) { error = LMHTTPError(20, @"Некорректная строка статуса HTTP."); return; }
        NSArray *parts = [status componentsSeparatedByString:@" "];
        if ([parts count] < 2 || (![[parts objectAtIndex:0] isEqualToString:@"HTTP/1.1"] && ![[parts objectAtIndex:0] isEqualToString:@"HTTP/1.0"])) {
            error = LMHTTPError(20, @"Неподдерживаемый HTTP-ответ."); return;
        }
        unsigned long long statusNumber;
        if (!LMCount([parts objectAtIndex:1], 10, &statusNumber) || statusNumber < 100 || statusNumber > 599) { error = LMHTTPError(20, @"Некорректный HTTP-статус."); return; }
        NSMutableDictionary *fields = [NSMutableDictionary dictionary];
        while (YES) {
            NSString *line = LMLine(reader, &headerBytes, &error); if (!line) return;
            if (![line length]) break;
            NSRange colon = [line rangeOfString:@":"];
            if (!colon.location || colon.location == NSNotFound) { error = LMHTTPError(20, @"Некорректный HTTP-заголовок."); return; }
            NSString *key = [[line substringToIndex:colon.location] lowercaseString];
            NSString *value = [[line substringFromIndex:colon.location + 1] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
            NSCharacterSet *badName = [[NSCharacterSet characterSetWithCharactersInString:@"abcdefghijklmnopqrstuvwxyz0123456789!#$%&'*+-.^_`|~"] invertedSet];
            NSMutableCharacterSet *badValue = [[[NSCharacterSet controlCharacterSet] mutableCopy] autorelease];
            [badValue removeCharactersInString:@"\t"];
            if ([key rangeOfCharacterFromSet:badName].location != NSNotFound || [value rangeOfCharacterFromSet:badValue].location != NSNotFound) {
                error = LMHTTPError(20, @"Некорректное имя или значение HTTP-заголовка."); return;
            }
            if ([fields objectForKey:key] && LMTransportFramingHeader([key UTF8String])) {
                error = LMHTTPError(20, @"Неоднозначная длина HTTP-ответа."); return;
            }
            [fields setObject:value forKey:key];
        }
        response = [[[NSHTTPURLResponse alloc] initWithURL:url statusCode:(NSInteger)statusNumber HTTPVersion:[parts objectAtIndex:0] headerFields:fields] autorelease];
        if (!(oauthPost ? LMTransportOAuthStatusAllowed((unsigned)statusNumber) : LMTransportStatusAllowed((unsigned)statusNumber, _streamResponse != nil))) {
            error = LMHTTPError((NSInteger)statusNumber, statusNumber >= 300 && statusNumber < 400 ? @"Перенаправление сервера отклонено." : @"Сервер отклонил запрос. Проверьте токен и подписку."); return;
        }
        NSString *encoding = [[fields objectForKey:@"content-encoding"] lowercaseString];
        NSString *transfer = [[fields objectForKey:@"transfer-encoding"] lowercaseString];
        NSString *lengthText = [fields objectForKey:@"content-length"];
        NSUInteger maximum = oauthPost ? 65536 : (_outputPath || _streamData ? 100 * 1024 * 1024 : 8 * 1024 * 1024);
        unsigned long long remaining = 0, total = 0;
        enum LMTransportFraming framing;
        if (!LMTransportResponseFraming([lengthText UTF8String], [transfer UTF8String], [encoding UTF8String], maximum, &framing, &remaining)) {
            error = LMHTTPError(20, @"Неоднозначная кодировка или неподдерживаемая длина HTTP-ответа."); return;
        }
        BOOL chunked = framing == LMTransportChunked;
        if (_streamResponse && !_streamResponse(response)) { error = LMHTTPError(NSURLErrorCancelled, @"Поток остановлен получателем заголовков."); return; }
        if (_outputPath) {
            int descriptor = open([_outputPath fileSystemRepresentation], O_WRONLY | O_CREAT | O_EXCL, 0600);
            if (descriptor >= 0) { createdFile = YES; file = fdopen(descriptor, "wb"); if (!file) close(descriptor); }
            if (!file) { error = LMHTTPError(22, @"Не удалось создать временный файл загрузки."); return; }
        }
        NSMutableData *memory = _outputPath || _streamData ? nil : [NSMutableData data];
        if (chunked) {
            while (YES) {
                if (!LMChunkSize(reader, &remaining, &error)) return;
                if (remaining > maximum - total) { error = LMHTTPError(20, @"Некорректный размер блока HTTP."); return; }
                if (!remaining) {
                    if (!LMChunkEnd(reader, YES, &error)) return;
                    break;
                }
                while (remaining) {
                    NSData *chunk = [reader newChunkUpTo:(NSUInteger)MIN(remaining, 16384) error:&error];
                    if (!chunk || ![chunk length]) { [chunk release]; if (!error) error = LMHTTPError(20, @"HTTP-ответ оборван."); return; }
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
                    if (lengthText && remaining) { error = LMHTTPError(20, @"HTTP-ответ оборван."); return; }
                    break;
                }
                NSUInteger count = [chunk length];
                BOOL written = LMWrite(chunk, file, memory, &total, maximum, self, _streamData, &error);
                [chunk release]; if (!written) return;
                if (lengthText) remaining -= count;
            }
        }
        if (file && fflush(file)) { error = LMHTTPError(22, @"Не удалось сохранить файл загрузки."); return; }
        result = memory;
    } @finally {
        if (file && fclose(file) && !error) error = LMHTTPError(22, @"Не удалось завершить запись файла.");
        if (error && createdFile) unlink([_outputPath fileSystemRepresentation]);
        /* Do not block sending close_notify after an error/cancellation. */
        mbedtls_net_free(&net); mbedtls_ssl_free(&ssl); mbedtls_ssl_config_free(&config);
        mbedtls_x509_crt_free(&ca); mbedtls_ctr_drbg_free(&random); mbedtls_entropy_free(&entropy);
        if (_streamResponse || _streamData) { _streamSuccess = error == nil; _streamError = [error retain]; }
        else [self deliverData:result response:response error:error];
    }
}
- (void)dealloc {
    [_request release]; [_outputPath release];
    if (_completion) Block_release(_completion);
    if (_streamResponse) Block_release(_streamResponse);
    if (_streamData) Block_release(_streamData);
    if (_streamCancelled) Block_release(_streamCancelled);
    [_streamError release]; [super dealloc];
}
@end

@implementation LMHTTPTransport
+ (BOOL)streamRequest:(NSURLRequest *)request response:(BOOL (^)(NSHTTPURLResponse *))responseHandler data:(BOOL (^)(NSData *))dataHandler cancelled:(BOOL (^)(void))cancelled error:(NSError **)error {
    if (!responseHandler || !dataHandler) { if (error) *error = LMHTTPError(1, @"Не заданы обработчики потока."); return NO; }
    LMHTTPOperation *operation = [[[LMHTTPOperation alloc] initWithRequest:request outputPath:nil completion:nil] autorelease];
    return [operation streamResponse:responseHandler data:dataHandler cancelled:cancelled error:error];
}
+ (NSOperationQueue *)queue {
    static NSOperationQueue *queue = nil;
    @synchronized(self) { if (!queue) { queue = [[NSOperationQueue alloc] init]; [queue setMaxConcurrentOperationCount:2]; } }
    return queue;
}
+ (NSOperation *)sendRequest:(NSURLRequest *)request completion:(LMHTTPCompletion)completion {
    LMHTTPOperation *operation = [[[LMHTTPOperation alloc] initWithRequest:request outputPath:nil completion:completion] autorelease];
    [[self queue] addOperation:operation]; return operation;
}
+ (NSOperation *)downloadURL:(NSURL *)url toPath:(NSString *)path completion:(LMHTTPCompletion)completion {
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url];
    [request setValue:@"audio/mpeg,audio/*;q=0.9" forHTTPHeaderField:@"Accept"];
    LMHTTPOperation *operation = [[[LMHTTPOperation alloc] initWithRequest:request outputPath:path completion:completion] autorelease];
    [[self queue] addOperation:operation]; return operation;
}
@end
