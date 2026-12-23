#import "LMContentClient.h"
#import "LMCredentials.h"
#import "LMHTTPTransport.h"
#import "LMTransportRules.h"
#import "LMDiskCache.h"
#include <Block.h>
#import <CommonCrypto/CommonHMAC.h>
#include <string.h>
#include <strings.h>
#include <time.h>
#include <math.h>

static NSError *LMContentError(NSInteger code, NSString *message) {
    return [NSError errorWithDomain:@"LocalMusic.Content" code:code userInfo:
        [NSDictionary dictionaryWithObject:message forKey:NSLocalizedDescriptionKey]];
}
/* Classify HTTP status, not arbitrary API error names, as authorization.
 * A signed lyrics CDN URL carries no OAuth token; its failures cannot prove
 * that the account token is invalid. Never modify credentials here. */
static NSError *LMLyricsRequestError(NSHTTPURLResponse *response, NSError *failure, BOOL resource) {
    NSInteger status = response.statusCode;
    if (!status && [[failure domain] isEqual:@"LocalMusic.Transport"] && failure.code >= 100 && failure.code <= 599) status = failure.code;
    if (status == 404) return LMContentError(404, @"Lyrics are unavailable for this track.");
    if (status == 401 || status == 403) {
        if (resource) return LMContentError(403, @"The lyrics download is unavailable or has expired.");
        return status == 401 ? LMContentError(401, @"Lyrics authorization or request signing was rejected (HTTP 401).") :
            LMContentError(403, @"Lyrics access is not permitted for this track or account.");
    }
    if (status >= 400) return LMContentError(status, @"The lyrics service could not complete the request. Try again later.");
    return failure;
}
/* Only bounded categories and counters accompany a failure. Never retain API
 * messages, signed URLs, response text or token-bearing request headers. */
static NSNumber *LMLyricsClockSkew(NSHTTPURLResponse *response) {
    NSString *raw=nil;
    for(id key in response.allHeaderFields)if([key isKindOfClass:[NSString class]] && [key caseInsensitiveCompare:@"Date"]==NSOrderedSame) {
        id value=[response.allHeaderFields objectForKey:key];if([value isKindOfClass:[NSString class]] && [value length]<=80)raw=value;break;
    }
    if(!raw)return nil;
    NSDateFormatter *formatter=[[NSDateFormatter alloc] init];
    formatter.locale=[[[NSLocale alloc] initWithLocaleIdentifier:@"en_US_POSIX"] autorelease];
    formatter.timeZone=[NSTimeZone timeZoneForSecondsFromGMT:0];formatter.lenient=NO;
    formatter.dateFormat=@"EEE, dd MMM yyyy HH:mm:ss 'GMT'";
    NSDate *date=[formatter dateFromString:raw];[formatter release];
    if(!date)return nil;
    NSTimeInterval difference=[date timeIntervalSince1970]-(double)time(NULL);
    if(difference < -3155760000.0 || difference > 3155760000.0)return nil;
    return [NSNumber numberWithLongLong:(long long)difference];
}
static NSError *LMLyricsFailureContext(NSError *error, NSString *stage, NSString *format, NSHTTPURLResponse *response) {
    if(!error)return nil;
    NSMutableDictionary *info=[NSMutableDictionary dictionaryWithDictionary:error.userInfo?:[NSDictionary dictionary]];
    [info setObject:stage forKey:@"stage"];[info setObject:format forKey:@"format"];
    if(response.statusCode)[info setObject:[NSNumber numberWithInteger:response.statusCode] forKey:@"httpStatus"];
    NSString *message=[NSString stringWithFormat:@"Lyrics %@ (%@): %@",stage,format,error.localizedDescription?:@"The request failed."];
    NSNumber *skew=LMLyricsClockSkew(response);
    if(skew) {
        [info setObject:skew forKey:@"clockSkewSeconds"];
        long long seconds=[skew longLongValue];
        if((error.code==401 || error.code==403) && (seconds>300 || seconds < -300)) {
            unsigned long long minutes=(unsigned long long)(seconds<0?-seconds:seconds)/60;
            message=[message stringByAppendingFormat:@" The server clock differs by about %llu minutes; check Date & Time.",minutes];
        }
    }
    [info setObject:message forKey:NSLocalizedDescriptionKey];
    return [NSError errorWithDomain:error.domain code:error.code userInfo:info];
}
static NSString *LMLyricsMIME(NSHTTPURLResponse *response) {
    NSString *mime=nil;
    for(id key in response.allHeaderFields)if([key isKindOfClass:[NSString class]] && [key caseInsensitiveCompare:@"Content-Type"]==NSOrderedSame) {
        id value=[response.allHeaderFields objectForKey:key];
        if([value isKindOfClass:[NSString class]])mime=[[[value componentsSeparatedByString:@";"] objectAtIndex:0] lowercaseString];break;
    }
    mime=[mime stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if(mime.length>80)return @"invalid";
    for(NSUInteger i=0;i<mime.length;i++){unichar c=[mime characterAtIndex:i];if(!((c>='a'&&c<='z')||(c>='0'&&c<='9')||c=='/'||c=='+'||c=='-'||c=='.'||c=='_'||c=='!'))return @"invalid";}
    return mime;
}
static NSError *LMLyricsBodyError(NSData *data, NSHTTPURLResponse *response, BOOL metadata) {
    if(![data isKindOfClass:[NSData class]] || data.length>1024*1024)return LMContentError(4,@"The lyrics response is invalid or exceeds 1 MiB.");
    if(!data.length)return metadata ? LMContentError(4,@"The lyrics metadata response is empty.") : LMContentError(404,@"Lyrics are unavailable for this track.");
    const unsigned char *bytes=data.bytes;NSUInteger at=0;
    if(data.length>=3 && bytes[0]==0xef && bytes[1]==0xbb && bytes[2]==0xbf)at=3;
    while(at<data.length && (bytes[at]==' '||bytes[at]=='\n'||bytes[at]=='\r'||bytes[at]=='\t'))at++;
    NSString *mime=LMLyricsMIME(response);
    BOOL generic=!mime.length || [mime isEqual:@"application/octet-stream"];
    BOOL json=[mime isEqual:@"application/json"] || ([mime hasPrefix:@"application/"] && [mime hasSuffix:@"+json"]);
    BOOL text=[mime isEqual:@"text/plain"] || [mime isEqual:@"application/x-subrip"] || [mime isEqual:@"text/lrc"] || [mime isEqual:@"application/lrc"] || [mime isEqual:@"text/x-lrc"] || [mime isEqual:@"application/x-lrc"];
    BOOL prefix=at<data.length && (bytes[at]=='{'||bytes[at]=='[');
    BOOL html=(data.length-at>=5 && !strncasecmp((const char *)bytes+at,"<html",5)) || (data.length-at>=9 && !strncasecmp((const char *)bytes+at,"<!doctype",9));
    if((metadata && (!(generic||json)||!prefix)) || (!metadata && (!(generic||text)||html))) {
        return LMContentError(4,[NSString stringWithFormat:@"The lyrics service returned an unsupported response (HTTP %ld, Content-Type %@).",(long)response.statusCode,mime.length?mime:@"missing"]);
    }
    return nil;
}
/* Only a non-reversible account discriminator enters cache state. The token
 * itself remains in Keychain/ordinary request headers, never in this cache. */
static NSData *LMContentAccountKeyForToken(NSString *token) {
    if (![token isKindOfClass:[NSString class]] || ![token length]) return nil;
    NSData *bytes = [token dataUsingEncoding:NSUTF8StringEncoding];
    const char *label = "LocalMusic session lyrics cache";
    unsigned char digest[32];
    CCHmac(kCCHmacAlgSHA256, label, strlen(label), [bytes bytes], [bytes length], digest);
    return [NSData dataWithBytes:digest length:sizeof(digest)];
}
static NSData *LMContentAccountKey(void) { return LMContentAccountKeyForToken([LMCredentials token]); }
static BOOL LMContentSameAccount(NSData *account) {
    return account && [account isEqual:LMContentAccountKey()];
}
static NSError *LMContentAccountChanged(void) {
    return LMContentError(401, @"The account changed while loading lyrics. Please try again.");
}
static BOOL LMDigits(NSString *value, unsigned long long maximum, unsigned long long *result) {
    if (![value isKindOfClass:[NSString class]] || ![value length] || [value length] > 20) return NO;
    unsigned long long number = 0;
    for (NSUInteger i = 0; i < [value length]; i++) {
        unichar c = [value characterAtIndex:i];
        if (c < '0' || c > '9' || maximum < (unsigned)(c - '0') || number > (maximum - (c - '0')) / 10) return NO;
        number = number * 10 + c - '0';
    }
    if (result) *result = number; return YES;
}
static NSString *LMTrackNumber(NSString *identifier) {
    if (![identifier isKindOfClass:[NSString class]] || [identifier length] > 80) return nil;
    NSArray *parts = [identifier componentsSeparatedByString:@":"];
    if ([parts count] > 2) return nil;
    unsigned long long number = 0, album = 0;
    if (!LMDigits([parts objectAtIndex:0], 0x7fffffffffffffffULL, &number) || !number ||
        ([parts count] == 2 && (!LMDigits([parts objectAtIndex:1], 0x7fffffffffffffffULL, &album) || !album))) return nil;
    return [NSString stringWithFormat:@"%llu", number];
}
static NSString *LMContentEscape(NSString *text) {
    NSData *data = [text dataUsingEncoding:NSUTF8StringEncoding]; const unsigned char *bytes = [data bytes];
    NSMutableString *result = [NSMutableString string];
    for (NSUInteger i = 0; i < [data length]; i++) {
        unsigned c = bytes[i];
        if ((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '-' || c == '_' || c == '.' || c == '~') [result appendFormat:@"%c", c];
        else [result appendFormat:@"%%%02X", c];
    }
    return result;
}
static BOOL LMExactHTTPS(NSURL *url, NSString *host) {
    return url && [[[url scheme] lowercaseString] isEqual:@"https"] &&
        [[[url host] lowercaseString] isEqual:host] && ![url user] && ![url password] &&
        ![url fragment] && (![url port] || [[url port] integerValue] == 443);
}
static BOOL LMTimestamp(NSString *tag, double *result) {
    NSArray *parts = [tag componentsSeparatedByString:@":"];
    if ([parts count] != 2) return NO;
    unsigned long long minutes = 0, seconds = 0, fraction = 0;
    if (!LMDigits([parts objectAtIndex:0], 1440, &minutes)) return NO;
    NSArray *tail = [[parts objectAtIndex:1] componentsSeparatedByString:@"."];
    if ([tail count] > 2 || [[tail objectAtIndex:0] length] != 2 || !LMDigits([tail objectAtIndex:0], 59, &seconds)) return NO;
    double divisor = 1;
    if ([tail count] == 2) {
        NSString *decimal = [tail objectAtIndex:1];
        if ([decimal length] > 3 || !LMDigits(decimal, 999, &fraction)) return NO;
        for (NSUInteger i = 0; i < [decimal length]; i++) divisor *= 10;
    }
    *result = minutes * 60.0 + seconds + fraction / divisor; return YES;
}

@implementation LMContentParser
+ (NSString *)preferredLyricsFormatForTrack:(NSDictionary *)track {
    id info=[track isKindOfClass:[NSDictionary class]] ? [track objectForKey:@"lyricsInfo"] : nil;
    if (![info isKindOfClass:[NSDictionary class]]) return @"LRC";
    id sync=[info objectForKey:@"hasAvailableSyncLyrics"], text=[info objectForKey:@"hasAvailableTextLyrics"];
    BOOL syncBoolean=sync==[NSNumber numberWithBool:YES] || sync==[NSNumber numberWithBool:NO];
    BOOL textBoolean=text==[NSNumber numberWithBool:YES] || text==[NSNumber numberWithBool:NO];
    return syncBoolean && textBoolean && ![sync boolValue] && [text boolValue] ? @"TEXT" : @"LRC";
}
+ (NSString *)lyricsSignatureForTrackID:(NSString *)trackID timestamp:(unsigned long long)timestamp {
    NSString *number = LMTrackNumber(trackID); if (!number) return nil;
    /* Public Android protocol signing constant, not an account credential.
       Protocol reference: MarshalX/yandex-music-api utils/sign_request.py. */
    const char *key = "p93jhgh689SBReK6ghtw62";
    NSData *message = [[NSString stringWithFormat:@"%@%llu", number, timestamp] dataUsingEncoding:NSUTF8StringEncoding];
    unsigned char digest[32]; CCHmac(kCCHmacAlgSHA256, key, strlen(key), [message bytes], [message length], digest);
    const char alphabet[] = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    NSMutableString *encoded = [NSMutableString string];
    for (NSUInteger i = 0; i < sizeof(digest); i += 3) {
        unsigned v = digest[i] << 16;
        if (i + 1 < sizeof(digest)) v |= digest[i + 1] << 8;
        if (i + 2 < sizeof(digest)) v |= digest[i + 2];
        [encoded appendFormat:@"%c%c%c%c", alphabet[(v >> 18) & 63], alphabet[(v >> 12) & 63],
            i + 1 < sizeof(digest) ? alphabet[(v >> 6) & 63] : '=', i + 2 < sizeof(digest) ? alphabet[v & 63] : '='];
    }
    return encoded;
}
+ (NSURL *)lyricsResourceURLForString:(NSString *)address error:(NSError **)error {
    if(error)*error=nil;
    BOOL text=[address isKindOfClass:[NSString class]];
    NSURL *url=text && address.length<=16384 ? [NSURL URLWithString:address] : nil;
    NSString *scheme=[[url scheme] lowercaseString],*host=[[url host] lowercaseString];
    NSString *reason=nil;
    if(!text || !address.length || address.length>16384)reason=@"invalid-length";
    else if(!url || !host.length)reason=@"malformed-address";
    else if(![scheme isEqual:@"https"])reason=@"HTTPS-required";
    else if([url user] || [url password])reason=@"userinfo-rejected";
    else if([url fragment])reason=@"fragment-rejected";
    else if([url port] && [[url port] integerValue]!=443)reason=@"port-rejected";
    else if(LMTransportAPIHostAllowed([host UTF8String]) || [host isEqual:@"api.music.yandex.ru"] || [host isEqual:@"oauth.yandex.ru"] || [host isEqual:@"oauth.yandex.com"] || [host isEqual:@"oauth.yandex.net"])reason=@"API-or-OAuth-host";
    else if(!LMTransportMediaHostAllowed([host UTF8String]))reason=@"untrusted-host";
    else if([address rangeOfCharacterFromSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]].location!=NSNotFound)reason=@"whitespace-rejected";
    if(!reason)return url;
    /* Only ASCII DNS syntax may be shown. Paths, userinfo, fragments and signed
     * query parameters never enter this error or its userInfo. */
    NSString *visibleHost=host.length && host.length<=253?host:@"missing-or-invalid";
    for(NSUInteger i=0;i<visibleHost.length;i++){unichar c=[visibleHost characterAtIndex:i];if(!((c>='a'&&c<='z')||(c>='0'&&c<='9')||c=='-'||c=='.')){visibleHost=@"invalid";break;}}
    NSString *visibleScheme=scheme.length && scheme.length<=16?scheme:@"missing-or-invalid";
    for(NSUInteger i=0;i<visibleScheme.length;i++){unichar c=[visibleScheme characterAtIndex:i];if(!((c>='a'&&c<='z')||c=='-')){visibleScheme=@"invalid";break;}}
    NSString *port=[url port]?[[url port] stringValue]:@"default";
    if(port.length>5)port=@"invalid";
    if(error) {
        NSString *description=[NSString stringWithFormat:@"Lyrics download address rejected: %@ (scheme %@, host %@, port %@).",reason,visibleScheme,visibleHost,port];
        *error=[NSError errorWithDomain:@"LocalMusic.Content" code:1 userInfo:[NSDictionary dictionaryWithObjectsAndKeys:description,NSLocalizedDescriptionKey,reason,@"urlRejectionReason",visibleScheme,@"scheme",visibleHost,@"host",port,@"port",nil]];
    }
    return nil;
}
+ (NSURL *)coverURLForURI:(NSString *)uri error:(NSError **)error {
    if (![uri isKindOfClass:[NSString class]] || ![uri length] || [uri length] > 4096 ||
        [uri rangeOfCharacterFromSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]].location != NSNotFound) {
        if (error) *error = LMContentError(1, @"The cover is missing or its address is invalid."); return nil;
    }
    NSString *address = [uri stringByReplacingOccurrencesOfString:@"%%" withString:@"200x200"];
    if ([address hasPrefix:@"//"]) address = [@"https:" stringByAppendingString:address];
    else if ([address rangeOfString:@"://"].location == NSNotFound) address = [@"https://" stringByAppendingString:address];
    NSURL *url = [NSURL URLWithString:address];
    if (!LMExactHTTPS(url, @"avatars.yandex.net")) {
        if (error) *error = LMContentError(1, @"An unknown or insecure cover server was rejected."); return nil;
    }
    return url;
}
+ (NSDictionary *)parseLyrics:(NSString *)text format:(NSString *)format error:(NSError **)error {
    if (![text isKindOfClass:[NSString class]] || ![text length] || [text length] > 1024 * 1024 ||
        !([format isEqual:@"LRC"] || [format isEqual:@"TEXT"])) {
        if (error) *error = LMContentError(2, @"Lyrics are missing or their format is unsupported."); return nil;
    }
    if ([text characterAtIndex:0] == 0xfeff) text = [text substringFromIndex:1];
    NSString *normalized = [[text stringByReplacingOccurrencesOfString:@"\r\n" withString:@"\n"] stringByReplacingOccurrencesOfString:@"\r" withString:@"\n"];
    if (![[normalized stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] length]) {
        if (error) *error = LMContentError(404, @"Lyrics are unavailable for this track."); return nil;
    }
    if ([format isEqual:@"TEXT"]) return [NSDictionary dictionaryWithObjectsAndKeys:normalized, @"text", [NSArray array], @"lines", @"TEXT", @"format", nil];
    NSArray *rawLines = [normalized componentsSeparatedByString:@"\n"];
    if ([rawLines count] > 20000) { if (error) *error = LMContentError(2, @"The lyrics are too large."); return nil; }
    NSMutableArray *events = [NSMutableArray array], *plain = [NSMutableArray array];
    NSSet *metadata = [NSSet setWithObjects:@"ar", @"ti", @"al", @"by", @"re", @"ve", @"length", @"offset", nil];
    long long offset = 0; NSUInteger order = 0;
    for (NSString *line in rawLines) {
        NSUInteger cursor = 0, tags = 0; BOOL metadataOnly = NO;
        NSMutableArray *times = [NSMutableArray array];
        while (cursor < [line length] && [line characterAtIndex:cursor] == '[' && tags++ < 32) {
            NSRange close = [line rangeOfString:@"]" options:0 range:NSMakeRange(cursor, [line length] - cursor)];
            if (close.location == NSNotFound || close.location - cursor > 128) break;
            NSString *tag = [line substringWithRange:NSMakeRange(cursor + 1, close.location - cursor - 1)];
            double seconds = 0;
            if (LMTimestamp(tag, &seconds)) [times addObject:[NSNumber numberWithDouble:seconds]];
            else {
                NSRange colon = [tag rangeOfString:@":"];
                NSString *name = colon.location == NSNotFound ? nil : [[tag substringToIndex:colon.location] lowercaseString];
                if (!name || ![metadata containsObject:name]) break;
                metadataOnly = YES;
                if ([name isEqual:@"offset"]) {
                    NSString *value = [tag substringFromIndex:colon.location + 1]; BOOL negative = [value hasPrefix:@"-"];
                    if (negative || [value hasPrefix:@"+"]) value = [value substringFromIndex:1];
                    unsigned long long milliseconds = 0;
                    if (LMDigits(value, 86400000, &milliseconds)) offset = negative ? -(long long)milliseconds : (long long)milliseconds;
                }
            }
            cursor = close.location + 1;
        }
        NSString *body = [line substringFromIndex:cursor];
        if ([body length] || !metadataOnly) [plain addObject:body];
        for (NSNumber *seconds in times) {
            if ([events count] >= 20000) { if (error) *error = LMContentError(2, @"Too many timestamps."); return nil; }
            [events addObject:[NSMutableDictionary dictionaryWithObjectsAndKeys:seconds, @"time", body, @"text", [NSNumber numberWithUnsignedInteger:order++], @"order", nil]];
        }
    }
    for (NSMutableDictionary *event in events) {
        double adjusted = MAX(0, [[event objectForKey:@"time"] doubleValue] - offset / 1000.0);
        [event setObject:[NSNumber numberWithDouble:adjusted] forKey:@"time"];
    }
    [events sortUsingDescriptors:[NSArray arrayWithObjects:[NSSortDescriptor sortDescriptorWithKey:@"time" ascending:YES], [NSSortDescriptor sortDescriptorWithKey:@"order" ascending:YES], nil]];
    for (NSMutableDictionary *event in events) [event removeObjectForKey:@"order"];
    NSString *plainText = [plain componentsJoinedByString:@"\n"];
    if (![[plainText stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] length]) { if (error) *error = LMContentError(404, @"Lyrics are unavailable for this track."); return nil; }
    return [NSDictionary dictionaryWithObjectsAndKeys:plainText, @"text", events, @"lines", [events count] ? @"LRC" : @"TEXT", @"format", nil];
}
@end

/* A single bounded content I/O lane; blocks use explicit MRC ownership. */
@interface LMContentTask : NSObject { void (^_body)(void); }
- (id)initWithBody:(void (^)(void))body;
- (void)run;
@end
@implementation LMContentTask
- (id)initWithBody:(void (^)(void))body { if((self=[super init]))_body=Block_copy(body);return self; }
- (void)run { if([NSThread isMainThread]){_body();return;}NSAutoreleasePool *pool=[NSAutoreleasePool new];_body();[pool drain]; }
- (void)dealloc { Block_release(_body);[super dealloc]; }
@end
static void LMContentMain(void (^body)(void)) {
    LMContentTask *task=[[LMContentTask alloc] initWithBody:body];
    [task performSelectorOnMainThread:@selector(run) withObject:nil waitUntilDone:NO];[task release];
}
static void LMContentIO(void (^body)(void)) {
    static NSOperationQueue *queue=nil;
    @synchronized([LMContentTask class]){if(!queue){queue=[NSOperationQueue new];[queue setMaxConcurrentOperationCount:1];}}
    LMContentTask *task=[[LMContentTask alloc] initWithBody:body];
    NSInvocationOperation *operation=[[NSInvocationOperation alloc] initWithTarget:task selector:@selector(run) object:nil];
    [queue addOperation:operation];[operation release];[task release];
}
static BOOL LMValidCachedLyrics(id value) {
    if(![value isKindOfClass:[NSDictionary class]])return NO;
    id text=[value objectForKey:@"text"],format=[value objectForKey:@"format"],lines=[value objectForKey:@"lines"];
    if(![text isKindOfClass:[NSString class]] || ![text length] || [text length]>1024*1024 ||
       ![format isKindOfClass:[NSString class]] || !([format isEqual:@"LRC"] || [format isEqual:@"TEXT"]) ||
       ![lines isKindOfClass:[NSArray class]] || [lines count]>20000)return NO;
    double previous=-1;
    for(id line in lines){
        if(![line isKindOfClass:[NSDictionary class]])return NO;
        id time=[line objectForKey:@"time"],body=[line objectForKey:@"text"];
        if(![time isKindOfClass:[NSNumber class]] || ![body isKindOfClass:[NSString class]] || [body length]>1024*1024)return NO;
        double seconds=[time doubleValue];if(!isfinite(seconds) || seconds<0 || seconds<previous || seconds>172800)return NO;previous=seconds;
    }
    return [format isEqual:@"LRC"] ? [lines count]>0 : [lines count]==0;
}

@interface LMContentRequest ()
- (id)initWithCompletion:(LMAPICompletion)completion;
- (NSUInteger)beginStage;
- (BOOL)active;
- (void)attach:(NSOperation *)operation stage:(NSUInteger)stage;
- (void)finish:(id)result error:(NSError *)error;
@end
@implementation LMContentRequest
- (id)initWithCompletion:(LMAPICompletion)completion { if((self=[super init]))_completion=completion?Block_copy(completion):NULL;return self; }
- (BOOL)active { @synchronized(self){return !_cancelled && !_finished;} }
- (BOOL)isCancelled { @synchronized(self){return _cancelled;} }
- (NSUInteger)beginStage { NSOperation *old=nil;NSUInteger stage=0;@synchronized(self){if(!_cancelled && !_finished){stage=++_stage;old=_operation;_operation=nil;}}[old release];return stage; }
- (void)attach:(NSOperation *)operation stage:(NSUInteger)stage {
    BOOL reject;@synchronized(self){reject=!stage || stage!=_stage || _cancelled || _finished;if(!reject)_operation=[operation retain];}
    if(reject)[operation cancel];
}
- (void)finish:(id)result error:(NSError *)error {
    LMAPICompletion callback=NULL;NSOperation *operation=nil;
    @synchronized(self){if(_cancelled || _finished)return;_finished=YES;++_stage;callback=_completion;_completion=NULL;operation=_operation;_operation=nil;}
    [operation release];if(callback){callback([[result retain] autorelease],[[error retain] autorelease]);Block_release(callback);}
}
- (void)cancel { NSOperation *operation=nil;LMAPICompletion callback=NULL;@synchronized(self){if(_cancelled || _finished)return;_cancelled=YES;++_stage;operation=_operation;_operation=nil;callback=_completion;_completion=NULL;}[operation cancel];[operation release];if(callback)Block_release(callback); }
- (void)dealloc { [self cancel];[super dealloc]; }
@end

@interface LMContentClient ()
- (LMContentRequest *)lyricsForTrackID:(NSString *)trackID preferredFormat:(NSString *)preferred requireSync:(BOOL)requireSync completion:(LMAPICompletion)completion;
- (void)fetchLyricsForTrackID:(NSString *)trackID format:(NSString *)format account:(NSData *)account request:(LMContentRequest *)handle completion:(LMAPICompletion)completion;
@end
@implementation LMContentClient
- (id)init { return [self initWithCache:[LMDiskCache sharedCache]]; }
- (id)initWithCache:(LMDiskCache *)cache { if((self=[super init])){_diskCache=[cache retain];_observedDiskGeneration=cache.generation;}return self; }
+ (LMContentClient *)sharedClient { static LMContentClient *client = nil; @synchronized(self) { if (!client) client = [[self alloc] init]; } return client; }
- (void)purgePlayerCache {
    @synchronized(self) {
        ++_coverCacheGeneration; ++_lyricsCacheGeneration;
        [_cachedCoverURL release]; _cachedCoverURL = nil;
        [_cachedCoverData release]; _cachedCoverData = nil;
        [_cachedLyricsTrackID release]; _cachedLyricsTrackID = nil;
        [_cachedLyricsData release]; _cachedLyricsData = nil;
        [_lyricsAccountKey release]; _lyricsAccountKey = nil;
    }
}
- (void)dealloc { [self purgePlayerCache]; [_diskCache release]; [super dealloc]; }
- (LMContentRequest *)coverForURI:(NSString *)uri completion:(LMAPICompletion)completion {
    LMContentRequest *handle=[[[LMContentRequest alloc] initWithCompletion:completion] autorelease];
    NSError *error = nil; NSURL *url = [LMContentParser coverURLForURI:uri error:&error];
    if (!url) { [handle finish:nil error:error]; return handle; }
    @synchronized(self){if(_observedDiskGeneration!=_diskCache.generation){[self purgePlayerCache];_observedDiskGeneration=_diskCache.generation;}}
    NSString *key = [url absoluteString];
    NSString *diskKey=[LMDiskCache keyForKind:@"cover" identifier:key accountToken:nil];
    NSUInteger diskGeneration=_diskCache.generation;
    NSUInteger generation;
    NSData *cached = nil;
    @synchronized(self) {
        generation = ++_coverCacheGeneration;
        if ([_cachedCoverURL isEqual:key]) cached = [[_cachedCoverData retain] autorelease];
    }
    NSData *memory=cached;
    LMContentIO(^{
      if(![handle active])return;
      NSData *found=memory ?: [_diskCache dataForKey:diskKey maxBytes:2*1024*1024];
      LMContentMain(^{
       if(![handle active])return;
       if(found){[handle finish:found error:nil];return;}
    NSUInteger stage=[handle beginStage];
    NSOperation *operation=[LMHTTPTransport sendRequest:[NSURLRequest requestWithURL:url cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:30] completion:^(NSData *data, NSHTTPURLResponse *response, NSError *requestError) {
        if(![handle active])return;
        if (!requestError && response.statusCode >= 400) requestError = LMContentError(response.statusCode, @"The cover is unavailable.");
        if (!requestError && (![data isKindOfClass:[NSData class]] || ![data length] || [data length] > 2 * 1024 * 1024)) requestError = LMContentError(3, @"The cover is missing or too large.");

        if (!requestError) @synchronized(self) {
            if (generation == _coverCacheGeneration) {
                [_cachedCoverURL release]; _cachedCoverURL = [key copy];
                [_cachedCoverData release]; _cachedCoverData = [data copy];
            }
        }
        NSData *snapshot=[[data copy] autorelease];
        if(requestError){[handle finish:nil error:requestError];return;}
        LMContentIO(^{
          @synchronized(handle){@synchronized(self){if([handle active] && generation==_coverCacheGeneration)[_diskCache storeData:snapshot forKey:diskKey generation:diskGeneration];}}
          LMContentMain(^{if([handle active])[handle finish:snapshot error:nil];});
        });
    }];
    [handle attach:operation stage:stage];
      });
    });
    return handle;
}
- (LMContentRequest *)lyricsForTrack:(NSDictionary *)track completion:(LMAPICompletion)completion {
    id identifier=[track isKindOfClass:[NSDictionary class]] ? [track objectForKey:@"id"] : nil;
    NSString *number=[identifier isKindOfClass:[NSString class]] ? identifier : ([identifier isKindOfClass:[NSNumber class]] ? [identifier stringValue] : nil);
    id info=[track isKindOfClass:[NSDictionary class]] ? [track objectForKey:@"lyricsInfo"] : nil;
    id sync=[info isKindOfClass:[NSDictionary class]] ? [info objectForKey:@"hasAvailableSyncLyrics"] : nil;
    return [self lyricsForTrackID:number preferredFormat:[LMContentParser preferredLyricsFormatForTrack:track] requireSync:sync==[NSNumber numberWithBool:YES] completion:completion];
}
- (LMContentRequest *)lyricsForTrackID:(NSString *)trackID completion:(LMAPICompletion)completion {
    return [self lyricsForTrackID:trackID preferredFormat:@"LRC" requireSync:NO completion:completion];
}
- (LMContentRequest *)lyricsForTrackID:(NSString *)trackID preferredFormat:(NSString *)preferred requireSync:(BOOL)requireSync completion:(LMAPICompletion)completion {
    LMContentRequest *handle=[[[LMContentRequest alloc] initWithCompletion:completion] autorelease];
    NSString *number = LMTrackNumber(trackID);
    if (!number) { [handle finish:nil error:LMContentError(1, @"Invalid track identifier.")]; return handle; }
    @synchronized(self){if(_observedDiskGeneration!=_diskCache.generation){[self purgePlayerCache];_observedDiskGeneration=_diskCache.generation;}}
    NSString *cacheKey=[NSString stringWithFormat:@"%@|%@",number,preferred];
    NSData *account = LMContentAccountKey();
    NSString *diskKey=[LMDiskCache keyForKind:@"lyrics" identifier:cacheKey accountToken:[LMCredentials token]];
    NSUInteger diskGeneration=_diskCache.generation;
    NSData *cached = nil;
    NSUInteger generation;
    @synchronized(self) {
        if (![_lyricsAccountKey isEqual:account]) {
            [_cachedLyricsTrackID release]; _cachedLyricsTrackID = nil;
            [_cachedLyricsData release]; _cachedLyricsData = nil;
            [_lyricsAccountKey release]; _lyricsAccountKey = [account copy];
        }
        generation = ++_lyricsCacheGeneration;
        if (account && [_cachedLyricsTrackID isEqual:cacheKey]) cached = [[_cachedLyricsData retain] autorelease];
    }
    if (!account) { [handle finish:nil error:LMContentError(401, @"An OAuth token is required to retrieve lyrics.")]; return handle; }
    NSData *memory=cached;
    LMContentIO(^{
      if(![handle active])return;
      NSData *cached=memory ?: [_diskCache dataForKey:diskKey maxBytes:2*1024*1024];
      id lyrics=cached ? [NSPropertyListSerialization propertyListWithData:cached options:NSPropertyListImmutable format:NULL error:NULL] : nil;
      if(!LMValidCachedLyrics(lyrics))lyrics=nil;
      LMContentMain(^{
       if(![handle active])return;
       if(!LMContentSameAccount(account)){[handle finish:nil error:LMContentAccountChanged()];return;}
    if(lyrics && (!requireSync || [[lyrics objectForKey:@"format"] isEqual:@"LRC"])) {
        [handle finish:lyrics error:nil];return;
    }
    [self fetchLyricsForTrackID:number format:preferred account:account request:handle completion:^(id result, NSError *error) {
        if(![handle active])return;
        if (!LMContentSameAccount(account)) { [handle finish:nil error:LMContentAccountChanged()]; return; }
        if (!error && [result isKindOfClass:[NSDictionary class]]) {
            NSData *serialized = [NSPropertyListSerialization dataWithPropertyList:result format:NSPropertyListBinaryFormat_v1_0 options:0 error:NULL];
            if ([serialized length] && [serialized length] <= 2 * 1024 * 1024) LMContentIO(^{
              @synchronized(handle){@synchronized(self){if(![handle isCancelled] && generation==_lyricsCacheGeneration && LMContentSameAccount(account))[_diskCache storeData:serialized forKey:diskKey generation:diskGeneration];}}
            });
            if ([serialized length] && [serialized length] <= 2 * 1024 * 1024) @synchronized(self) {
                if (generation == _lyricsCacheGeneration && [_lyricsAccountKey isEqual:account]) {
                    [_cachedLyricsTrackID release]; _cachedLyricsTrackID = [cacheKey copy];
                    [_cachedLyricsData release]; _cachedLyricsData = [serialized copy];
                }
            }
        }
        [handle finish:result error:error];
    }];
      });
    });
    return handle;
}
- (void)fetchLyricsForTrackID:(NSString *)trackID format:(NSString *)format account:(NSData *)account request:(LMContentRequest *)handle completion:(LMAPICompletion)completion {
    if(![handle active])return;
    if (!LMContentSameAccount(account)) { if (completion) completion(nil, LMContentAccountChanged()); return; }
    NSString *token = [LMCredentials token];
    if (![token isKindOfClass:[NSString class]] || ![token length]) { if (completion) completion(nil, LMContentError(401, @"An OAuth token is required to retrieve lyrics.")); return; }
    if (![account isEqual:LMContentAccountKeyForToken(token)]) { if (completion) completion(nil, LMContentAccountChanged()); return; }
    unsigned long long stamp = (unsigned long long)time(NULL);
    NSString *sign = [LMContentParser lyricsSignatureForTrackID:trackID timestamp:stamp];
    NSString *address = [NSString stringWithFormat:@"https://api.music.yandex.net/tracks/%@/lyrics?format=%@&timeStamp=%llu&sign=%@", trackID, format, stamp, LMContentEscape(sign)];
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:address] cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:30];
    [request setValue:[@"OAuth " stringByAppendingString:token] forHTTPHeaderField:@"Authorization"];
    /* This public client marker is paired with the Android signing protocol
     * used by MarshalX's default request headers; never copy it to the CDN. */
    [request setValue:@"YandexMusicAndroid/24023621" forHTTPHeaderField:@"X-Yandex-Music-Client"];
    [request setValue:@"application/json" forHTTPHeaderField:@"Accept"];
    NSUInteger stage=[handle beginStage];
    NSOperation *operation=[LMHTTPTransport sendRequest:request completion:^(NSData *data, NSHTTPURLResponse *response, NSError *requestError) {
        if(![handle active])return;
        if (!LMContentSameAccount(account)) { if (completion) completion(nil, LMContentAccountChanged()); return; }
        NSError *error = LMLyricsRequestError(response, requestError, NO); id json = nil;
        if(!error)error=LMLyricsBodyError(data,response,YES);
        if(!error) {
            @try {json=[NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];}
            @catch(NSException *exception){(void)exception;json=nil;}
            if(!json)error=LMContentError(4,@"Lyrics metadata is not valid JSON.");
        }
        if (!error && ![json isKindOfClass:[NSDictionary class]]) error = LMContentError(4, @"Invalid lyrics server response.");
        id result = [json isKindOfClass:[NSDictionary class]] ? [json objectForKey:@"result"] : nil;
        id apiError = [json isKindOfClass:[NSDictionary class]] ? [json objectForKey:@"error"] : nil;
        if (!error && apiError) {
            NSString *name = [apiError isKindOfClass:[NSDictionary class]] ? [apiError objectForKey:@"name"] : nil;
            if ([apiError isKindOfClass:[NSString class]]) name = apiError;
            BOOL missing = [name isEqual:@"not-found"] || [name isEqual:@"lyrics-not-found"];
            error = missing ? LMContentError(404, @"Lyrics are unavailable for this track.") :
                LMContentError(4, @"The lyrics service returned an error. Try again later.");
        }
        if (!error && (!result || result == [NSNull null])) error = LMContentError(404, @"No lyrics are available for this track.");
        if (error) {
            if ([format isEqual:@"LRC"] && [error code] == 404) [self fetchLyricsForTrackID:trackID format:@"TEXT" account:account request:handle completion:completion];
            else if (completion) completion(nil, LMLyricsFailureContext(error,@"metadata",format,response));
            return;
        }
        id download = [result isKindOfClass:[NSDictionary class]] ? [result objectForKey:@"downloadUrl"] : nil;
        if (![download isKindOfClass:[NSString class]] || ![download length]) {
            if ([format isEqual:@"LRC"]) [self fetchLyricsForTrackID:trackID format:@"TEXT" account:account request:handle completion:completion];
            else if (completion) completion(nil, LMContentError(404, @"No lyrics are available for this track.")); return;
        }
        NSError *urlError=nil;
        NSURL *url = [LMContentParser lyricsResourceURLForString:download error:&urlError];
        if (!url) { if (completion) completion(nil, LMLyricsFailureContext(urlError,@"metadata",format,response)); return; }
        NSUInteger resourceStage=[handle beginStage];
        NSOperation *resourceOperation=[LMHTTPTransport sendRequest:[NSURLRequest requestWithURL:url cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:30] completion:^(NSData *body, NSHTTPURLResponse *downloadResponse, NSError *downloadError) {
            if(![handle active])return;
            if (!LMContentSameAccount(account)) { if (completion) completion(nil, LMContentAccountChanged()); return; }
            downloadError = LMLyricsRequestError(downloadResponse, downloadError, YES);
            if (downloadError) {
                if ([format isEqual:@"LRC"] && [downloadError code] == 404) [self fetchLyricsForTrackID:trackID format:@"TEXT" account:account request:handle completion:completion];
                else if (completion) completion(nil, LMLyricsFailureContext(downloadError,@"download",format,downloadResponse)); return;
            }
            NSError *parseError = LMLyricsBodyError(body,downloadResponse,NO);
            if(parseError){
                if([format isEqual:@"LRC"] && parseError.code==404)[self fetchLyricsForTrackID:trackID format:@"TEXT" account:account request:handle completion:completion];
                else if(completion)completion(nil,LMLyricsFailureContext(parseError,@"download",format,downloadResponse));
                return;
            }
            NSString *text = [body length] <= 1024 * 1024 ? [[[NSString alloc] initWithData:body encoding:NSUTF8StringEncoding] autorelease] : nil;
            NSDictionary *lyrics = [LMContentParser parseLyrics:text format:format error:&parseError];
            if (!lyrics && [format isEqual:@"LRC"] && [parseError code] == 404) [self fetchLyricsForTrackID:trackID format:@"TEXT" account:account request:handle completion:completion];
            else if (completion) completion(lyrics, LMLyricsFailureContext(parseError,@"decode",format,downloadResponse));
        }];
        [handle attach:resourceOperation stage:resourceStage];
    }];
    [handle attach:operation stage:stage];
}
@end
