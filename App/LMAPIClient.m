#import "LMAPIClient.h"
#import "LMSearchJSON.h"
#import "LMSearchResults.h"
#import "LMCredentials.h"
#import "LMHTTPTransport.h"
#import "LMTransportRules.h"
#import "LMDiagnosticReport.h"
#import <CommonCrypto/CommonDigest.h>
#import <dispatch/dispatch.h>
#include <Block.h>

static NSError *LMError(NSInteger code, NSString *message) {
    return [NSError errorWithDomain:@"LocalMusic.API" code:code userInfo:
        [NSDictionary dictionaryWithObject:message forKey:NSLocalizedDescriptionKey]];
}

/* Search-only response classification. Never include response text or header
 * parameters in an error: the visible evidence is a bounded MIME token and
 * format category, status and numeric byte count. */
static NSError *LMSearchResponseError(NSData *data, NSHTTPURLResponse *response) {
    NSString *mime=nil;
    for(id key in [response allHeaderFields]) {
        if([key isKindOfClass:[NSString class]] && [key caseInsensitiveCompare:@"Content-Type"]==NSOrderedSame) {
            id value=[[response allHeaderFields] objectForKey:key];
            if([value isKindOfClass:[NSString class]])mime=[[[value componentsSeparatedByString:@";"] objectAtIndex:0] lowercaseString];
            break;
        }
    }
    mime=[mime stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if(mime.length>80)mime=@"invalid";
    for(NSUInteger i=0;i<mime.length;i++) {
        unichar c=[mime characterAtIndex:i];
        if(!((c>='a'&&c<='z') || (c>='0'&&c<='9') || c=='/' || c=='+' || c=='-' || c=='.' || c=='_' || c=='!')) {mime=@"invalid";break;}
    }
    const unsigned char *bytes=[data bytes];NSUInteger size=[data length],at=0;
    if(size>=3 && bytes[0]==0xef && bytes[1]==0xbb && bytes[2]==0xbf)at=3;
    while(at<size && (bytes[at]==' ' || bytes[at]=='\r' || bytes[at]=='\n' || bytes[at]=='\t'))at++;
    BOOL prefix=at<size && (bytes[at]=='{' || bytes[at]=='[');
    NSString *format=at==size?@"empty":prefix?@"JSON":bytes[at]=='<'?@"HTML/XML":@"other";
    BOOL declared=[mime isEqual:@"application/json"] || ([mime hasPrefix:@"application/"] && [mime hasSuffix:@"+json"]);
    BOOL generic=!mime.length || [mime isEqual:@"application/octet-stream"];
    if(prefix && (declared || generic))return nil;
    NSString *visibleMime=mime.length?mime:@"missing";
    NSString *message=[NSString stringWithFormat:@"Search returned a non-JSON response (HTTP %ld, Content-Type %@, format %@).",(long)[response statusCode],visibleMime,format];
    return [NSError errorWithDomain:@"LocalMusic.API" code:18 userInfo:[NSDictionary dictionaryWithObjectsAndKeys:message,NSLocalizedDescriptionKey,visibleMime,@"contentType",format,@"format",[NSNumber numberWithInteger:[response statusCode]],@"httpStatus",[NSNumber numberWithUnsignedInteger:size],@"bytes",nil]];
}

static NSString *LMEscape(NSString *value) {
    if (![value isKindOfClass:[NSString class]]) return @"";
    NSData *data = [value dataUsingEncoding:NSUTF8StringEncoding];
    NSMutableString *escaped = [NSMutableString string];
    const unsigned char *bytes = [data bytes];
    for (NSUInteger i = 0; i < [data length]; i++) {
        unsigned char c = bytes[i];
        if ((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
            (c >= '0' && c <= '9') || c == '-' || c == '.' || c == '_' || c == '~') [escaped appendFormat:@"%c", c];
        else [escaped appendFormat:@"%%%02X", c];
    }
    return escaped;
}

/* Search is parsed on the main queue. Bound its JSON structure before
 * Foundation allocates a recursive object graph on a memory-limited device. */
static BOOL LMSearchJSONWithinLimits(NSData *data) {
    if (![data isKindOfClass:[NSData class]] || [data length] > 1024 * 1024) return NO;
    const unsigned char *bytes = [data bytes];
    NSUInteger depth = 0; BOOL quoted = NO, escaped = NO;
    for (NSUInteger i = 0; i < [data length]; i++) {
        unsigned char c = bytes[i];
        /* API JSON is UTF-8; raw NUL is invalid there and would let UTF-16/32
         * syntax evade this byte-oriented nesting check. */
        if (!c) return NO;
        if (quoted) {
            if (escaped) escaped = NO;
            else if (c == '\\') escaped = YES;
            else if (c == '"') quoted = NO;
        } else if (c == '"') quoted = YES;
        else if (c == '{' || c == '[') { if (++depth > 64) return NO; }
        else if (c == '}' || c == ']') { if (!depth) return NO; depth--; }
    }
    return !quoted && depth == 0;
}

/* Batch track IDs are positive decimal identifiers, independent of whether
 * Foundation decoded a JSON number or a string. Preserve arbitrary precision. */
static NSString *LMBatchTrackID(id value) {
    if ([value isKindOfClass:[NSNumber class]] &&
        (value == [NSNumber numberWithBool:YES] || value == [NSNumber numberWithBool:NO])) return nil;
    NSString *text = [value isKindOfClass:[NSString class]] ? value :
        ([value isKindOfClass:[NSNumber class]] ? [value stringValue] : nil);
    if (![text length] || [text length] > 20) return nil;
    for (NSUInteger i = 0; i < [text length]; i++) {
        unichar c = [text characterAtIndex:i]; if (c < '0' || c > '9') return nil;
    }
    NSUInteger first = 0;
    while (first + 1 < [text length] && [text characterAtIndex:first] == '0') first++;
    NSString *number = [text substringFromIndex:first];
    return [number isEqualToString:@"0"] ? nil : number;
}

static BOOL LMValidURL(NSURL *url, BOOL authenticated) {
    if (!url || ![[[url scheme] lowercaseString] isEqualToString:@"https"] ||
        [url user] || [url password] || ([url port] && [[url port] integerValue] != 443)) return NO;
    const char *host = [[[url host] lowercaseString] UTF8String];
    return authenticated ? LMTransportAPIHostAllowed(host) : LMTransportMediaHostAllowed(host);
}

/* The independent TLS transport never follows redirects and has no cookie jar.
 * API credentials are constructed only after validating the exact API origin. */
@interface LMAPIRequest ()
- (id)initWithCompletion:(LMAPICompletion)completion;
- (id)initWithCompletion:(LMAPICompletion)completion playback:(BOOL)playback;
- (BOOL)isPlayback;
- (NSUInteger)beginStage;
- (void)attachOperation:(NSOperation *)operation stage:(NSUInteger)stage;
- (BOOL)completeStage:(NSUInteger)stage;
- (void)finishResult:(id)result error:(NSError *)error;
@end
@implementation LMAPIRequest
- (id)initWithCompletion:(LMAPICompletion)completion {
    return [self initWithCompletion:completion playback:NO];
}
- (id)initWithCompletion:(LMAPICompletion)completion playback:(BOOL)playback {
    if ((self = [super init])) { _completion = completion ? Block_copy(completion) : NULL; _playback = playback; }
    return self;
}
- (BOOL)isPlayback { return _playback; }
- (BOOL)isCancelled { @synchronized(self) { return _cancelled; } }
- (NSUInteger)beginStage {
    @synchronized(self) { return _cancelled || _finished ? 0 : ++_stage; }
}
- (void)attachOperation:(NSOperation *)operation stage:(NSUInteger)stage {
    BOOL reject = NO;
    @synchronized(self) {
        reject = _cancelled || _finished || stage != _stage;
        if (!reject) { [_operation release]; _operation = [operation retain]; }
    }
    if (reject) [operation cancel];
}
- (BOOL)completeStage:(NSUInteger)stage {
    @synchronized(self) {
        if (_cancelled || _finished || stage != _stage) return NO;
        ++_stage; /* Invalidate synchronous callbacks before sendRequest returns. */
        [_operation release]; _operation = nil;
        return YES;
    }
}
- (void)finishResult:(id)result error:(NSError *)error {
    LMAPICompletion callback = NULL; NSOperation *operation = nil;
    @synchronized(self) {
        if (_cancelled || _finished) return;
        _finished = YES;
        callback = _completion; _completion = NULL;
        operation = _operation; _operation = nil;
    }
    [operation release];
    if (callback) { callback(result, error); Block_release(callback); }
}
- (void)cancel {
    LMAPICompletion callback = NULL; NSOperation *operation = nil;
    @synchronized(self) {
        if (_cancelled || _finished) return;
        _cancelled = YES; _finished = YES; ++_stage;
        callback = _completion; _completion = NULL;
        operation = _operation; _operation = nil;
    }
    /* Detach first: cancellation may synchronously deliver an old callback. */
    [operation cancel]; [operation release];
    if (callback) Block_release(callback);
}
- (void)dealloc {
    [_operation cancel]; [_operation release];
    if (_completion) Block_release(_completion);
    [super dealloc];
}
@end

@interface LMRequest : NSObject
+ (void)startURL:(NSURL *)url authenticated:(BOOL)authenticated json:(BOOL)json completion:(LMAPICompletion)completion;
+ (void)startURL:(NSURL *)url authenticated:(BOOL)authenticated json:(BOOL)json request:(LMAPIRequest *)handle completion:(LMAPICompletion)completion;
+ (void)startURL:(NSURL *)url authenticated:(BOOL)authenticated json:(BOOL)json formBody:(NSData *)body request:(LMAPIRequest *)handle completion:(LMAPICompletion)completion;
@end
@implementation LMRequest
+ (void)startURL:(NSURL *)url authenticated:(BOOL)authenticated json:(BOOL)json completion:(LMAPICompletion)completion {
    LMAPIRequest *handle = [[[LMAPIRequest alloc] init] autorelease];
    [self startURL:url authenticated:authenticated json:json request:handle completion:completion];
}
+ (void)startURL:(NSURL *)url authenticated:(BOOL)authenticated json:(BOOL)json request:(LMAPIRequest *)handle completion:(LMAPICompletion)completion {
    [self startURL:url authenticated:authenticated json:json formBody:nil request:handle completion:completion];
}
+ (void)startURL:(NSURL *)url authenticated:(BOOL)authenticated json:(BOOL)json formBody:(NSData *)body request:(LMAPIRequest *)handle completion:(LMAPICompletion)completion {
    BOOL search = authenticated && [[url path] isEqualToString:@"/search"];
    if (search) [LMDiagnosticReport recordSearchPhase:@"request-scheduled" bytes:0 items:0];
    dispatch_async(dispatch_get_main_queue(), ^{
        NSUInteger stage = [handle beginStage];
        if (!stage) return;
        if (search) [LMDiagnosticReport recordSearchPhase:@"request-start" bytes:0 items:0];
        if (!LMValidURL(url, authenticated)) { if ([handle completeStage:stage] && completion) completion(nil, LMError(1, @"An unsafe request address was rejected.")); return; }
        NSString *token = authenticated ? [LMCredentials token] : nil;
        if (authenticated && ![token length]) { if ([handle completeStage:stage] && completion) completion(nil, LMError(2, @"Add an OAuth token first.")); return; }
        NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url];
        if (body) {
            [request setHTTPMethod:@"POST"]; [request setHTTPBody:body];
            [request setValue:@"application/x-www-form-urlencoded" forHTTPHeaderField:@"Content-Type"];
        }
        [request setValue:json ? @"application/json" : @"application/xml,text/xml" forHTTPHeaderField:@"Accept"];
        if (authenticated) [request setValue:[@"OAuth " stringByAppendingString:token] forHTTPHeaderField:@"Authorization"];
        /* Internal scheduling metadata, never an HTTP header. Only stream
         * resolution composites get the bounded reserved transport queue. */
        if ([handle isPlayback]) [NSURLProtocol setProperty:[NSNumber numberWithBool:YES] forKey:@"LocalMusic.PlaybackPreparation" inRequest:request];
        NSOperation *operation = [LMHTTPTransport sendRequest:request completion:^(NSData *data, NSHTTPURLResponse *response, NSError *error) {
            if (![handle completeStage:stage]) return;
            if (search) [LMDiagnosticReport recordSearchPhase:@"response-received" bytes:[data length] items:0];
            if (error && search) [LMDiagnosticReport recordSearchPhase:@"request-error" bytes:[data length] items:0];
            if (error) { if (completion) completion(nil, error); return; }
            if (!json) { if (completion) completion(data, nil); return; }
            if (search) { NSError *formatError=LMSearchResponseError(data,response); if (formatError) { if(completion)completion(nil,formatError); return; } }
            if (search) [LMDiagnosticReport recordSearchPhase:@"json-parse-start" bytes:[data length] items:0];
            if (search && !LMSearchJSONWithinLimits(data)) {
                if (completion) completion(nil, LMError(17, @"The search response is too large, too deeply nested or malformed.")); return;
            }
            BOOL searchJSON = authenticated && [[url path] isEqualToString:@"/search"];
            NSError *decodeError = nil;
            if (searchJSON) [LMDiagnosticReport recordSearchPhase:@"json-check-passed" bytes:[data length] items:0];
            id envelope = searchJSON ? [LMSearchJSON parseData:data error:&decodeError] : [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
            if (decodeError) { if (completion) completion(nil, decodeError); return; }
            if (search) [LMDiagnosticReport recordSearchPhase:@"json-parsed" bytes:[data length] items:0];
            if (![envelope isKindOfClass:[NSDictionary class]]) { if (completion) completion(nil, LMError(6, @"The server returned unsupported JSON.")); return; }
            if ([envelope objectForKey:@"error"]) { if (completion) completion(nil, LMError(7, @"Yandex returned an API error. Check your access permissions and subscription.")); return; }
            id result = [envelope objectForKey:@"result"];
            if (!result || result == [NSNull null]) { if (completion) completion(nil, LMError(8, @"The API response contains no result.")); return; }
            if (completion) completion(result, nil);
        }];
        [handle attachOperation:operation stage:stage];
    });
}
@end

@interface LMDownloadXML : NSObject <NSXMLParserDelegate> {
    NSMutableDictionary *_fields;
    NSMutableString *_text;
    NSString *_element;
    NSUInteger _depth;
    BOOL _invalid;
}
- (NSURL *)streamURLFromData:(NSData *)data error:(NSError **)error;
@end

@implementation LMDownloadXML
- (NSURL *)streamURLFromData:(NSData *)data error:(NSError **)error {
    if (![data isKindOfClass:[NSData class]] || [data length] > 1024 * 1024) {
        if (error) *error = LMError(9, @"The download response is missing or too large."); return nil;
    }
    _fields = [[NSMutableDictionary alloc] init];
    /* The CDN supports flat JSON as well as XML. Timestamp is an opaque hex
     * string: preserve its leading zeroes and case in the signed URL. */
    id json = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
    BOOL parsed = [json isKindOfClass:[NSDictionary class]];
    if (parsed) [_fields addEntriesFromDictionary:json];
    else {
        NSXMLParser *parser = [[[NSXMLParser alloc] initWithData:data] autorelease];
        parser.delegate = self;
        [parser setShouldResolveExternalEntities:NO];
        parsed = [parser parse];
    }
    NSArray *keys = [NSArray arrayWithObjects:@"host", @"path", @"ts", @"s", nil];
    for (NSString *key in keys) {
        id field = [_fields objectForKey:key];
        if (![field isKindOfClass:[NSString class]] || ![field length] || [field length] > 16384) {
            if (error) *error = LMError(9, [NSString stringWithFormat:@"Invalid audio metadata field: %@.", key]); return nil;
        }
    }
    NSString *host = [_fields objectForKey:@"host"], *path = [_fields objectForKey:@"path"];
    NSString *timestamp = [_fields objectForKey:@"ts"], *salt = [_fields objectForKey:@"s"];
    NSCharacterSet *pathControls = [NSCharacterSet controlCharacterSet];
    if (!parsed || _invalid || [host length] > 253 || ![path hasPrefix:@"/"] || [timestamp length] > 64 ||
        [host rangeOfCharacterFromSet:[[NSCharacterSet characterSetWithCharactersInString:@"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-"] invertedSet]].location != NSNotFound ||
        [timestamp rangeOfCharacterFromSet:[[NSCharacterSet characterSetWithCharactersInString:@"0123456789abcdefABCDEF"] invertedSet]].location != NSNotFound ||
        [path rangeOfCharacterFromSet:pathControls].location != NSNotFound ||
        [path rangeOfCharacterFromSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]].location != NSNotFound ||
        [path rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@"#\\"]].location != NSNotFound) {
        if (error) *error = LMError(9, @"Unsupported download response format."); return nil;
    }
    /* Legacy MP3 URL construction independently implemented from the documented
     * algorithm in MarshalX/yandex-music-api/yandex_music/download_info.py.
     * This public protocol salt is not an OAuth token or app credential. */
    NSString *input = [NSString stringWithFormat:@"XGRlBW9FXlekgbPrRHuSiA%@%@", [path substringFromIndex:1], salt];
    NSData *bytes = [input dataUsingEncoding:NSUTF8StringEncoding];
    unsigned char digest[CC_MD5_DIGEST_LENGTH];
    CC_MD5([bytes bytes], (CC_LONG)[bytes length], digest);
    NSMutableString *signature = [NSMutableString string];
    for (NSUInteger i = 0; i < CC_MD5_DIGEST_LENGTH; i++) [signature appendFormat:@"%02x", digest[i]];
    NSURL *url = [NSURL URLWithString:[NSString stringWithFormat:@"https://%@/get-mp3/%@/%@%@", host, signature, timestamp, path]];
    if (!LMValidURL(url, NO)) { if (error) *error = LMError(10, @"An unknown audio server was rejected."); return nil; }
    return url;
}
- (void)parser:(NSXMLParser *)parser didStartElement:(NSString *)name namespaceURI:(NSString *)uri qualifiedName:(NSString *)qualified attributes:(NSDictionary *)attributes {
    _depth++;
    if (_depth > 16) { _invalid = YES; [parser abortParsing]; return; }
    if ([[NSArray arrayWithObjects:@"host", @"path", @"ts", @"s", nil] containsObject:name]) {
        if (_element || [_fields objectForKey:name]) { _invalid = YES; [parser abortParsing]; return; }
        _element = [name copy]; _text = [[NSMutableString alloc] init];
    }
}
- (void)parser:(NSXMLParser *)parser foundCharacters:(NSString *)text {
    if (!_element) return;
    if ([_text length] + [text length] > 16384) { _invalid = YES; [parser abortParsing]; return; }
    [_text appendString:text];
}
- (void)parser:(NSXMLParser *)parser didEndElement:(NSString *)name namespaceURI:(NSString *)uri qualifiedName:(NSString *)qualified {
    if ([_element isEqualToString:name]) {
        [_fields setObject:_text forKey:_element]; [_text release]; _text = nil; [_element release]; _element = nil;
    }
    if (_depth) _depth--;
}
- (void)dealloc { [_fields release]; [_text release]; [_element release]; [super dealloc]; }
@end

@implementation LMAPIClient
+ (BOOL)isAllowedMediaURL:(NSURL *)url { return LMValidURL(url, NO); }
+ (LMAPIClient *)sharedClient {
    static LMAPIClient *client = nil;
    @synchronized(self) { if (!client) client = [[self alloc] init]; }
    return client;
}
- (void)requestPath:(NSString *)path completion:(LMAPICompletion)completion {
    NSURL *url = [NSURL URLWithString:[@"https://api.music.yandex.net" stringByAppendingString:path]];
    [LMRequest startURL:url authenticated:YES json:YES completion:completion];
}
- (void)accountStatusWithCompletion:(LMAPICompletion)completion { [self requestPath:@"/account/status" completion:completion]; }
- (void)searchText:(NSString *)text type:(NSString *)type completion:(LMAPICompletion)completion {
    NSArray *allowed = [NSArray arrayWithObjects:@"tracks", @"artists", @"albums", @"playlists", nil];
    if (![allowed containsObject:type] || ![text isKindOfClass:[NSString class]] || ![text length]) {
        dispatch_async(dispatch_get_main_queue(), ^{ if (completion) completion(nil, LMError(11, @"Enter a search query.")); }); return;
    }
    NSString *apiType = [[NSDictionary dictionaryWithObjectsAndKeys:@"track", @"tracks", @"artist", @"artists", @"album", @"albums", @"playlist", @"playlists", nil] objectForKey:type];
    [self requestPath:[NSString stringWithFormat:@"/search?text=%@&type=%@&page=0&playlist-in-best=true", LMEscape(text), apiType] completion:^(id result,NSError *error) {
        if (error) { if (completion) completion(nil,error); return; }
        NSError *normalizationError=nil;
        NSDictionary *normalized=[LMSearchResults normalizedResult:result type:type error:&normalizationError];
        if (completion) completion(normalized,normalizationError);
    }];
}
- (LMAPIRequest *)setTrackID:(NSString *)trackID liked:(BOOL)liked forUserID:(NSString *)userID completion:(LMAPICompletion)completion {
    LMAPIRequest *handle = [[[LMAPIRequest alloc] initWithCompletion:completion] autorelease];
    NSString *track = LMBatchTrackID(trackID), *user = LMBatchTrackID(userID);
    if (!track || !user) {
        dispatch_async(dispatch_get_main_queue(), ^{ [handle finishResult:nil error:LMError(15, @"Invalid track or account identifier.")]; }); return handle;
    }
    NSURL *url = [NSURL URLWithString:[NSString stringWithFormat:@"https://api.music.yandex.net/users/%@/likes/tracks/%@", user, liked ? @"add-multiple" : @"remove"]];
    NSData *body = [[@"track-ids=" stringByAppendingString:track] dataUsingEncoding:NSUTF8StringEncoding];
    [LMRequest startURL:url authenticated:YES json:YES formBody:body request:handle completion:^(id result, NSError *error) {
        if (error) { [handle finishResult:nil error:error]; return; }
        id revision = [result isKindOfClass:[NSDictionary class]] ? [result objectForKey:@"revision"] : nil;
        NSString *digits = [revision isKindOfClass:[NSNumber class]] ? [revision stringValue] : nil;
        BOOL valid = [digits length] && [digits length] <= 20 && revision != [NSNumber numberWithBool:YES] && revision != [NSNumber numberWithBool:NO] &&
            [digits rangeOfCharacterFromSet:[[NSCharacterSet characterSetWithCharactersInString:@"0123456789"] invertedSet]].location == NSNotFound;
        [handle finishResult:valid ? [NSNumber numberWithBool:YES] : nil error:valid ? nil : LMError(16, @"The server did not confirm the Like update.")];
    }];
    return handle;
}
- (void)likedAlbumsForUserID:(NSString *)userID completion:(LMAPICompletion)completion {
    NSString *user = LMBatchTrackID(userID);
    if (!user) { dispatch_async(dispatch_get_main_queue(), ^{ if (completion) completion(nil, LMError(15, @"Invalid account identifier.")); }); return; }
    [self requestPath:[NSString stringWithFormat:@"/users/%@/likes/albums?rich=True", user] completion:^(id result, NSError *error) {
        if (error) { if (completion) completion(nil, error); return; }
        if (![result isKindOfClass:[NSArray class]]) { if (completion) completion(nil, LMError(14, @"The server returned an invalid album list.")); return; }
        NSMutableArray *albums = [NSMutableArray array]; NSMutableSet *seen = [NSMutableSet set];
        for (id wrapper in result) {
            id album = [wrapper isKindOfClass:[NSDictionary class]] ? [wrapper objectForKey:@"album"] : nil;
            NSString *identifier = [album isKindOfClass:[NSDictionary class]] ? LMBatchTrackID([album objectForKey:@"id"]) : nil;
            if (!identifier || [seen containsObject:identifier]) continue;
            [seen addObject:identifier]; [albums addObject:album];
        }
        if (completion) completion(albums, nil);
    }];
}
- (void)likedTracksForUserID:(NSString *)userID completion:(LMAPICompletion)completion {
    [self requestPath:[NSString stringWithFormat:@"/users/%@/likes/tracks", LMEscape(userID)] completion:completion];
}
- (void)tracksForIDs:(NSArray *)trackIDs completion:(LMAPICompletion)completion {
    NSMutableArray *ids = [NSMutableArray array];
    if ([trackIDs isKindOfClass:[NSArray class]] && [trackIDs count] <= 100) {
        for (id item in trackIDs) {
            NSString *identifier = LMBatchTrackID(item);
            if (identifier && ![ids containsObject:identifier]) [ids addObject:identifier];
        }
    }
    if (![ids count]) {
        dispatch_async(dispatch_get_main_queue(), ^{ if (completion) completion(nil, LMError(12, @"Each request must contain between 1 and 100 tracks.")); }); return;
    }
    [self requestPath:[NSString stringWithFormat:@"/tracks?track-ids=%@", LMEscape([ids componentsJoinedByString:@","])] completion:^(id result, NSError *error) {
        if (error) { if (completion) completion(nil, error); return; }
        if (![result isKindOfClass:[NSArray class]]) {
            if (completion) completion(nil, LMError(14, @"The server returned an invalid track list.")); return;
        }
        NSMutableDictionary *matching = [NSMutableDictionary dictionary];
        for (id track in result) {
            if (![track isKindOfClass:[NSDictionary class]]) continue;
            NSString *identifier = LMBatchTrackID([track objectForKey:@"id"]);
            id available = [track objectForKey:@"available"];
            if (!identifier || ![ids containsObject:identifier] || [matching objectForKey:identifier] ||
                [track objectForKey:@"error"] ||
                (available && (![available isKindOfClass:[NSNumber class]] || ![available boolValue]))) continue;
            [matching setObject:track forKey:identifier];
        }
        NSMutableArray *ordered = [NSMutableArray array];
        for (NSString *identifier in ids) {
            id track = [matching objectForKey:identifier]; if (track) [ordered addObject:track];
        }
        if (completion) completion(ordered, nil);
    }];
}
- (void)playlistsForUserID:(NSString *)userID completion:(LMAPICompletion)completion {
    [self requestPath:[NSString stringWithFormat:@"/users/%@/playlists/list", LMEscape(userID)] completion:completion];
}
- (void)playlistForUserID:(NSString *)userID kind:(NSString *)kind completion:(LMAPICompletion)completion {
    [self requestPath:[NSString stringWithFormat:@"/users/%@/playlists/%@", LMEscape(userID), LMEscape(kind)] completion:completion];
}
- (LMAPIRequest *)streamURLForTrackID:(NSString *)trackID completion:(LMAPICompletion)completion {
    LMAPIRequest *handle = [[[LMAPIRequest alloc] initWithCompletion:completion playback:YES] autorelease];
    NSURL *apiURL = [NSURL URLWithString:[NSString stringWithFormat:@"https://api.music.yandex.net/tracks/%@/download-info?can_use_streaming=false", LMEscape(trackID)]];
    [LMRequest startURL:apiURL authenticated:YES json:YES request:handle completion:^(id result, NSError *error) {
        if (error) { [handle finishResult:nil error:error]; return; }
        NSDictionary *selected = nil;
        if ([result isKindOfClass:[NSArray class]]) for (id item in result) {
            if (![item isKindOfClass:[NSDictionary class]] || ![[item objectForKey:@"codec"] isEqual:@"mp3"]) continue;
            id bitrate = [item objectForKey:@"bitrateInKbps"], preview = [item objectForKey:@"preview"], direct = [item objectForKey:@"direct"];
            if (![bitrate isKindOfClass:[NSNumber class]] || [bitrate integerValue] < 1 || [bitrate integerValue] > 10000 ||
                (preview && ![preview isKindOfClass:[NSNumber class]]) ||
                (direct && ![direct isKindOfClass:[NSNumber class]]) || [preview boolValue]) continue;
            /* Prefer modest bandwidth for 3GS. Do not accept encrypted codecs. */
            if (!selected || [[item objectForKey:@"bitrateInKbps"] integerValue] < [[selected objectForKey:@"bitrateInKbps"] integerValue]) selected = item;
        }
        NSString *info = [selected objectForKey:@"downloadInfoUrl"];
        if (![info isKindOfClass:[NSString class]]) { [handle finishResult:nil error:LMError(13, @"No MP3 is available. Check your subscription and track availability.")]; return; }
        NSURL *url = [NSURL URLWithString:info];
        if (!LMValidURL(url, NO)) { [handle finishResult:nil error:LMError(10, @"An unknown or insecure download server was rejected.")]; return; }
        if ([[selected objectForKey:@"direct"] boolValue]) { [handle finishResult:url error:nil]; return; }
        [LMRequest startURL:url authenticated:NO json:NO request:handle completion:^(id data, NSError *downloadError) {
            if (downloadError) { [handle finishResult:nil error:downloadError]; return; }
            LMDownloadXML *parser = [[[LMDownloadXML alloc] init] autorelease];
            NSError *parseError = nil;
            NSURL *streamURL = [parser streamURLFromData:data error:&parseError];
            [handle finishResult:streamURL error:parseError];
        }];
    }];
    return handle;
}
@end
