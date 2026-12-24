#import <Foundation/Foundation.h>
#import "LMContentClient.h"
#import "LMArtworkLoader.h"
#import "LMPlaybackSelection.h"
#import "LMHTTPTransport.h"
#import "LMCredentials.h"
#import "LMDiskCache.h"
#include <math.h>
#include <Block.h>
#if !defined(__APPLE__)
#include <Block_private.h>
#include <dlfcn.h>
/* libBlocksRuntime's generic GNU build has no ObjC retain hook. Model Apple's
 * MRC captured-object ownership; delegate block/byref handling to the runtime. */
void _Block_object_assign(void *destination,const void *object,const int flags) {
    if ((flags & (BLOCK_FIELD_IS_BLOCK|BLOCK_FIELD_IS_WEAK|BLOCK_BYREF_CALLER)) == BLOCK_FIELD_IS_OBJECT) {
        *(id *)destination=[(id)object retain]; return;
    }
    static void (*original)(void *,const void *,int); if(!original) original=dlsym(RTLD_NEXT,"_Block_object_assign");
    original(destination,object,flags);
}
void _Block_object_dispose(const void *object,const int flags) {
    if ((flags & (BLOCK_FIELD_IS_BLOCK|BLOCK_FIELD_IS_WEAK|BLOCK_BYREF_CALLER)) == BLOCK_FIELD_IS_OBJECT) { [(id)object release]; return; }
    static void (*original)(const void *,int); if(!original) original=dlsym(RTLD_NEXT,"_Block_object_dispose");
    original(object,flags);
}


#endif

static NSMutableArray *requests, *fixtures, *pending;
static BOOL deferReplies;
@interface LMContentPending : NSObject {
    LMHTTPCompletion _completion; NSDictionary *_fixture;
}
- (id)initWithCompletion:(LMHTTPCompletion)completion fixture:(NSDictionary *)fixture;
- (void)deliver;
@end
@implementation LMContentPending
- (id)initWithCompletion:(LMHTTPCompletion)completion fixture:(NSDictionary *)fixture {
    if ((self = [super init])) { _completion = Block_copy(completion); _fixture = [fixture retain]; } return self;
}
- (void)deliver { _completion([_fixture objectForKey:@"data"], [_fixture objectForKey:@"response"], [_fixture objectForKey:@"error"]); }
- (void)dealloc { Block_release(_completion); [_fixture release]; [super dealloc]; }
@end
static NSString *fixtureToken = @"fixture_only_token";
static unsigned checks, failures;
#define CHECK(condition, description) do { checks++; if (!(condition)) { failures++; fprintf(stderr,"FAIL: %s\n",description); } } while(0)
@implementation LMCredentials
+ (NSString *)token { return fixtureToken; }
+ (BOOL)setToken:(NSString *)token error:(NSError **)error { (void)error; fixtureToken = token; return YES; }
+ (void)deleteToken { fixtureToken = nil; }
@end
@implementation LMHTTPTransport
+ (NSOperation *)sendRequest:(NSURLRequest *)request completion:(LMHTTPCompletion)completion {
    [requests addObject:request];
    if (![fixtures count]) { completion(nil,nil,[NSError errorWithDomain:@"Fixture" code:999 userInfo:nil]); return nil; }
    NSDictionary *fixture = [[[fixtures objectAtIndex:0] retain] autorelease]; [fixtures removeObjectAtIndex:0];
    if (deferReplies) [pending addObject:[[[LMContentPending alloc] initWithCompletion:completion fixture:fixture] autorelease]];
    else completion([fixture objectForKey:@"data"],[fixture objectForKey:@"response"],[fixture objectForKey:@"error"]); return nil;
}
+ (NSOperation *)downloadURL:(NSURL *)url toPath:(NSString *)path completion:(LMHTTPCompletion)completion { return nil; }
+ (void)allowMediaRedirectsForRequest:(NSMutableURLRequest *)request {(void)request;}
+ (BOOL)streamRequest:(NSURLRequest *)request response:(BOOL (^)(NSHTTPURLResponse *))response data:(BOOL (^)(NSData *))data cancelled:(BOOL (^)(void))cancelled error:(NSError **)error { return NO; }
@end
static void Pump(void) {
    NSDate *until=[NSDate dateWithTimeIntervalSinceNow:.06];
    while([until timeIntervalSinceNow]>0)[[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.002]];
}
/* Legacy protocol assertions deliberately use memory-only cache; persistent
 * behavior below uses the real production class and a private temp directory. */
@interface LMFixtureContentClient : LMContentClient @end
@implementation LMFixtureContentClient
- (LMContentRequest *)coverForURI:(NSString *)uri completion:(LMAPICompletion)c {LMContentRequest *h=[super coverForURI:uri completion:c];Pump();return h;}
- (LMContentRequest *)lyricsForTrackID:(NSString *)identifier completion:(LMAPICompletion)c {LMContentRequest *h=[super lyricsForTrackID:identifier completion:c];Pump();return h;}
- (LMContentRequest *)lyricsForTrack:(NSDictionary *)track completion:(LMAPICompletion)c {LMContentRequest *h=[super lyricsForTrack:track completion:c];Pump();return h;}
@end
static LMContentClient *Client(void) {static LMContentClient *client;if(!client)client=[[LMFixtureContentClient alloc] initWithCache:nil];return client;}
static void Reset(void) { deferReplies = NO; [pending removeAllObjects]; [Client() purgePlayerCache]; [requests removeAllObjects]; [fixtures removeAllObjects]; fixtureToken = @"fixture_only_token"; }
static void Body(NSString *text) { [fixtures addObject:[NSDictionary dictionaryWithObject:[text dataUsingEncoding:NSUTF8StringEncoding] forKey:@"data"]]; }
static void JSON(id value) { [fixtures addObject:[NSDictionary dictionaryWithObject:[NSJSONSerialization dataWithJSONObject:value options:0 error:NULL] forKey:@"data"]]; }
static void Missing(NSInteger code) { [fixtures addObject:[NSDictionary dictionaryWithObject:[NSError errorWithDomain:@"LocalMusic.Transport" code:code userInfo:nil] forKey:@"error"]]; }
static void LyricsMetadata(NSString *url) { JSON([NSDictionary dictionaryWithObject:[NSDictionary dictionaryWithObject:url forKey:@"downloadUrl"] forKey:@"result"]); }
static void HTTPFailure(NSInteger code) {
    NSHTTPURLResponse *response = [[[NSHTTPURLResponse alloc] initWithURL:[NSURL URLWithString:@"https://api.music.yandex.net/tracks/123/lyrics"] statusCode:code HTTPVersion:@"HTTP/1.1" headerFields:[NSDictionary dictionary]] autorelease];
    NSError *error=[NSError errorWithDomain:@"LocalMusic.Transport" code:code userInfo:[NSDictionary dictionaryWithObject:@"The server rejected the request. Check your token and subscription." forKey:NSLocalizedDescriptionKey]];
    [fixtures addObject:[NSDictionary dictionaryWithObjectsAndKeys:response,@"response",error,@"error",nil]];
}
static void TestLyricsErrorClassification(void) {
    NSString *cdn=@"https://music-lyrics.s3-private.mds.yandex.net/fixture";
    __block id result=nil; __block NSError *failure=nil;
    Reset(); HTTPFailure(404); HTTPFailure(404);
    [Client() lyricsForTrackID:@"123" completion:^(id value,NSError *error){[result release];result=[value retain];[failure release];failure=[error retain];}];
    CHECK(!result && failure.code==404 && [requests count]==2,"real HTTP404 status becomes unavailable after one TEXT fallback");
    CHECK([[failure localizedDescription] rangeOfString:@"token" options:NSCaseInsensitiveSearch].location==NSNotFound,"missing lyrics never blames token");
    for (NSNumber *status in [NSArray arrayWithObjects:@401,@403,@500,@502,nil]) {
        Reset(); HTTPFailure([status integerValue]); result=nil;failure=nil;
        [Client() lyricsForTrackID:@"123" completion:^(id value,NSError *error){[result release];result=[value retain];[failure release];failure=[error retain];}];
        CHECK(!result && failure.code==[status integerValue] && [requests count]==1,"API HTTPauth/permission/server status remains distinct without fallback");
        CHECK([failure.domain isEqual:@"LocalMusic.Content"] && [[failure localizedDescription] rangeOfString:@"token" options:NSCaseInsensitiveSearch].location==NSNotFound,"HTTPerrors use lyrics-specific message without token-invalid claim");
        CHECK([fixtureToken isEqual:@"fixture_only_token"],"lyrics failure never removes account credentials");
    }
    NSArray *errors=[NSArray arrayWithObjects:@"internal-error",[NSNull null],@42,[NSArray array], [NSDictionary dictionaryWithObject:@"something-new" forKey:@"name"], [NSDictionary dictionaryWithObject:[NSNull null] forKey:@"name"],nil];
    for (id apiError in errors) {
        Reset(); JSON([NSDictionary dictionaryWithObject:apiError forKey:@"error"]); result=nil;failure=nil;
        [Client() lyricsForTrackID:@"123" completion:^(id value,NSError *error){[result release];result=[value retain];[failure release];failure=[error retain];}];
        CHECK(!result && failure.code==4 && [requests count]==1,"unknown or malformed APIerror is generic, never fabricated401");
        CHECK([fixtureToken isEqual:@"fixture_only_token"],"unknown APIerror preserves credentials");
    }
    for (id apiError in [NSArray arrayWithObjects:@"not-found",[NSDictionary dictionaryWithObject:@"lyrics-not-found" forKey:@"name"],nil]) {
        Reset(); JSON([NSDictionary dictionaryWithObject:apiError forKey:@"error"]); HTTPFailure(404); result=nil;failure=nil;
        [Client() lyricsForTrackID:@"123" completion:^(id value,NSError *error){[result release];result=[value retain];[failure release];failure=[error retain];}];
        CHECK(!result && failure.code==404 && [requests count]==2,"explicit missing APIenvelope uses one fallback, not authorization");
    }
    for (NSNumber *status in [NSArray arrayWithObjects:@401,@403,nil]) {
        Reset(); LyricsMetadata(cdn); HTTPFailure([status integerValue]); result=nil;failure=nil;
        [Client() lyricsForTrackID:@"123" completion:^(id value,NSError *error){[result release];result=[value retain];[failure release];failure=[error retain];}];
        CHECK(!result && failure.code==403 && [requests count]==2,"signed CDN401/403 means unavailable download, not OAuth401");
        CHECK([[failure localizedDescription] rangeOfString:@"expired"].location!=NSNotFound && [fixtureToken isEqual:@"fixture_only_token"],"signed URL failure has accurate message and preserves account");
        CHECK([[requests lastObject] valueForHTTPHeaderField:@"Authorization"]==nil,"failed CDN request still has no OAuth");
    }
}
static void Deliver(NSUInteger index) {
    LMContentPending *reply = [[[pending objectAtIndex:index] retain] autorelease];
    [pending removeObjectAtIndex:index]; [reply deliver]; Pump();
}
static void TestSessionCache(void) {
    LMContentClient *client = Client();
    NSString *a = @"avatars.yandex.net/cache/a/%%", *b = @"avatars.yandex.net/cache/b/%%";
    NSString *cdn = @"https://music-lyrics.s3-private.mds.yandex.net/cache";
    __block id result = nil; __block NSError *failure = nil;
    LMAPICompletion receive = ^(id value, NSError *error) { [result release];result=[value retain]; [failure release];failure=[error retain]; };
    Reset(); NSMutableData *mutable = [NSMutableData dataWithData:[@"cover-A" dataUsingEncoding:NSUTF8StringEncoding]];
    [fixtures addObject:[NSDictionary dictionaryWithObject:mutable forKey:@"data"]];
    [client coverForURI:a completion:receive]; [mutable setLength:0];
    [client coverForURI:@"https://avatars.yandex.net/cache/a/200x200" completion:receive];
    CHECK([requests count] == 1 && [result length] == 7 && !failure, "cover cache uses canonical URL and immutable byte snapshot");
    [client purgePlayerCache]; Body(@"new-A"); [client coverForURI:a completion:receive];
    CHECK([requests count] == 2 && [result length] == 5, "explicit memory purge forces cover refetch");
    Reset(); Missing(404); [client coverForURI:a completion:receive]; Body(@"retry"); [client coverForURI:a completion:receive];
    CHECK([requests count] == 2 && result && !failure, "cover errors are never cached");
    Reset(); [fixtures addObject:[NSDictionary dictionaryWithObject:[NSMutableData dataWithLength:2*1024*1024+1] forKey:@"data"]];
    [client coverForURI:a completion:receive]; CHECK(!result && failure.code == 3, "oversized cover not accepted into cache");
    Body(@"small"); [client coverForURI:a completion:receive]; CHECK([requests count] == 2 && result && !failure, "oversized cover leaves no cache hit");
    Reset(); deferReplies = YES; Body(@"old-A"); Body(@"new-B");
    [client coverForURI:a completion:receive]; [client coverForURI:b completion:receive];
    Deliver(1); Deliver(0); deferReplies = NO;
    [client coverForURI:b completion:receive];
    CHECK([requests count] == 2 && [result isEqual:[@"new-B" dataUsingEncoding:NSUTF8StringEncoding]], "late old cover cannot replace newer URI cache");
    Body(@"again-A"); [client coverForURI:a completion:receive]; CHECK([requests count] == 3, "cover holds exactly one entry");
    Reset(); deferReplies = YES; Body(@"old-A"); [client coverForURI:a completion:receive];
    [client purgePlayerCache]; Deliver(0); deferReplies = NO; Body(@"new-A"); [client coverForURI:a completion:receive];
    CHECK([requests count] == 2, "purge prevents in-flight cover from repopulating cache");

    Reset(); LyricsMetadata(cdn); Body(@"[00:01]Account A lyric");
    [client lyricsForTrackID:@"123:456" completion:receive];
    [[[result objectForKey:@"lines"] objectAtIndex:0] setObject:@"mutated" forKey:@"text"];
    [client lyricsForTrackID:@"000123" completion:receive];
    CHECK([requests count] == 2 && [[[[result objectForKey:@"lines"] objectAtIndex:0] objectForKey:@"text"] isEqual:@"Account A lyric"], "lyrics canonical ID cache preserves independent immutable snapshot");
    fixtureToken = @"account-B-fixture"; LyricsMetadata(cdn); Body(@"Account B lyric");
    [client lyricsForTrackID:@"123" completion:receive];
    CHECK([requests count] == 4 && [[result objectForKey:@"text"] isEqual:@"Account B lyric"], "account switch never returns previous account cached lyrics");
    fixtureToken = nil; [client lyricsForTrackID:@"123" completion:receive];
    CHECK(!result && failure.code == 401 && [requests count] == 4, "logout denies cached lyrics without network");
    fixtureToken = @"account-B-fixture"; LyricsMetadata(cdn); Body(@"B after login"); [client lyricsForTrackID:@"123" completion:receive];
    CHECK([requests count] == 6 && [[result objectForKey:@"text"] isEqual:@"B after login"], "logout invalidates entry even if same account returns");
    [client purgePlayerCache]; LyricsMetadata(cdn); Body(@"B after purge"); [client lyricsForTrackID:@"123" completion:receive];
    CHECK([requests count] == 8, "explicit purge forces lyrics refetch");
    Reset(); Missing(401); [client lyricsForTrackID:@"123" completion:receive];
    LyricsMetadata(cdn); Body(@"retry lyric"); [client lyricsForTrackID:@"123" completion:receive];
    CHECK([requests count] == 3 && result && !failure, "lyrics errors never become cache entries");

    Reset(); deferReplies = YES; LyricsMetadata(cdn); [client lyricsForTrackID:@"123" completion:receive];
    fixtureToken = @"account-B-fixture"; Deliver(0);
    CHECK(!result && failure.code == 401 && [requests count] == 1, "account changed before metadata prevents old payload and fallback");
    Reset(); deferReplies = YES; LyricsMetadata(cdn); Body(@"old account payload"); [client lyricsForTrackID:@"123" completion:receive];
    Deliver(0); fixtureToken = @"account-B-fixture"; Deliver(0);
    CHECK(!result && failure.code == 401 && [requests count] == 2, "account changed during CDN download suppresses old lyrics result");
    deferReplies = NO; LyricsMetadata(cdn); Body(@"new account payload"); [client lyricsForTrackID:@"123" completion:receive];
    CHECK([requests count] == 4 && [[result objectForKey:@"text"] isEqual:@"new account payload"], "late previous account cannot populate new account cache");

    Reset(); deferReplies = YES; LyricsMetadata(cdn); LyricsMetadata(cdn); Body(@"new track"); Body(@"old track");
    [client lyricsForTrackID:@"123" completion:receive]; [client lyricsForTrackID:@"456" completion:receive];
    deferReplies = NO; Deliver(1); Deliver(0); [client lyricsForTrackID:@"456" completion:receive];
    CHECK([requests count] == 4 && [[result objectForKey:@"text"] isEqual:@"new track"], "late old lyrics cannot evict newer track cache");
    LyricsMetadata(cdn); Body(@"old refetched"); [client lyricsForTrackID:@"123" completion:receive];
    CHECK([requests count] == 6, "lyrics cache contains exactly one track");
    Reset(); deferReplies = YES; LyricsMetadata(cdn); Body(@"old pending"); [client lyricsForTrackID:@"123" completion:receive];
    [client purgePlayerCache]; deferReplies = NO; Deliver(0);
    LyricsMetadata(cdn); Body(@"after purge"); [client lyricsForTrackID:@"123" completion:receive];
    CHECK([requests count] == 4, "purge prevents pending lyrics cache repopulation");
    Reset();
}
static double At(NSDictionary *parsed, NSUInteger i) { return [[[[parsed objectForKey:@"lines"] objectAtIndex:i] objectForKey:@"time"] doubleValue]; }

static void TestLRC(void) {
    NSError *error = nil;
    NSDictionary *parsed = [LMContentParser parseLyrics:@"\ufeff[ar:Artist]\r\n[00:20.50][00:01.250]First\r[00:01.25]Second\n[offset:+250]\nUntimed" format:@"LRC" error:&error];
    CHECK(parsed != nil && error == nil, "valid LRC parsed");
    CHECK([[parsed objectForKey:@"lines"] count] == 3, "multiple timestamps become separate events");
    CHECK(fabs(At(parsed,0)-1.0)<0.000001 && fabs(At(parsed,2)-20.25)<0.000001, "offset applied globally even when last");
    CHECK([[[[parsed objectForKey:@"lines"] objectAtIndex:0] objectForKey:@"text"] isEqual:@"First"] && [[[[parsed objectForKey:@"lines"] objectAtIndex:1] objectForKey:@"text"] isEqual:@"Second"], "equal timestamps preserve source order");
    CHECK([[parsed objectForKey:@"text"] isEqual:@"First\nSecond\nUntimed"], "plain lyrics omit timing and metadata");
    parsed = [LMContentParser parseLyrics:@"[00:00.10]Soon\n[offset:1000]" format:@"LRC" error:NULL];
    CHECK(At(parsed,0)==0, "earlier than zero clamped");
    parsed = [LMContentParser parseLyrics:@"[offset:-1500]\n[01:02.003]Later" format:@"LRC" error:NULL];
    CHECK(fabs(At(parsed,0)-63.503)<0.000001, "negative offset delays");
    parsed = [LMContentParser parseLyrics:@"[ti:Title]\nOrdinary lyrics" format:@"LRC" error:NULL];
    CHECK([[parsed objectForKey:@"format"] isEqual:@"TEXT"] && ![[parsed objectForKey:@"lines"] count] && [[parsed objectForKey:@"text"] isEqual:@"Ordinary lyrics"], "untimed LRC becomes plain text");
    NSArray *malformed = [NSArray arrayWithObjects:@"[99:99.0]Bad", @"[00:NaN]Bad", @"[99999999999999999999999:00]Bad", @"[00:00.1234]Bad", @"[offset:999999999999999999999999]\n[00:01]Good", @"[", nil];
    for (NSString *text in malformed) {
        parsed = [LMContentParser parseLyrics:text format:@"LRC" error:NULL];
        CHECK(parsed != nil, "malformed/overflow tags never throw and remain displayable");
    }
    CHECK([LMContentParser parseLyrics:(id)[NSNull null] format:@"LRC" error:NULL] == nil, "non-string lyrics rejected");
    CHECK([LMContentParser parseLyrics:@" \n\t" format:@"TEXT" error:NULL] == nil, "empty text unavailable");
    CHECK([LMContentParser parseLyrics:@"words" format:@"HTML" error:NULL] == nil, "unknown format rejected");
    NSString *big = [@"x" stringByPaddingToLength:1024*1024+1 withString:@"x" startingAtIndex:0];
    CHECK([LMContentParser parseLyrics:big format:@"TEXT" error:NULL] == nil, "oversized text rejected");
    parsed = [LMContentParser parseLyrics:@"[00:12]Literal\r\nnext" format:@"TEXT" error:NULL];
    CHECK([[parsed objectForKey:@"text"] isEqual:@"[00:12]Literal\nnext"] && ![[parsed objectForKey:@"lines"] count], "TEXT preserves literal brackets");
}
static void TestCovers(void) {
    NSArray *good = [NSArray arrayWithObjects:@"avatars.yandex.net/get-music-content/abc/%%", @"https://avatars.yandex.net/get-music-content/abc/%%", @"//avatars.yandex.net/get-music-content/abc/%%", nil];
    for (NSString *uri in good) {
        NSURL *url = [LMContentParser coverURLForURI:uri error:NULL];
        CHECK([url.absoluteString isEqual:@"https://avatars.yandex.net/get-music-content/abc/200x200"], "cover upgrades schemeless origin and expands fixed small size");
    }
    NSArray *bad = [NSArray arrayWithObjects:@"http://avatars.yandex.net/a", @"https://avatars.yandex.net.evil.test/a", @"https://evilavatars.yandex.net/a", @"https://x.avatars.yandex.net/a", @"https://u:p@avatars.yandex.net/a", @"https://avatars.yandex.net:444/a", @"https://avatars.yandex.net/a#b", @"file:///tmp/a", @"avatars.yandex.net/a b", [NSNull null], nil];
    for (id uri in bad) CHECK([LMContentParser coverURLForURI:uri error:NULL] == nil, "untrusted/credentialed/downgraded cover URI rejected");
    Reset(); Body(@"fixture-image-bytes"); __block id result = nil; __block NSError *failure = nil;
    [Client() coverForURI:[good objectAtIndex:0] completion:^(id value,NSError *error){[result release];result=[value retain];[failure release];failure=[error retain];}];
    CHECK([result isKindOfClass:[NSData class]] && failure == nil && [requests count] == 1, "cover fetch returns raw NSData");
    CHECK([[requests lastObject] valueForHTTPHeaderField:@"Authorization"] == nil, "cover request contains no OAuth");
    Reset(); Missing(404); result = nil; failure = nil;
    [Client() coverForURI:[good objectAtIndex:0] completion:^(id value,NSError *error){[result release];result=[value retain];[failure release];failure=[error retain];}];
    CHECK(!result && failure.code == 404, "cover missing error propagated");
}
static void TestLyricsRequests(void) {
    CHECK([[LMContentParser lyricsSignatureForTrackID:@"123" timestamp:1700000000ULL] isEqual:@"0Vud0sSibSPxZ9g889XHJBtHLa1dj/Cn39Hi8FCKB3g="], "independent Python hashlib HMAC/base64 vector");
    CHECK([[LMContentParser lyricsSignatureForTrackID:@"000123:456" timestamp:1700000000ULL] isEqual:[LMContentParser lyricsSignatureForTrackID:@"123" timestamp:1700000000ULL]], "album suffix and leading zero normalization");
    NSString *cdn = @"https://music-lyrics.s3-private.mds.yandex.net/test?signature=fixture";
    Reset(); LyricsMetadata(cdn); Body(@"[00:01.25]Fixture words"); __block NSDictionary *lyrics = nil; __block NSError *failure = nil;
    [Client() lyricsForTrackID:@"123:456" completion:^(id result,NSError *error){[lyrics release];lyrics=[result retain];[failure release];failure=[error retain];}];
    CHECK(lyrics && !failure && [[lyrics objectForKey:@"format"] isEqual:@"LRC"] && [requests count]==2, "lyrics metadata then synchronized payload");
    NSURLRequest *api = [requests objectAtIndex:0], *resource = [requests objectAtIndex:1];
    CHECK([api.URL.host isEqual:@"api.music.yandex.net"] && [api.URL.path isEqual:@"/tracks/123/lyrics"], "lyrics authenticated exact API origin");
    CHECK([[api valueForHTTPHeaderField:@"Authorization"] isEqual:@"OAuth fixture_only_token"] && [resource valueForHTTPHeaderField:@"Authorization"]==nil, "OAuth isolated from signed CDN request");
    CHECK([[api valueForHTTPHeaderField:@"X-Yandex-Music-Client"] isEqual:@"YandexMusicAndroid/24023621"] && [resource valueForHTTPHeaderField:@"X-Yandex-Music-Client"]==nil,"Android signing profile is metadata-only, never sent to CDN");
    CHECK([[api valueForHTTPHeaderField:@"Accept"] isEqual:@"application/json"],"lyrics metadata explicitly requests JSON");
    NSMutableDictionary *query = [NSMutableDictionary dictionary];
    for (NSString *pair in [api.URL.query componentsSeparatedByString:@"&"]) {
        NSRange equal = [pair rangeOfString:@"="]; if (equal.location != NSNotFound) [query setObject:[[pair substringFromIndex:equal.location+1] stringByReplacingPercentEscapesUsingEncoding:NSUTF8StringEncoding] forKey:[pair substringToIndex:equal.location]];
    }
    CHECK([[query objectForKey:@"format"] isEqual:@"LRC"] && [[query objectForKey:@"sign"] isEqual:[LMContentParser lyricsSignatureForTrackID:@"123" timestamp:[[query objectForKey:@"timeStamp"] longLongValue]]], "timestamp signature correctly percent-encoded in request");
    Reset(); Missing(404); LyricsMetadata(cdn); Body(@"Plain words"); lyrics=nil; failure=nil;
    [Client() lyricsForTrackID:@"123" completion:^(id result,NSError *error){[lyrics release];lyrics=[result retain];[failure release];failure=[error retain];}];
    CHECK(lyrics && !failure && [[lyrics objectForKey:@"format"] isEqual:@"TEXT"] && [requests count]==3, "404 LRC falls back to TEXT once");
    CHECK([[[requests objectAtIndex:1] URL].query rangeOfString:@"format=TEXT"].location != NSNotFound, "fallback asks correct format");
    Reset(); LyricsMetadata(cdn); Body(@" \n"); LyricsMetadata(cdn); Body(@"Fallback after empty LRC"); lyrics=nil; failure=nil;
    [Client() lyricsForTrackID:@"123" completion:^(id result,NSError *error){[lyrics release];lyrics=[result retain];[failure release];failure=[error retain];}];
    CHECK(lyrics && !failure && [[lyrics objectForKey:@"format"] isEqual:@"TEXT"] && [requests count]==4, "empty LRC payload falls back to TEXT once");
    Reset(); Body(@"not json"); lyrics=nil; failure=nil;
    [Client() lyricsForTrackID:@"123" completion:^(id result,NSError *error){[lyrics release];lyrics=[result retain];[failure release];failure=[error retain];}];
    CHECK(!lyrics && failure && [requests count]==1, "malformed lyrics JSON fails without fallback");
    Reset(); Missing(404); Missing(404); lyrics=nil; failure=nil;
    [Client() lyricsForTrackID:@"123" completion:^(id result,NSError *error){[lyrics release];lyrics=[result retain];[failure release];failure=[error retain];}];
    CHECK(!lyrics && failure.code==404 && [requests count]==2, "both formats absent stop without recursion");
    Reset(); Missing(401); lyrics=nil; failure=nil;
    [Client() lyricsForTrackID:@"123" completion:^(id result,NSError *error){[lyrics release];lyrics=[result retain];[failure release];failure=[error retain];}];
    CHECK(!lyrics && failure.code==401 && [requests count]==1, "auth failure never retries TEXT");
    NSArray *bad = [NSArray arrayWithObjects:@"https://evil.test/a", @"https://music-lyrics.s3-private.mds.yandex.net.evil.test/a", @"http://music-lyrics.s3-private.mds.yandex.net/a", @"https://u@music-lyrics.s3-private.mds.yandex.net/a", nil];
    for (NSString *url in bad) {
        Reset(); LyricsMetadata(url); lyrics=nil; failure=nil;
        [Client() lyricsForTrackID:@"123" completion:^(id result,NSError *error){[lyrics release];lyrics=[result retain];[failure release];failure=[error retain];}];
        CHECK(!lyrics && failure && [requests count]==1, "hostile lyrics CDN rejected locally");
    }
    Reset(); fixtureToken=nil; lyrics=nil; failure=nil;
    [Client() lyricsForTrackID:@"123" completion:^(id result,NSError *error){[lyrics release];lyrics=[result retain];[failure release];failure=[error retain];}];
    CHECK(!lyrics && failure.code==401 && ![requests count], "missing OAuth fails locally");
    NSArray *invalidIDs = [NSArray arrayWithObjects:@"../x", @"1&x=2", @"-1", @"0", [NSNull null], @"1:2:3", @"18446744073709551616", nil];
    for (id identifier in invalidIDs) {
        Reset(); failure=nil;
        [Client() lyricsForTrackID:identifier completion:^(id result,NSError *error){[failure release];failure=[error retain];}];
        CHECK(failure && ![requests count], "invalid track ID never reaches network");
    }
}
static void TypedBody(NSString *text,NSString *mime) {
    NSHTTPURLResponse *response=[[[NSHTTPURLResponse alloc] initWithURL:[NSURL URLWithString:@"https://api.music.yandex.net/tracks/123/lyrics"] statusCode:200 HTTPVersion:@"HTTP/1.1" headerFields:mime?[NSDictionary dictionaryWithObject:mime forKey:@"Content-Type"]:[NSDictionary dictionary]] autorelease];
    [fixtures addObject:[NSDictionary dictionaryWithObjectsAndKeys:[text dataUsingEncoding:NSUTF8StringEncoding],@"data",response,@"response",nil]];
}
static void TestLyricsProtocolEvidence(void) {
    NSString *cdn=@"https://music-lyrics.s3-private.mds.yandex.net/fixture";
    __block NSDictionary *result=nil;__block NSError *error=nil;
    NSArray *metadata=[NSArray arrayWithObjects:@"<html>SENSITIVE-SERVER-BODY</html>",@"{\"result\":{\"downloadUrl\":\"https://music-lyrics.s3-private.mds.yandex.net/fixture\"}}",@"{\"broken\":",nil];
    NSArray *mime=[NSArray arrayWithObjects:@"application/json",@"text/html",@"application/json",nil];
    for(NSUInteger i=0;i<metadata.count;i++) {
        Reset();TypedBody([metadata objectAtIndex:i],[mime objectAtIndex:i]);result=nil;error=nil;
        [Client() lyricsForTrackID:@"123" completion:^(id r,NSError *e){[result release];result=[r retain];[error release];error=[e retain];}];
        CHECK(!result && error.code==4 && [[error.userInfo objectForKey:@"stage"] isEqual:@"metadata"] && [[error.userInfo objectForKey:@"format"] isEqual:@"LRC"],"metadata MIME/HTML/malformed JSON has accurate stage and format");
        CHECK([error.localizedDescription rangeOfString:@"SENSITIVE"].location==NSNotFound && requests.count==1,"bad metadata never displays server body or retries as missing lyrics");
    }
    for(NSString *type in [NSArray arrayWithObjects:@"text/plain; charset=utf-8",@"application/octet-stream",@"text/lrc",@"text/x-lrc",@"application/x-lrc",nil]) {
        Reset();LyricsMetadata(cdn);TypedBody(@"[00:01.00]Fixture line",type);result=nil;error=nil;
        [Client() lyricsForTrackID:@"123" completion:^(id r,NSError *e){[result release];result=[r retain];[error release];error=[e retain];}];
        CHECK(result && !error && [[result objectForKey:@"lines"] count]==1,"known lyrics text MIME types decode real LRC");
    }
    Reset();LyricsMetadata(cdn);TypedBody(@"<html>SENSITIVE-DOWNLOAD</html>",@"text/plain");result=nil;error=nil;
    [Client() lyricsForTrackID:@"123" completion:^(id r,NSError *e){[result release];result=[r retain];[error release];error=[e retain];}];
    CHECK(!result && error.code==4 && [[error.userInfo objectForKey:@"stage"] isEqual:@"download"] && [error.localizedDescription rangeOfString:@"SENSITIVE"].location==NSNotFound,"HTML resource mislabeled text is rejected safely");
    Reset();LyricsMetadata(cdn);TypedBody(@"<html>PRIVATE</html>",@"text/x-lrc");result=nil;error=nil;
    [Client() lyricsForTrackID:@"123" completion:^(id r,NSError *e){[result release];result=[r retain];[error release];error=[e retain];}];
    CHECK(!result && error.code==4 && requests.count==2,"x-lrc MIME never bypasses HTML-prefix rejection");
    Reset();LyricsMetadata(cdn);TypedBody(@"<3 ordinary lyrics",@"text/plain");result=nil;error=nil;
    [Client() lyricsForTrackID:@"123" completion:^(id r,NSError *e){[result release];result=[r retain];[error release];error=[e retain];}];
    CHECK(result && !error && [[result objectForKey:@"text"] isEqual:@"<3 ordinary lyrics"],"literal angle bracket lyrics remain valid text");
    Reset();HTTPFailure(403);result=nil;error=nil;
    [Client() lyricsForTrackID:@"123" completion:^(id r,NSError *e){[result release];result=[r retain];[error release];error=[e retain];}];
    CHECK(!result && error.code==403 && [[error.userInfo objectForKey:@"stage"] isEqual:@"metadata"] && [[error.userInfo objectForKey:@"httpStatus"] intValue]==403 && requests.count==1,"403 remains permission failure with precise metadata context, no speculative TEXT fallback");
    Reset();LyricsMetadata(cdn);HTTPFailure(403);result=nil;error=nil;
    [Client() lyricsForTrackID:@"123" completion:^(id r,NSError *e){[result release];result=[r retain];[error release];error=[e retain];}];
    CHECK(!result && error.code==403 && [[error.userInfo objectForKey:@"stage"] isEqual:@"download"] && fixtureToken,"CDN403 distinguished from metadata403, credentials unchanged");
}
static void TestLyricsClockDiagnostic(void) {
    NSDateFormatter *formatter=[[NSDateFormatter alloc] init];formatter.locale=[[[NSLocale alloc] initWithLocaleIdentifier:@"en_US_POSIX"] autorelease];formatter.timeZone=[NSTimeZone timeZoneForSecondsFromGMT:0];formatter.dateFormat=@"EEE, dd MMM yyyy HH:mm:ss 'GMT'";
    NSString *date=[formatter stringFromDate:[NSDate dateWithTimeIntervalSinceNow:7200]];
    Reset();NSHTTPURLResponse *response=[[[NSHTTPURLResponse alloc] initWithURL:[NSURL URLWithString:@"https://api.music.yandex.net/tracks/123/lyrics"] statusCode:403 HTTPVersion:@"HTTP/1.1" headerFields:[NSDictionary dictionaryWithObject:date forKey:@"Date"]] autorelease];
    [fixtures addObject:[NSDictionary dictionaryWithObject:response forKey:@"response"]];
    __block NSError *error=nil;[Client() lyricsForTrackID:@"123" completion:^(id r,NSError *e){(void)r;[error release];error=[e retain];}];
    long long skew=[[error.userInfo objectForKey:@"clockSkewSeconds"] longLongValue];
    CHECK(error.code==403 && skew>7190 && skew<=7200 && [error.localizedDescription rangeOfString:@"Date & Time"].location!=NSNotFound,"verified server Date exposes safe clock skew hint, not an automatic time override");
    CHECK(requests.count==1 && [fixtureToken isEqual:@"fixture_only_token"],"clock mismatch never triggers signing retry or changes credentials");
    Reset();response=[[[NSHTTPURLResponse alloc] initWithURL:[NSURL URLWithString:@"https://api.music.yandex.net/tracks/123/lyrics"] statusCode:403 HTTPVersion:@"HTTP/1.1" headerFields:[NSDictionary dictionaryWithObject:@"invalid PRIVATE-DATE-FIXTURE" forKey:@"Date"]] autorelease];[fixtures addObject:[NSDictionary dictionaryWithObject:response forKey:@"response"]];error=nil;
    [Client() lyricsForTrackID:@"123" completion:^(id r,NSError *e){(void)r;[error release];error=[e retain];}];
    CHECK(![error.userInfo objectForKey:@"clockSkewSeconds"] && [error.localizedDescription rangeOfString:@"PRIVATE"].location==NSNotFound,"malformed Date header is ignored without reflection");[formatter release];
}
static NSDictionary *MetadataTrack(id sync,id text) {
    NSMutableDictionary *info=[NSMutableDictionary dictionary];
    if(sync)[info setObject:sync forKey:@"hasAvailableSyncLyrics"];
    if(text)[info setObject:text forKey:@"hasAvailableTextLyrics"];
    return [NSDictionary dictionaryWithObjectsAndKeys:@"123:456",@"id",info,@"lyricsInfo",nil];
}
static void TestMetadataFormat(void) {
    NSDictionary *plain=MetadataTrack([NSNumber numberWithBool:NO],[NSNumber numberWithBool:YES]);
    NSDictionary *sync=MetadataTrack([NSNumber numberWithBool:YES],[NSNumber numberWithBool:YES]);
    CHECK([[LMContentParser preferredLyricsFormatForTrack:plain] isEqual:@"TEXT"],"explicit text-only metadata chooses TEXT");
    CHECK([[LMContentParser preferredLyricsFormatForTrack:sync] isEqual:@"LRC"],"available synchronized metadata keeps LRC");
    CHECK([[LMContentParser preferredLyricsFormatForTrack:MetadataTrack([[[NSNumber alloc] initWithBool:NO] autorelease],[[[NSNumber alloc] initWithBool:YES] autorelease])] isEqual:@"TEXT"],"decoder-style boolean objects remain valid hints");
    for(id track in [NSArray arrayWithObjects:MetadataTrack(nil,[NSNumber numberWithBool:YES]),MetadataTrack([NSNumber numberWithBool:NO],nil),MetadataTrack([NSNumber numberWithBool:NO],[NSNumber numberWithBool:NO]),MetadataTrack(@0,@1),MetadataTrack(@"false",@"true"),MetadataTrack([NSNull null],[NSNumber numberWithBool:YES]),[NSDictionary dictionaryWithObject:[NSNull null] forKey:@"lyricsInfo"],[NSDictionary dictionary],[NSNull null],nil])
        CHECK([[LMContentParser preferredLyricsFormatForTrack:track] isEqual:@"LRC"],"missing/malformed/nonboolean hints keep conservative LRC");
    LMContentClient *client=Client();NSString *cdn=@"https://music-lyrics.s3-private.mds.yandex.net/fixture";
    __block id result=nil;__block NSError *failure=nil;LMAPICompletion receive=^(id r,NSError *e){[result release];result=[r retain];[failure release];failure=[e retain];};
    Reset();LyricsMetadata(cdn);Body(@"plain first");[client lyricsForTrack:plain completion:receive];
    CHECK(result && !failure && [[result objectForKey:@"format"] isEqual:@"TEXT"] && requests.count==2,"text-only track starts with TEXT and succeeds");
    CHECK([[[requests objectAtIndex:0] URL].query rangeOfString:@"format=TEXT"].location!=NSNotFound,"metadata-guided first request is TEXT");
    [client lyricsForTrack:plain completion:receive];CHECK(requests.count==2,"same metadata preference hits bounded cache");
    LyricsMetadata(cdn);Body(@"[00:01]sync later");[client lyricsForTrack:sync completion:receive];
    CHECK(requests.count==4 && [[result objectForKey:@"format"] isEqual:@"LRC"],"TEXT cache cannot suppress later synchronized request");
    CHECK([[[requests objectAtIndex:2] URL].query rangeOfString:@"format=LRC"].location!=NSNotFound,"changed preference requests LRC");
    [client lyricsForTrackID:@"123" completion:receive];CHECK(requests.count==4,"legacy TrackID caller retains LRC preference/cache");
    LyricsMetadata(cdn);Body(@"plain again");[client lyricsForTrack:plain completion:receive];
    CHECK(requests.count==6 && [[result objectForKey:@"format"] isEqual:@"TEXT"],"format-aware cache still holds only one entry");
    fixtureToken=@"metadata-account-B";LyricsMetadata(cdn);Body(@"other account");[client lyricsForTrack:plain completion:receive];
    CHECK(requests.count==8 && [[result objectForKey:@"text"] isEqual:@"other account"],"format-aware entry remains account scoped");
    Reset();LyricsMetadata(cdn);Body(@"untimed fallback");[client lyricsForTrackID:@"123" completion:receive];
    CHECK([[result objectForKey:@"format"] isEqual:@"TEXT"],"legacy LRC response can cache untimed TEXT");
    LyricsMetadata(cdn);Body(@"[00:02]available sync");[client lyricsForTrack:sync completion:receive];
    CHECK(requests.count==4 && [[result objectForKey:@"format"] isEqual:@"LRC"],"explicit sync availability also bypasses cached TEXT from an earlier LRC fallback");
    Reset();LyricsMetadata(cdn);Body(@"");LyricsMetadata(cdn);Body(@"fallback after zero bytes");[client lyricsForTrackID:@"123" completion:receive];
    CHECK(result && !failure && requests.count==4 && [[result objectForKey:@"format"] isEqual:@"TEXT"],"zero-byte LRC resource falls back to TEXT once");
    Reset();LyricsMetadata(cdn);Body(@"");[client lyricsForTrack:plain completion:receive];
    CHECK(!result && failure.code==404 && requests.count==2 && [[failure.userInfo objectForKey:@"format"] isEqual:@"TEXT"],"zero-byte TEXT resource is unavailable without recursion");
    Reset();Body(@"");[client lyricsForTrackID:@"123" completion:receive];
    CHECK(!result && failure.code==4 && requests.count==1 && [[failure.userInfo objectForKey:@"stage"] isEqual:@"metadata"],"zero-byte metadata stays malformed and never triggers TEXT fallback");
    Reset();HTTPFailure(403);[client lyricsForTrack:plain completion:receive];
    CHECK(!result && failure.code==403 && requests.count==1 && [[failure.userInfo objectForKey:@"format"] isEqual:@"TEXT"],"metadata-guided TEXT403 never blindly retries another format");
    Reset();
}
static void TestLyricsResourcePolicy(void) {
    NSArray *hosts=[NSArray arrayWithObjects:@"music-lyrics.s3-private.mds.yandex.net",@"music-lyrics.s3.mds.yandex.net",@"storage.mds.yandex.net",nil];
    for(NSString *host in hosts) {
        Reset();NSString *address=[NSString stringWithFormat:@"https://%@/PRIVATE-PATH?X-Amz-Signature=PRIVATE-SIGNATURE",host];
        NSError *validation=nil;CHECK([LMContentParser lyricsResourceURLForString:address error:&validation]!=nil && !validation,"existing shared trusted media families accept lyrics signed resources");
        LyricsMetadata(address);Body(@"[00:01]Fixture text");__block NSDictionary *result=nil;__block NSError *error=nil;
        [Client() lyricsForTrackID:@"123" completion:^(id r,NSError *e){[result release];result=[r retain];[error release];error=[e retain];}];
        CHECK(result && !error && requests.count==2,"trusted metadata flows through real lyrics client to alias resource");
        NSURLRequest *resource=requests.count>1?[requests objectAtIndex:1]:nil;
        CHECK([[resource.URL host] isEqual:host] && ![resource valueForHTTPHeaderField:@"Authorization"] && ![resource valueForHTTPHeaderField:@"X-Yandex-Music-Client"],"each alias CDN request excludes OAuth and client marker");
    }
    NSArray *bad=[NSArray arrayWithObjects:@"http://music-lyrics.s3.mds.yandex.net/PRIVATE-PATH?sig=PRIVATE-SIGNATURE",@"https://music-lyrics.s3.mds.yandex.net.evil.test/PRIVATE-PATH?sig=PRIVATE-SIGNATURE",@"https://evilmds.yandex.net/PRIVATE-PATH?sig=PRIVATE-SIGNATURE",@"https://user:PRIVATE-PASSWORD@storage.mds.yandex.net/PRIVATE-PATH?sig=PRIVATE-SIGNATURE",@"https://storage.mds.yandex.net/PRIVATE-PATH?sig=PRIVATE-SIGNATURE#PRIVATE-FRAGMENT",@"https://storage.mds.yandex.net:444/PRIVATE-PATH?sig=PRIVATE-SIGNATURE",@"https://localhost/PRIVATE-PATH?sig=PRIVATE-SIGNATURE",@"https://127.0.0.1/PRIVATE-PATH?sig=PRIVATE-SIGNATURE",@"https://api.music.yandex.net/PRIVATE-PATH?sig=PRIVATE-SIGNATURE",@"https://oauth.yandex.ru/PRIVATE-PATH?sig=PRIVATE-SIGNATURE",@"https://avatars.yandex.net/PRIVATE-PATH?sig=PRIVATE-SIGNATURE",@"https://storage.mds.yandex.net./PRIVATE-PATH?sig=PRIVATE-SIGNATURE",@"https://storage..mds.yandex.net/PRIVATE-PATH?sig=PRIVATE-SIGNATURE",nil];
    for(NSString *address in bad) {
        NSError *error=nil;CHECK(![LMContentParser lyricsResourceURLForString:address error:&error] && error.code==1,"unsafe or non-resource lyrics address is rejected");
        CHECK([error.userInfo objectForKey:@"urlRejectionReason"] && [error.userInfo objectForKey:@"scheme"] && [error.userInfo objectForKey:@"host"] && [error.userInfo objectForKey:@"port"],"rejected address exposes bounded scheme host port and reason only");
        CHECK([[error.userInfo description] rangeOfString:@"PRIVATE"].location==NSNotFound && [error.localizedDescription rangeOfString:@"https://"].location==NSNotFound,"URL errors never retain path query credentials fragment or full URL");
        Reset();LyricsMetadata(address);__block BOOL rejected=NO;[Client() lyricsForTrackID:@"123" completion:^(id r,NSError *e){rejected=!r && e.code==1;}];
        CHECK(rejected && requests.count==1,"actual client rejects unsafe metadata resource before network request");
    }
    NSError *error=nil;CHECK([LMContentParser lyricsResourceURLForString:@"https://storage.mds.yandex.net:443/a?sig=fixture" error:&error]!=nil,"explicit default TLS port remains accepted");
    CHECK(![LMContentParser lyricsResourceURLForString:(id)[NSNull null] error:&error] && [[error.userInfo description] rangeOfString:@"null"].location==NSNotFound,"non-string URL rejects with safe structural diagnostics");
}
static BOOL observeDiskThread, diskStayedOffMain=YES;
@interface LMObservedDiskCache : LMDiskCache @end
@implementation LMObservedDiskCache
- (NSData *)dataForKey:(NSString *)key maxBytes:(NSUInteger)maximum {if(observeDiskThread && [NSThread isMainThread])diskStayedOffMain=NO;return [super dataForKey:key maxBytes:maximum];}
- (BOOL)storeData:(NSData *)data forKey:(NSString *)key generation:(NSUInteger)generation {if(observeDiskThread && [NSThread isMainThread])diskStayedOffMain=NO;return [super storeData:data forKey:key generation:generation];}
@end
static void TestDiskContent(void) {
    Reset();
    NSString *directory=[NSTemporaryDirectory() stringByAppendingPathComponent:[[NSProcessInfo processInfo] globallyUniqueString]];
    observeDiskThread=YES;
    LMDiskCache *cache=[[LMObservedDiskCache alloc] initWithDirectory:directory byteLimit:4*1024*1024];
    LMContentClient *client=[[LMContentClient alloc] initWithCache:cache];
    __block id result=nil;__block NSUInteger callbacks=0;__block BOOL onMain=NO;
    LMAPICompletion completion=^(id value,NSError *error){(void)error;[result release];result=[value retain];callbacks++;onMain=[NSThread isMainThread];};
    Body(@"cover disk bytes");[client coverForURI:@"avatars.yandex.net/disk/%%" completion:completion];Pump();
    CHECK(callbacks==1 && onMain && requests.count==1,"disk cold cover callback arrives on main");
    [client release];client=[[LMContentClient alloc] initWithCache:cache];
    [client coverForURI:@"avatars.yandex.net/disk/%%" completion:completion];Pump();
    CHECK(requests.count==1 && [result length]==16,"new content client reads warm cover disk without network");
    NSString *cdn=@"https://storage.mds.yandex.net/fixture";
    LyricsMetadata(cdn);Body(@"[00:01]disk lyric");[client lyricsForTrackID:@"123" completion:completion];Pump();
    [client release];client=[[LMContentClient alloc] initWithCache:cache];
    [client lyricsForTrackID:@"123" completion:completion];Pump();
    CHECK(requests.count==3 && [[result objectForKey:@"text"] isEqual:@"disk lyric"],"lyrics survive client restart in account-scoped disk cache");
    [cache clear];[client lyricsForTrackID:@"123" completion:completion];Pump();
    CHECK(requests.count==4,"disk clear also invalidates client memory entry");
    CHECK(diskStayedOffMain,"real content disk reads and writes stay off main thread");observeDiskThread=NO;
    NSString *key=[LMDiskCache keyForKind:@"lyrics" identifier:@"123|LRC" accountToken:fixtureToken];
    NSArray *invalid=[NSArray arrayWithObjects:[@"corrupt plist bytes" dataUsingEncoding:NSUTF8StringEncoding],[NSDictionary dictionaryWithObjectsAndKeys:@42,@"text",@"LRC",@"format",[NSArray array],@"lines",nil],
        [NSDictionary dictionaryWithObjectsAndKeys:@"bad",@"text",@"LRC",@"format",[NSArray arrayWithObject:@42],@"lines",nil],nil];
    for(id malformed in invalid){
        [client purgePlayerCache];NSData *bytes=[malformed isKindOfClass:[NSData class]]?malformed:[NSPropertyListSerialization dataWithPropertyList:malformed format:NSPropertyListBinaryFormat_v1_0 options:0 error:NULL];[cache storeData:bytes forKey:key generation:cache.generation];
        NSUInteger before=requests.count;LyricsMetadata(cdn);Body(@"refetched");[client lyricsForTrackID:@"123" completion:completion];Pump();
        CHECK(requests.count==before+2 && [[result objectForKey:@"text"] isEqual:@"refetched"],"malformed cached lyric shape refetches safely");
    }
    [cache clear];[client purgePlayerCache];NSUInteger before=callbacks;
    LMContentRequest *handle=[client lyricsForTrackID:@"789" completion:completion];[handle cancel];Pump();
    CHECK(handle.isCancelled && callbacks==before,"cancelled disk lookup suppresses callback and network chain");
    fixtureToken=nil;before=requests.count;[client lyricsForTrackID:@"123" completion:completion];Pump();
    CHECK(requests.count==before && !result,"no token denies disk lyrics without network");
    [client release];[cache release];[[NSFileManager defaultManager] removeItemAtPath:directory error:NULL];Reset();
}
static void TestArtworkLifecycle(void) {
    Reset();
    LMContentClient *client=[[LMContentClient alloc] initWithCache:nil];
    LMArtworkLoader *loader=[[LMArtworkLoader alloc] initWithClient:client];
    __block id result=nil;__block NSError *failure=nil;__block NSUInteger callbacks=0;
    LMAPICompletion completion=^(id value,NSError *error){[result release];result=[value retain];[failure release];failure=[error retain];callbacks++;};
    NSString *a=@"avatars.yandex.net/current-A/%%",*b=@"avatars.yandex.net/current-B/%%";
    Body(@"cover-A");[loader loadURI:a completion:completion];Pump();
    CHECK([result isEqual:[@"cover-A" dataUsingEncoding:NSUTF8StringEncoding]] && callbacks==1 && !failure,"current artwork initially loads through production content client");
    [loader cancel];[client purgePlayerCache];
    [loader loadURI:@"https://avatars.yandex.net/current-A/200x200" completion:completion];Pump();
    CHECK(requests.count==1 && callbacks==2 && !failure,"lock/unlock retains current artwork despite purged client cache and unavailable network");
    Missing(-26624);[loader loadURI:b completion:completion];Pump();
    CHECK(!result && failure.code==-26624 && requests.count==2,"changing track does not display previous cover after connection failure");
    Body(@"cover-B");[loader loadURI:b completion:completion];Pump();
    CHECK([result isEqual:[@"cover-B" dataUsingEncoding:NSUTF8StringEncoding]] && requests.count==3 && !failure,"foreground retry recovers an incomplete current cover");
    [loader cancel];[client purgePlayerCache];[loader loadURI:b completion:completion];Pump();
    CHECK(requests.count==3 && !failure && result,"second lock/unlock reuses the completed current cover without networking");
    deferReplies=YES;Body(@"stale-C");[loader loadURI:@"avatars.yandex.net/current-C/%%" completion:completion];Pump();
    CHECK(pending.count==1 && [loader isLoading],"incomplete artwork request is pending before suspension or audio phase changes");
    NSUInteger before=callbacks;[loader cancel];Body(@"fresh-D");[loader loadURI:@"avatars.yandex.net/current-D/%%" completion:completion];Pump();
    CHECK(pending.count==2 && [loader isLoading],"new selection starts a replacement request after suspension");
    Deliver(0);Pump();CHECK(callbacks==before,"late pre-lock callback cannot overwrite current artwork");
    Deliver(0);Pump();CHECK(callbacks==before+1 && [result isEqual:[@"fresh-D" dataUsingEncoding:NSUTF8StringEncoding]],"only the latest current artwork callback reaches Player");
    CHECK(![loader isLoading],"completed artwork is distinguished from a pending load without starting another request");
    deferReplies=NO;[loader loadURI:nil completion:completion];
    CHECK(!loader.URI && !result && failure,"missing current artwork clears previous identity and bytes");
    Body(@"again-D");[loader loadURI:@"avatars.yandex.net/current-D/%%" completion:completion];Pump();
    CHECK(result && !failure,"artwork reloads after clearing track identity");
    [loader cancel];[loader release];[client release];[result release];[failure release];Reset();
}
static void TestCachedMetadataWithoutAudio(void) {
    Reset();
    NSString *directory=[NSTemporaryDirectory() stringByAppendingPathComponent:[[NSProcessInfo processInfo] globallyUniqueString]];
    LMDiskCache *cache=[[LMDiskCache alloc] initWithDirectory:directory byteLimit:4*1024*1024];
    LMContentClient *client=[[LMContentClient alloc] initWithCache:cache];
    NSDictionary *track=@{@"id":@"123",@"title":@"Selected B",@"coverUri":@"avatars.yandex.net/selected-B/%%"};
    __block NSUInteger callbacks=0;__block id cover=nil,lyrics=nil;
    Body(@"cached cover B");[client coverForURI:[track objectForKey:@"coverUri"] completion:^(id value,NSError *error){(void)value;(void)error;callbacks++;}];
    for(unsigned i=0;i<20 && callbacks<1;i++)Pump();
    LyricsMetadata(@"https://storage.mds.yandex.net/selected-B");Body(@"[00:01]Selected B words");
    [client lyricsForTrack:track completion:^(id value,NSError *error){(void)value;(void)error;callbacks++;}];
    for(unsigned i=0;i<20 && callbacks<2;i++)Pump();
    CHECK(callbacks==2 && requests.count==3,"cover and words are warm independently of audio");
    [client release];client=[[LMContentClient alloc] initWithCache:cache];
    LMPlaybackSelection *selection=[[LMPlaybackSelection alloc] init];
    CHECK([selection selectTrack:track position:0 generation:100 flipRight:NO],"selection can begin without any audio file");
    CHECK([[selection.track objectForKey:@"title"]isEqual:@"Selected B"] && [selection.state isEqual:@"preparing"],"selected metadata is available before asynchronous audio readiness");
    NSString *audioKey=[LMDiskCache keyForKind:@"audio" identifier:@"123" accountToken:fixtureToken];
    CHECK(![cache fileURLForKey:audioKey],"the selected track has no complete cached MP3");
    [client coverForURI:[track objectForKey:@"coverUri"] completion:^(id value,NSError *error){(void)error;cover=[value retain];callbacks++;}];
    [client lyricsForTrack:track completion:^(id value,NSError *error){(void)error;lyrics=[value retain];callbacks++;}];
    for(unsigned i=0;i<20 && callbacks<4;i++)Pump();
    CHECK(callbacks==4 && [cover isKindOfClass:[NSData class]] && [[lyrics objectForKey:@"text"]isEqual:@"Selected B words"],"both cached metadata results arrive while selected audio is pending");
    CHECK(requests.count==3 && [selection.state isEqual:@"preparing"],"metadata cache hits make no network request and do not require or complete audio");
    CHECK(![selection transitionTo:@"ready" position:8 generation:99] && [selection.state isEqual:@"preparing"],"late audio from an earlier selection cannot complete this page");
    CHECK([selection transitionTo:@"ready" position:0 generation:100],"only selected audio readiness advances the page state");
    [selection release];[cover release];[lyrics release];[client release];[cache release];
    [[NSFileManager defaultManager] removeItemAtPath:directory error:NULL];Reset();
}
int main(void) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new]; requests=[NSMutableArray new];fixtures=[NSMutableArray new];pending=[NSMutableArray new];
    TestCachedMetadataWithoutAudio();TestArtworkLifecycle();TestDiskContent();TestMetadataFormat();TestLRC();TestCovers();TestLyricsRequests();TestLyricsErrorClassification();TestSessionCache();TestLyricsProtocolEvidence();TestLyricsClockDiagnostic();TestLyricsResourcePolicy();
    printf("Content contract checks: %u, failures: %u\n",checks,failures);
    [requests release];[fixtures release];[pending release];[pool drain];return failures?1:0;
}
