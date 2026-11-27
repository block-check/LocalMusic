#import "LMAPIClient.h"
#import "LMCredentials.h"
#import "LMHTTPTransport.h"
#import "LMTransportRules.h"
#import <CommonCrypto/CommonDigest.h>
#import <dispatch/dispatch.h>

static NSError *LMError(NSInteger code, NSString *message) {
    return [NSError errorWithDomain:@"LocalMusic.API" code:code userInfo:
        [NSDictionary dictionaryWithObject:message forKey:NSLocalizedDescriptionKey]];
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

static BOOL LMValidURL(NSURL *url, BOOL authenticated) {
    if (!url || ![[[url scheme] lowercaseString] isEqualToString:@"https"] ||
        [url user] || [url password] || ([url port] && [[url port] integerValue] != 443)) return NO;
    const char *host = [[[url host] lowercaseString] UTF8String];
    return authenticated ? LMTransportAPIHostAllowed(host) : LMTransportMediaHostAllowed(host);
}

/* The independent TLS transport never follows redirects and has no cookie jar.
 * API credentials are constructed only after validating the exact API origin. */
@interface LMRequest : NSObject
+ (void)startURL:(NSURL *)url authenticated:(BOOL)authenticated json:(BOOL)json completion:(LMAPICompletion)completion;
@end
@implementation LMRequest
+ (void)startURL:(NSURL *)url authenticated:(BOOL)authenticated json:(BOOL)json completion:(LMAPICompletion)completion {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!LMValidURL(url, authenticated)) { if (completion) completion(nil, LMError(1, @"An unsafe request address was rejected.")); return; }
        NSString *token = authenticated ? [LMCredentials token] : nil;
        if (authenticated && ![token length]) { if (completion) completion(nil, LMError(2, @"Add an OAuth token first.")); return; }
        NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url];
        [request setValue:json ? @"application/json" : @"application/xml,text/xml" forHTTPHeaderField:@"Accept"];
        if (authenticated) [request setValue:[@"OAuth " stringByAppendingString:token] forHTTPHeaderField:@"Authorization"];
        [LMHTTPTransport sendRequest:request completion:^(NSData *data, NSHTTPURLResponse *response, NSError *error) {
            (void)response;
            if (error) { if (completion) completion(nil, error); return; }
            if (!json) { if (completion) completion(data, nil); return; }
            id envelope = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
            if (![envelope isKindOfClass:[NSDictionary class]]) { if (completion) completion(nil, LMError(6, @"The server returned unsupported JSON.")); return; }
            if ([envelope objectForKey:@"error"]) { if (completion) completion(nil, LMError(7, @"Yandex returned an API error. Check your access permissions and subscription.")); return; }
            id result = [envelope objectForKey:@"result"];
            if (!result || result == [NSNull null]) { if (completion) completion(nil, LMError(8, @"The API response contains no result.")); return; }
            if (completion) completion(result, nil);
        }];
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
    [self requestPath:[NSString stringWithFormat:@"/search?text=%@&type=%@&page=0&playlist-in-best=true", LMEscape(text), apiType] completion:completion];
}
- (void)likedTracksForUserID:(NSString *)userID completion:(LMAPICompletion)completion {
    [self requestPath:[NSString stringWithFormat:@"/users/%@/likes/tracks", LMEscape(userID)] completion:completion];
}
- (void)tracksForIDs:(NSArray *)trackIDs completion:(LMAPICompletion)completion {
    NSMutableArray *ids = [NSMutableArray array];
    for (id item in trackIDs) if ([item isKindOfClass:[NSString class]] || [item isKindOfClass:[NSNumber class]]) [ids addObject:[item description]];
    if (![ids count] || [ids count] > 100) {
        dispatch_async(dispatch_get_main_queue(), ^{ if (completion) completion(nil, LMError(12, @"Each request must contain between 1 and 100 tracks.")); }); return;
    }
    [self requestPath:[NSString stringWithFormat:@"/tracks?track-ids=%@", LMEscape([ids componentsJoinedByString:@","])] completion:completion];
}
- (void)playlistsForUserID:(NSString *)userID completion:(LMAPICompletion)completion {
    [self requestPath:[NSString stringWithFormat:@"/users/%@/playlists/list", LMEscape(userID)] completion:completion];
}
- (void)playlistForUserID:(NSString *)userID kind:(NSString *)kind completion:(LMAPICompletion)completion {
    [self requestPath:[NSString stringWithFormat:@"/users/%@/playlists/%@", LMEscape(userID), LMEscape(kind)] completion:completion];
}
- (void)streamURLForTrackID:(NSString *)trackID completion:(LMAPICompletion)completion {
    [self requestPath:[NSString stringWithFormat:@"/tracks/%@/download-info?can_use_streaming=false", LMEscape(trackID)] completion:^(id result, NSError *error) {
        if (error) { if (completion) completion(nil, error); return; }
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
        if (![info isKindOfClass:[NSString class]]) { if (completion) completion(nil, LMError(13, @"No MP3 is available. Check your subscription and track availability.")); return; }
        NSURL *url = [NSURL URLWithString:info];
        if (!LMValidURL(url, NO)) { if (completion) completion(nil, LMError(10, @"An unknown or insecure download server was rejected.")); return; }
        if ([[selected objectForKey:@"direct"] boolValue]) { if (completion) completion(url, nil); return; }
        [LMRequest startURL:url authenticated:NO json:NO completion:^(id data, NSError *downloadError) {
            if (downloadError) { if (completion) completion(nil, downloadError); return; }
            LMDownloadXML *parser = [[[LMDownloadXML alloc] init] autorelease];
            NSError *parseError = nil;
            NSURL *streamURL = [parser streamURLFromData:data error:&parseError];
            if (completion) completion(streamURL, parseError);
        }];
    }];
}
@end
