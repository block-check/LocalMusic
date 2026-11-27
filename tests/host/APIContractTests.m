#import <Foundation/Foundation.h>
#import "LMAPIClient.h"
#import "LMCredentials.h"
#import "LMHTTPTransport.h"

static NSMutableArray *requests;
static NSMutableArray *fixtures;
static NSString *token = @"local-test-token";
static int failures = 0, checks = 0;
#define CHECK(condition, message) do { checks++; if (!(condition)) { failures++; fprintf(stderr, "FAIL: %s\n", message); } } while (0)

/* Replace only external effects. The real API implementation, Foundation JSON,
 * XML, URL encoding, MD5 and production host rules execute in this process. */
@implementation LMCredentials
+ (NSString *)token { return token; }
+ (BOOL)setToken:(NSString *)value error:(NSError **)error { (void)error; token = value; return YES; }
+ (void)deleteToken { token = nil; }
@end

@implementation LMHTTPTransport
+ (NSOperation *)sendRequest:(NSURLRequest *)request completion:(LMHTTPCompletion)completion {
    [requests addObject:[[request copy] autorelease]];
    if (![fixtures count]) {
        completion(nil, nil, [NSError errorWithDomain:@"Tests" code:1 userInfo:nil]); return nil;
    }
    NSDictionary *fixture = [[[fixtures objectAtIndex:0] retain] autorelease];
    [fixtures removeObjectAtIndex:0];
    completion([fixture objectForKey:@"data"], nil, [fixture objectForKey:@"error"]);
    return nil;
}
+ (NSOperation *)downloadURL:(NSURL *)url toPath:(NSString *)path completion:(LMHTTPCompletion)completion { return nil; }
+ (BOOL)streamRequest:(NSURLRequest *)request response:(BOOL (^)(NSHTTPURLResponse *))response data:(BOOL (^)(NSData *))data cancelled:(BOOL (^)(void))cancelled error:(NSError **)error { return NO; }
@end

static void Reset(void) { [requests removeAllObjects]; [fixtures removeAllObjects]; token = @"local-test-token"; }
static void Raw(NSString *body) { [fixtures addObject:[NSDictionary dictionaryWithObject:[body dataUsingEncoding:NSUTF8StringEncoding] forKey:@"data"]]; }
static void JSON(id object) {
    [fixtures addObject:[NSDictionary dictionaryWithObject:[NSJSONSerialization dataWithJSONObject:object options:0 error:NULL] forKey:@"data"]];
}
static void Envelope(id result) { JSON([NSDictionary dictionaryWithObject:result forKey:@"result"]); }
static NSDictionary *DownloadInfo(NSString *url, BOOL direct, BOOL preview, NSInteger bitrate) {
    return [NSDictionary dictionaryWithObjectsAndKeys:@"mp3", @"codec", url, @"downloadInfoUrl", [NSNumber numberWithBool:direct], @"direct", [NSNumber numberWithBool:preview], @"preview", [NSNumber numberWithInteger:bitrate], @"bitrateInKbps", nil];
}

static void TestSearch(void) {
    LMAPIClient *api = [LMAPIClient sharedClient];
    NSArray *types = [NSArray arrayWithObjects:@"tracks", @"artists", @"albums", @"playlists", nil];
    NSArray *singular = [NSArray arrayWithObjects:@"track", @"artist", @"album", @"playlist", nil];
    for (NSUInteger i = 0; i < [types count]; i++) {
        Reset(); Envelope([NSDictionary dictionaryWithObject:@"ok" forKey:@"value"]);
        __block BOOL called = NO;
        [api searchText:@"тест &x=1/#?" type:[types objectAtIndex:i] completion:^(id result, NSError *error) {
            called = YES; CHECK(error == nil && [[result objectForKey:@"value"] isEqual:@"ok"], "search result unwrapped");
        }];
        CHECK(called && [requests count] == 1, "one authenticated search request");
        NSURLRequest *request = [requests lastObject];
        CHECK([request.URL.host isEqualToString:@"api.music.yandex.net"], "search goes directly to exact Yandex host");
        CHECK([[request valueForHTTPHeaderField:@"Authorization"] isEqualToString:@"OAuth local-test-token"], "API token header");
        NSString *url = request.URL.absoluteString;
        CHECK([url rangeOfString:[@"type=" stringByAppendingString:[singular objectAtIndex:i]]].location != NSNotFound, "singular API type mapping");
        CHECK([url rangeOfString:@"%26x%3D1%2F%23%3F" options:NSCaseInsensitiveSearch].location != NSNotFound, "reserved query characters escaped");
    }
    Reset(); token = nil;
    __block BOOL rejected = NO;
    [api accountStatusWithCompletion:^(id result, NSError *error) { rejected = result == nil && error != nil; }];
    CHECK(rejected && [requests count] == 0, "missing token never sends request");
    Reset(); rejected = NO;
    [api searchText:@"x" type:@"bad" completion:^(id result, NSError *error) { rejected = error != nil; }];
    CHECK(rejected && [requests count] == 0, "invalid search type rejected locally");
    Reset(); rejected = NO;
    [api searchText:@"" type:@"tracks" completion:^(id result, NSError *error) { rejected = error != nil; }];
    CHECK(rejected && [requests count] == 0, "empty search rejected");
}

static void TestEnvelopes(void) {
    NSArray *bad = [NSArray arrayWithObjects:@"[]", @"not-json", @"{}", @"{\"result\":null}", @"{\"error\":{\"name\":\"unauthorized\"}}", nil];
    for (NSString *body in bad) {
        Reset(); Raw(body); __block BOOL rejected = NO;
        [[LMAPIClient sharedClient] accountStatusWithCompletion:^(id result, NSError *error) { rejected = !result && error; }];
        CHECK(rejected, "malformed/error/absent/null result rejects safely");
    }
    Reset();
    NSError *network = [NSError errorWithDomain:@"Fixture" code:42 userInfo:nil];
    [fixtures addObject:[NSDictionary dictionaryWithObject:network forKey:@"error"]];
    __block BOOL propagated = NO;
    [[LMAPIClient sharedClient] accountStatusWithCompletion:^(id result, NSError *error) { propagated = error == network; }];
    CHECK(propagated, "transport error propagated exactly");
}

static void TestMediaOrigins(void) {
    NSArray *good = [NSArray arrayWithObjects:@"https://storage.yandex.net/x", @"https://a.storage.yandex.net/x", @"https://a.strm.yandex.ru:443/x", nil];
    for (NSString *url in good) CHECK([LMAPIClient isAllowedMediaURL:[NSURL URLWithString:url]], "legitimate media origin accepted");
    NSArray *bad = [NSArray arrayWithObjects:@"http://storage.yandex.net/x", @"https://storage.yandex.net.evil.test/x", @"https://evilstorage.yandex.net/x", @"https://user:secret@storage.yandex.net/x", @"https://storage.yandex.net:444/x", @"https://127.0.0.1/x", @"https://untrusted.example.org/x", nil];
    for (NSString *url in bad) CHECK(![LMAPIClient isAllowedMediaURL:[NSURL URLWithString:url]], "bad/downgraded/credentialed origin rejected");
}

static void TestStreamResolution(void) {
    Reset();
    Envelope([NSArray arrayWithObjects:DownloadInfo(@"https://test.storage.yandex.net/preview", NO, YES, 64), DownloadInfo(@"https://test.storage.yandex.net/high", NO, NO, 320), DownloadInfo(@"https://test.storage.yandex.net/meta", NO, NO, 128), nil]);
    Raw(@"<download-info><host>test.storage.yandex.net</host><path>/resource/file.mp3</path><ts>1234567890</ts><s>abc</s></download-info>");
    __block NSURL *resolved = nil; __block NSError *failure = nil;
    [[LMAPIClient sharedClient] streamURLForTrackID:@"123" completion:^(id result, NSError *error) { resolved = result; failure = error; }];
    CHECK(!failure && [resolved.absoluteString isEqualToString:@"https://test.storage.yandex.net/get-mp3/11863abf5db8d1fe6133f075cc7f29e0/1234567890/resource/file.mp3"], "XML and public MD5 URL vector");
    CHECK([requests count] == 2, "API followed by metadata request");
    if ([requests count] == 2) {
        NSURLRequest *metadata = [requests objectAtIndex:1];
        CHECK([metadata.URL.path isEqualToString:@"/meta"], "modest bitrate chosen and preview excluded");
        CHECK([metadata valueForHTTPHeaderField:@"Authorization"] == nil, "OAuth never sent to metadata CDN");
    }
    Reset(); Envelope([NSArray arrayWithObject:DownloadInfo(@"https://evil.test/x", YES, NO, 128)]);
    __block BOOL rejected = NO;
    [[LMAPIClient sharedClient] streamURLForTrackID:@"123" completion:^(id result, NSError *error) { rejected = !result && error; }];
    CHECK(rejected && [requests count] == 1, "untrusted metadata host rejected without second request");
    Reset(); Envelope([NSArray arrayWithObject:DownloadInfo(@"https://test.storage.yandex.net/direct.mp3", YES, NO, 128)]);
    resolved = nil;
    [[LMAPIClient sharedClient] streamURLForTrackID:@"123" completion:^(id result, NSError *error) { resolved = result; }];
    CHECK([resolved.path isEqualToString:@"/direct.mp3"] && [requests count] == 1, "direct URL path");
    NSArray *badXML = [NSArray arrayWithObjects:@"garbage", @"<download-info/>", @"<download-info><host>evil.test</host><path>/x</path><ts>1</ts><s>a</s></download-info>", @"<download-info><host>test.storage.yandex.net</host><host>test.storage.yandex.net</host><path>/x</path><ts>1</ts><s>a</s></download-info>", nil];
    for (NSString *xml in badXML) {
        Reset(); Envelope([NSArray arrayWithObject:DownloadInfo(@"https://test.storage.yandex.net/meta", NO, NO, 128)]); Raw(xml); rejected = NO;
        [[LMAPIClient sharedClient] streamURLForTrackID:@"123" completion:^(id result, NSError *error) { rejected = !result && error; }];
        CHECK(rejected, "malformed or hostile download metadata rejected");
    }
}

static void TestHexAndJSONMetadata(void) {
    NSArray *bodies = [NSArray arrayWithObjects:
        @"<download-info><host>test.storage.yandex.net</host><path>/resource/file.mp3</path><ts>00060b44fb64eb6d</ts><s>abc</s></download-info>",
        @"{\"host\":\"test.storage.yandex.net\",\"path\":\"/resource/file.mp3\",\"ts\":\"00060b44fb64eb6d\",\"s\":\"abc\"}", nil];
    for (NSString *body in bodies) {
        Reset(); Envelope([NSArray arrayWithObject:DownloadInfo(@"https://storage.mds.yandex.net/meta", NO, NO, 128)]); Raw(body);
        __block NSURL *resolved = nil; __block NSError *failure = nil;
        [[LMAPIClient sharedClient] streamURLForTrackID:@"123" completion:^(id result, NSError *error) { resolved=result; failure=error; }];
        CHECK(!failure && [resolved.absoluteString isEqualToString:@"https://test.storage.yandex.net/get-mp3/11863abf5db8d1fe6133f075cc7f29e0/00060b44fb64eb6d/resource/file.mp3"], "XML and flat JSON retain hex timestamp and unchanged signature");
        CHECK([requests count]==2 && [[requests lastObject] valueForHTTPHeaderField:@"Authorization"]==nil, "JSON/XML metadata never receives OAuth");
    }
    NSArray *queryBodies = [NSArray arrayWithObjects:
        @"<download-info><host>test.storage.yandex.net</host><path>/resource/file.mp3?track-id=123&amp;play=false</path><ts>00060b44fb64eb6d</ts><s>abc</s></download-info>",
        @"{\"host\":\"test.storage.yandex.net\",\"path\":\"/resource/file.mp3?track-id=123&play=false\",\"ts\":\"00060b44fb64eb6d\",\"s\":\"abc\"}", nil];
    for (NSString *body in queryBodies) {
        Reset(); Envelope([NSArray arrayWithObject:DownloadInfo(@"https://test.storage.yandex.net/meta", NO, NO, 128)]); Raw(body);
        __block NSURL *resolved = nil; __block NSError *failure = nil;
        [[LMAPIClient sharedClient] streamURLForTrackID:@"123" completion:^(id result, NSError *error) { resolved = result; failure = error; }];
        CHECK(!failure && [resolved.absoluteString isEqualToString:@"https://test.storage.yandex.net/get-mp3/1991143e93e80390e2b022d9353791fc/00060b44fb64eb6d/resource/file.mp3?track-id=123&play=false"], "raw metadata path including query participates in the signature");
        CHECK([requests count] == 2 && [[requests lastObject] valueForHTTPHeaderField:@"Authorization"] == nil, "query-bearing metadata does not receive OAuth");
    }
    NSArray *keys=[NSArray arrayWithObjects:@"host",@"path",@"ts",@"s",nil];
    NSArray *badTypes=[NSArray arrayWithObjects:[NSNull null],@123,[NSArray array],[NSDictionary dictionary],@"",nil];
    for (NSString *key in keys) for (id value in badTypes) {
        NSMutableDictionary *fields=[NSMutableDictionary dictionaryWithObjectsAndKeys:@"test.storage.yandex.net",@"host",@"/resource/file.mp3",@"path",@"00060b44fb64eb6d",@"ts",@"abc",@"s",nil];
        [fields setObject:value forKey:key];
        Reset(); Envelope([NSArray arrayWithObject:DownloadInfo(@"https://test.storage.yandex.net/meta",NO,NO,128)]); JSON(fields);
        __block BOOL rejected=NO;
        [[LMAPIClient sharedClient] streamURLForTrackID:@"123" completion:^(id result,NSError *error) { rejected=!result && error.code==9; }];
        CHECK(rejected,"flat JSON requires nonempty bounded string fields without throwing");
    }
    NSArray *badFields=[NSArray arrayWithObjects:
        [NSArray arrayWithObjects:@"host",@"test.storage.yandex.net.evil.test",nil],
        [NSArray arrayWithObjects:@"host",@"user@test.storage.yandex.net",nil],
        [NSArray arrayWithObjects:@"path",@"/file.mp3#fragment",nil],
        [NSArray arrayWithObjects:@"path",@"/file\\path.mp3",nil],
        [NSArray arrayWithObjects:@"path",@"/file\r\nInjected: yes",nil],
        [NSArray arrayWithObjects:@"ts",@"00ab/../host",nil],
        [NSArray arrayWithObjects:@"ts",@"00ab?x=1",nil],
        [NSArray arrayWithObjects:@"ts",@"00az",nil],
        [NSArray arrayWithObjects:@"ts",[@"a" stringByPaddingToLength:65 withString:@"a" startingAtIndex:0],nil],
        [NSArray arrayWithObjects:@"s",[@"a" stringByPaddingToLength:16385 withString:@"a" startingAtIndex:0],nil],nil];
    for (NSArray *pair in badFields) {
        NSMutableDictionary *fields=[NSMutableDictionary dictionaryWithObjectsAndKeys:@"test.storage.yandex.net",@"host",@"/resource/file.mp3",@"path",@"00060b44fb64eb6d",@"ts",@"abc",@"s",nil];
        [fields setObject:[pair objectAtIndex:1] forKey:[pair objectAtIndex:0]];
        Reset(); Envelope([NSArray arrayWithObject:DownloadInfo(@"https://test.storage.yandex.net/meta",NO,NO,128)]); JSON(fields);
        __block BOOL rejected=NO;
        [[LMAPIClient sharedClient] streamURLForTrackID:@"123" completion:^(id result,NSError *error) { rejected=!result && error!=nil; }];
        CHECK(rejected,"metadata host/path/timestamp injection and field size limits reject");
    }
}

static void TestMalformedVariants(void) {
    NSArray *fields = [NSArray arrayWithObjects:@"preview", @"direct", @"bitrateInKbps", nil];
    NSArray *badTypes = [NSArray arrayWithObjects:[NSNull null], @"128", [NSDictionary dictionary], [NSArray array], nil];
    for (NSString *field in fields) for (id value in badTypes) {
        Reset();
        NSMutableDictionary *variant = [[DownloadInfo(@"https://test.storage.yandex.net/direct.mp3", YES, NO, 128) mutableCopy] autorelease];
        [variant setObject:value forKey:field];
        Envelope([NSArray arrayWithObject:variant]);
        __block BOOL rejected = NO;
        [[LMAPIClient sharedClient] streamURLForTrackID:@"123" completion:^(id result, NSError *error) {
            rejected = result == nil && error.code == 13;
        }];
        CHECK(rejected && [requests count] == 1, "malformed variant field rejected without CDN request or exception");
    }
    NSArray *badBitrates = [NSArray arrayWithObjects:[NSNumber numberWithInt:0], [NSNumber numberWithInt:-1], [NSNumber numberWithInt:10001], nil];
    for (NSNumber *value in badBitrates) {
        Reset();
        NSMutableDictionary *variant = [[DownloadInfo(@"https://test.storage.yandex.net/direct.mp3", YES, NO, 128) mutableCopy] autorelease];
        [variant setObject:value forKey:@"bitrateInKbps"];
        Envelope([NSArray arrayWithObject:variant]);
        __block BOOL rejected = NO;
        [[LMAPIClient sharedClient] streamURLForTrackID:@"123" completion:^(id result, NSError *error) { rejected = result == nil && error.code == 13; }];
        CHECK(rejected && [requests count] == 1, "out-of-range bitrate rejected");
    }
    Reset(); __block BOOL rejected = NO;
    [[LMAPIClient sharedClient] searchText:(id)[NSNull null] type:@"tracks" completion:^(id result, NSError *error) { rejected = result == nil && error != nil; }];
    CHECK(rejected && [requests count] == 0, "NSNull search rejected before any request");
}

static void TestCollectionRequests(void) {
    Reset(); Envelope([NSArray array]);
    [[LMAPIClient sharedClient] playlistsForUserID:@"123/../?x=1" completion:^(id r, NSError *e) {}];
    CHECK([[requests.lastObject URL].absoluteString rangeOfString:@"123%2F..%2F%3Fx%3D1" options:NSCaseInsensitiveSearch].location != NSNotFound, "user ID cannot inject a path or query");
    Reset(); __block BOOL rejected = NO;
    [[LMAPIClient sharedClient] tracksForIDs:[NSArray array] completion:^(id result, NSError *error) { rejected = error != nil; }];
    CHECK(rejected && [requests count] == 0, "empty track batch rejected");
    NSMutableArray *ids = [NSMutableArray array]; for (int i = 0; i < 101; i++) [ids addObject:@"1"];
    rejected = NO;
    [[LMAPIClient sharedClient] tracksForIDs:ids completion:^(id result, NSError *error) { rejected = error != nil; }];
    CHECK(rejected && [requests count] == 0, "oversized track batch rejected");
}

int main(void) {
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    requests = [[NSMutableArray alloc] init]; fixtures = [[NSMutableArray alloc] init];
    TestSearch(); TestEnvelopes(); TestMediaOrigins(); TestStreamResolution(); TestHexAndJSONMetadata(); TestMalformedVariants(); TestCollectionRequests();
    printf("API contract checks: %d, failures: %d\n", checks, failures);
    [requests release]; [fixtures release]; [pool drain];
    return failures ? 1 : 0;
}
