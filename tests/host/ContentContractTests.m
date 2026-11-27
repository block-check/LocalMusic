#import <Foundation/Foundation.h>
#import "LMContentClient.h"
#import "LMHTTPTransport.h"
#import "LMCredentials.h"
#include <math.h>

static NSMutableArray *requests, *fixtures;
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
    completion([fixture objectForKey:@"data"],[fixture objectForKey:@"response"],[fixture objectForKey:@"error"]); return nil;
}
+ (NSOperation *)downloadURL:(NSURL *)url toPath:(NSString *)path completion:(LMHTTPCompletion)completion { return nil; }
+ (BOOL)streamRequest:(NSURLRequest *)request response:(BOOL (^)(NSHTTPURLResponse *))response data:(BOOL (^)(NSData *))data cancelled:(BOOL (^)(void))cancelled error:(NSError **)error { return NO; }
@end
static void Reset(void) { [requests removeAllObjects]; [fixtures removeAllObjects]; fixtureToken = @"fixture_only_token"; }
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
    [[LMContentClient sharedClient] lyricsForTrackID:@"123" completion:^(id value,NSError *error){result=value;failure=error;}];
    CHECK(!result && failure.code==404 && [requests count]==2,"real HTTP404 status becomes unavailable after one TEXT fallback");
    CHECK([[failure localizedDescription] rangeOfString:@"token" options:NSCaseInsensitiveSearch].location==NSNotFound,"missing lyrics never blames token");
    for (NSNumber *status in [NSArray arrayWithObjects:@401,@403,@500,@502,nil]) {
        Reset(); HTTPFailure([status integerValue]); result=nil;failure=nil;
        [[LMContentClient sharedClient] lyricsForTrackID:@"123" completion:^(id value,NSError *error){result=value;failure=error;}];
        CHECK(!result && failure.code==[status integerValue] && [requests count]==1,"API HTTPauth/permission/server status remains distinct without fallback");
        CHECK([failure.domain isEqual:@"LocalMusic.Content"] && [[failure localizedDescription] rangeOfString:@"token" options:NSCaseInsensitiveSearch].location==NSNotFound,"HTTPerrors use lyrics-specific message without token-invalid claim");
        CHECK([fixtureToken isEqual:@"fixture_only_token"],"lyrics failure never removes account credentials");
    }
    NSArray *errors=[NSArray arrayWithObjects:@"internal-error",[NSNull null],@42,[NSArray array], [NSDictionary dictionaryWithObject:@"something-new" forKey:@"name"], [NSDictionary dictionaryWithObject:[NSNull null] forKey:@"name"],nil];
    for (id apiError in errors) {
        Reset(); JSON([NSDictionary dictionaryWithObject:apiError forKey:@"error"]); result=nil;failure=nil;
        [[LMContentClient sharedClient] lyricsForTrackID:@"123" completion:^(id value,NSError *error){result=value;failure=error;}];
        CHECK(!result && failure.code==4 && [requests count]==1,"unknown or malformed APIerror is generic, never fabricated401");
        CHECK([fixtureToken isEqual:@"fixture_only_token"],"unknown APIerror preserves credentials");
    }
    for (id apiError in [NSArray arrayWithObjects:@"not-found",[NSDictionary dictionaryWithObject:@"lyrics-not-found" forKey:@"name"],nil]) {
        Reset(); JSON([NSDictionary dictionaryWithObject:apiError forKey:@"error"]); HTTPFailure(404); result=nil;failure=nil;
        [[LMContentClient sharedClient] lyricsForTrackID:@"123" completion:^(id value,NSError *error){result=value;failure=error;}];
        CHECK(!result && failure.code==404 && [requests count]==2,"explicit missing APIenvelope uses one fallback, not authorization");
    }
    for (NSNumber *status in [NSArray arrayWithObjects:@401,@403,nil]) {
        Reset(); LyricsMetadata(cdn); HTTPFailure([status integerValue]); result=nil;failure=nil;
        [[LMContentClient sharedClient] lyricsForTrackID:@"123" completion:^(id value,NSError *error){result=value;failure=error;}];
        CHECK(!result && failure.code==403 && [requests count]==2,"signed CDN401/403 means unavailable download, not OAuth401");
        CHECK([[failure localizedDescription] rangeOfString:@"expired"].location!=NSNotFound && [fixtureToken isEqual:@"fixture_only_token"],"signed URL failure has accurate message and preserves account");
        CHECK([[requests lastObject] valueForHTTPHeaderField:@"Authorization"]==nil,"failed CDN request still has no OAuth");
    }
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
    [[LMContentClient sharedClient] coverForURI:[good objectAtIndex:0] completion:^(id value,NSError *error){result=value;failure=error;}];
    CHECK([result isKindOfClass:[NSData class]] && failure == nil && [requests count] == 1, "cover fetch returns raw NSData");
    CHECK([[requests lastObject] valueForHTTPHeaderField:@"Authorization"] == nil, "cover request contains no OAuth");
    Reset(); Missing(404); result = nil; failure = nil;
    [[LMContentClient sharedClient] coverForURI:[good objectAtIndex:0] completion:^(id value,NSError *error){result=value;failure=error;}];
    CHECK(!result && failure.code == 404, "cover missing error propagated");
}
static void TestLyricsRequests(void) {
    CHECK([[LMContentParser lyricsSignatureForTrackID:@"123" timestamp:1700000000ULL] isEqual:@"0Vud0sSibSPxZ9g889XHJBtHLa1dj/Cn39Hi8FCKB3g="], "independent Python hashlib HMAC/base64 vector");
    CHECK([[LMContentParser lyricsSignatureForTrackID:@"000123:456" timestamp:1700000000ULL] isEqual:[LMContentParser lyricsSignatureForTrackID:@"123" timestamp:1700000000ULL]], "album suffix and leading zero normalization");
    NSString *cdn = @"https://music-lyrics.s3-private.mds.yandex.net/test?signature=fixture";
    Reset(); LyricsMetadata(cdn); Body(@"[00:01.25]Fixture words"); __block NSDictionary *lyrics = nil; __block NSError *failure = nil;
    [[LMContentClient sharedClient] lyricsForTrackID:@"123:456" completion:^(id result,NSError *error){lyrics=result;failure=error;}];
    CHECK(lyrics && !failure && [[lyrics objectForKey:@"format"] isEqual:@"LRC"] && [requests count]==2, "lyrics metadata then synchronized payload");
    NSURLRequest *api = [requests objectAtIndex:0], *resource = [requests objectAtIndex:1];
    CHECK([api.URL.host isEqual:@"api.music.yandex.net"] && [api.URL.path isEqual:@"/tracks/123/lyrics"], "lyrics authenticated exact API origin");
    CHECK([[api valueForHTTPHeaderField:@"Authorization"] isEqual:@"OAuth fixture_only_token"] && [resource valueForHTTPHeaderField:@"Authorization"]==nil, "OAuth isolated from signed CDN request");
    NSMutableDictionary *query = [NSMutableDictionary dictionary];
    for (NSString *pair in [api.URL.query componentsSeparatedByString:@"&"]) {
        NSRange equal = [pair rangeOfString:@"="]; if (equal.location != NSNotFound) [query setObject:[[pair substringFromIndex:equal.location+1] stringByReplacingPercentEscapesUsingEncoding:NSUTF8StringEncoding] forKey:[pair substringToIndex:equal.location]];
    }
    CHECK([[query objectForKey:@"format"] isEqual:@"LRC"] && [[query objectForKey:@"sign"] isEqual:[LMContentParser lyricsSignatureForTrackID:@"123" timestamp:[[query objectForKey:@"timeStamp"] longLongValue]]], "timestamp signature correctly percent-encoded in request");
    Reset(); Missing(404); LyricsMetadata(cdn); Body(@"Plain words"); lyrics=nil; failure=nil;
    [[LMContentClient sharedClient] lyricsForTrackID:@"123" completion:^(id result,NSError *error){lyrics=result;failure=error;}];
    CHECK(lyrics && !failure && [[lyrics objectForKey:@"format"] isEqual:@"TEXT"] && [requests count]==3, "404 LRC falls back to TEXT once");
    CHECK([[[requests objectAtIndex:1] URL].query rangeOfString:@"format=TEXT"].location != NSNotFound, "fallback asks correct format");
    Reset(); LyricsMetadata(cdn); Body(@" \n"); LyricsMetadata(cdn); Body(@"Fallback after empty LRC"); lyrics=nil; failure=nil;
    [[LMContentClient sharedClient] lyricsForTrackID:@"123" completion:^(id result,NSError *error){lyrics=result;failure=error;}];
    CHECK(lyrics && !failure && [[lyrics objectForKey:@"format"] isEqual:@"TEXT"] && [requests count]==4, "empty LRC payload falls back to TEXT once");
    Reset(); Body(@"not json"); lyrics=nil; failure=nil;
    [[LMContentClient sharedClient] lyricsForTrackID:@"123" completion:^(id result,NSError *error){lyrics=result;failure=error;}];
    CHECK(!lyrics && failure && [requests count]==1, "malformed lyrics JSON fails without fallback");
    Reset(); Missing(404); Missing(404); lyrics=nil; failure=nil;
    [[LMContentClient sharedClient] lyricsForTrackID:@"123" completion:^(id result,NSError *error){lyrics=result;failure=error;}];
    CHECK(!lyrics && failure.code==404 && [requests count]==2, "both formats absent stop without recursion");
    Reset(); Missing(401); lyrics=nil; failure=nil;
    [[LMContentClient sharedClient] lyricsForTrackID:@"123" completion:^(id result,NSError *error){lyrics=result;failure=error;}];
    CHECK(!lyrics && failure.code==401 && [requests count]==1, "auth failure never retries TEXT");
    NSArray *bad = [NSArray arrayWithObjects:@"https://evil.test/a", @"https://music-lyrics.s3-private.mds.yandex.net.evil.test/a", @"http://music-lyrics.s3-private.mds.yandex.net/a", @"https://u@music-lyrics.s3-private.mds.yandex.net/a", nil];
    for (NSString *url in bad) {
        Reset(); LyricsMetadata(url); lyrics=nil; failure=nil;
        [[LMContentClient sharedClient] lyricsForTrackID:@"123" completion:^(id result,NSError *error){lyrics=result;failure=error;}];
        CHECK(!lyrics && failure && [requests count]==1, "hostile lyrics CDN rejected locally");
    }
    Reset(); fixtureToken=nil; lyrics=nil; failure=nil;
    [[LMContentClient sharedClient] lyricsForTrackID:@"123" completion:^(id result,NSError *error){lyrics=result;failure=error;}];
    CHECK(!lyrics && failure.code==401 && ![requests count], "missing OAuth fails locally");
    NSArray *invalidIDs = [NSArray arrayWithObjects:@"../x", @"1&x=2", @"-1", @"0", [NSNull null], @"1:2:3", @"18446744073709551616", nil];
    for (id identifier in invalidIDs) {
        Reset(); failure=nil;
        [[LMContentClient sharedClient] lyricsForTrackID:identifier completion:^(id result,NSError *error){failure=error;}];
        CHECK(failure && ![requests count], "invalid track ID never reaches network");
    }
}
int main(void) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new]; requests=[NSMutableArray new];fixtures=[NSMutableArray new];
    TestLRC();TestCovers();TestLyricsRequests();TestLyricsErrorClassification();
    printf("Content contract checks: %u, failures: %u\n",checks,failures);
    [requests release];[fixtures release];[pool drain];return failures?1:0;
}
