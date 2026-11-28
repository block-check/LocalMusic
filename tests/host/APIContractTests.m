#import <Foundation/Foundation.h>
#import "LMAPIClient.h"
#import "LMCredentials.h"
#import "LMHTTPTransport.h"
#include <Block.h>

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

static BOOL deferredTransport;
static NSMutableArray *pendingOperations;
static NSUInteger runningOperations;
@interface DeferredHTTP : NSOperation {
@public
    BOOL started, finished;
    LMHTTPCompletion callback;
}
- (id)initWithCompletion:(LMHTTPCompletion)completion;
- (void)reply:(NSData *)data error:(NSError *)error;
@end
static void PumpTransport(void) {
    for (DeferredHTTP *operation in pendingOperations) {
        if (runningOperations>=2) break;
        if (!operation->started && !operation->finished) { operation->started=YES; runningOperations++; }
    }
}
@implementation DeferredHTTP
- (id)initWithCompletion:(LMHTTPCompletion)completion { if ((self=[super init])) callback=Block_copy(completion); return self; }
- (void)cancel {
    [super cancel];
    if (!finished) { finished=YES; if (started) runningOperations--; [pendingOperations removeObjectIdenticalTo:self]; PumpTransport(); }
}
- (void)reply:(NSData *)data error:(NSError *)error {
    if (!finished) { finished=YES; if (started) runningOperations--; [pendingOperations removeObjectIdenticalTo:self]; PumpTransport(); }
    /* Intentionally permit a late callback even after cancellation. */
    callback(data,nil,error);
}
- (void)dealloc { Block_release(callback); [super dealloc]; }
@end
static NSData *JSONData(id value) { return [NSJSONSerialization dataWithJSONObject:value options:0 error:NULL]; }
static NSData *StreamInfo(BOOL direct) {
    NSDictionary *variant=[NSDictionary dictionaryWithObjectsAndKeys:@"mp3",@"codec",@128,@"bitrateInKbps",[NSNumber numberWithBool:NO],@"preview",[NSNumber numberWithBool:direct],@"direct",@"https://test.storage.yandex.net/meta",@"downloadInfoUrl",nil];
    return JSONData([NSDictionary dictionaryWithObject:[NSArray arrayWithObject:variant] forKey:@"result"]);
}
@implementation LMHTTPTransport
+ (NSOperation *)sendRequest:(NSURLRequest *)request completion:(LMHTTPCompletion)completion {
    [requests addObject:[[request copy] autorelease]];
    if (deferredTransport) {
        DeferredHTTP *operation=[[[DeferredHTTP alloc] initWithCompletion:completion] autorelease];
        [pendingOperations addObject:operation]; PumpTransport(); return operation;
    }
    if (![fixtures count]) {
        completion(nil, nil, [NSError errorWithDomain:@"Tests" code:1 userInfo:nil]); return nil;
    }
    NSDictionary *fixture = [[[fixtures objectAtIndex:0] retain] autorelease];
    [fixtures removeObjectAtIndex:0];
    completion([fixture objectForKey:@"data"], [fixture objectForKey:@"response"], [fixture objectForKey:@"error"]);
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
        Reset(); Envelope([NSDictionary dictionaryWithObject:[NSDictionary dictionaryWithObject:[NSArray array] forKey:@"results"] forKey:[types objectAtIndex:i]]);
        __block BOOL called = NO;
        [api searchText:@"тест &x=1/#?" type:[types objectAtIndex:i] completion:^(id result, NSError *error) {
            called = YES; CHECK(error == nil && [[[[result objectForKey:[types objectAtIndex:i]] objectForKey:@"results"] class] isSubclassOfClass:[NSArray class]], "search result unwrapped");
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
        CHECK([[NSURLProtocol propertyForKey:@"LocalMusic.PlaybackPreparation" inRequest:[requests objectAtIndex:0]] boolValue] && [[NSURLProtocol propertyForKey:@"LocalMusic.PlaybackPreparation" inRequest:metadata] boolValue], "both stream preparation stages carry private scheduling marker");
        CHECK([metadata valueForHTTPHeaderField:@"LocalMusic.PlaybackPreparation"]==nil, "playback marker is not a wire header");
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

static void TestStreamCancellation(void) {
    Reset(); deferredTransport=YES; pendingOperations=[NSMutableArray new]; runningOperations=0;
    __block NSUInteger callsA=0,callsB=0,callsC=0,callsD=0;
    LMAPIClient *api=[LMAPIClient sharedClient];
    LMAPIRequest *a=[[api streamURLForTrackID:@"1" completion:^(id r,NSError *e){callsA++;}] retain];
    DeferredHTTP *opA=[[pendingOperations lastObject] retain];
    LMAPIRequest *b=[[api streamURLForTrackID:@"2" completion:^(id r,NSError *e){callsB++;}] retain];
    DeferredHTTP *opB=[[pendingOperations lastObject] retain];
    LMAPIRequest *c=[[api streamURLForTrackID:@"3" completion:^(id r,NSError *e){callsC++;}] retain];
    DeferredHTTP *opC=[[pendingOperations lastObject] retain];
    CHECK(opA->started && opB->started && !opC->started && runningOperations==2,"two blocked old transport slots defer the latest request");
    [a cancel]; [b cancel];
    CHECK([a isCancelled] && [b isCancelled] && [opA isCancelled] && [opB isCancelled],"composite cancels actual active transport operations");
    CHECK(opC->started && runningOperations==1,"cancelling obsolete requests frees slots for latest selection");
    [opA reply:StreamInfo(NO) error:nil]; [opB reply:StreamInfo(NO) error:nil];
    CHECK(callsA==0 && callsB==0 && [requests count]==3,"late cancelled API replies neither complete nor start a CDN stage");
    [opC reply:StreamInfo(NO) error:nil];
    DeferredHTTP *metadata=[[pendingOperations lastObject] retain];
    CHECK([requests count]==4 && metadata!=opC && metadata->started,"active request advances to its own metadata stage");
    [c cancel]; [c cancel];
    CHECK([metadata isCancelled] && runningOperations==0,"cancel switches to metadata child and is idempotent");
    NSData *xml=[@"<download-info><host>test.storage.yandex.net</host><path>/x.mp3</path><ts>00ab</ts><s>s</s></download-info>" dataUsingEncoding:NSUTF8StringEncoding];
    [metadata reply:xml error:nil]; CHECK(callsC==0,"late cancelled metadata never completes with a stale stream URL");
    LMAPIRequest *d=[[api streamURLForTrackID:@"4" completion:^(id result,NSError *error){callsD++;CHECK([result isKindOfClass:[NSURL class]] && !error,"latest direct result succeeds");}] retain];
    DeferredHTTP *opD=[[pendingOperations lastObject] retain];
    [opD reply:StreamInfo(YES) error:nil]; [opD reply:StreamInfo(YES) error:nil];
    CHECK(callsD==1 && ![d isCancelled],"terminal completion is delivered once despite duplicate transport callback");
    [d cancel]; CHECK(callsD==1,"cancelling finished handle never produces another completion");
    [a release];[b release];[c release];[d release];[opA release];[opB release];[opC release];[metadata release];[opD release];
    [pendingOperations release];pendingOperations=nil;deferredTransport=NO;runningOperations=0;
}

static NSDictionary *BatchTrack(id identifier, id available) {
    NSMutableDictionary *track=[NSMutableDictionary dictionaryWithObject:@"Fixture Track" forKey:@"title"];
    if (identifier) [track setObject:identifier forKey:@"id"];
    if (available) [track setObject:available forKey:@"available"];
    return track;
}
static void TestLikedBatchMembership(void) {
    Reset();
    Envelope([NSArray arrayWithObjects:BatchTrack(@3,nil),BatchTrack(@999,nil),BatchTrack(@"2",nil),BatchTrack(@1,nil),nil]);
    __block NSArray *tracks=nil; __block NSError *failure=nil;
    [[LMAPIClient sharedClient] tracksForIDs:[NSArray arrayWithObjects:@"0001",@2,@"3",nil] completion:^(id result,NSError *error){tracks=result;failure=error;}];
    CHECK(!failure && [tracks count]==3,"batch returns only requested records despite extraneous track");
    CHECK([[[tracks objectAtIndex:0] objectForKey:@"id"] isEqual:@1] && [[[tracks objectAtIndex:1] objectForKey:@"id"] isEqual:@"2"] && [[[tracks objectAtIndex:2] objectForKey:@"id"] isEqual:@3],"reversed APIresponse is reordered to normalized requestedIDs");
    CHECK([[[requests lastObject] URL].absoluteString rangeOfString:@"track-ids=1%2C2%2C3" options:NSCaseInsensitiveSearch].location!=NSNotFound,"request IDs normalized consistently across strings and numbers");
    Reset();
    Envelope([NSArray arrayWithObjects:BatchTrack(@1,[NSNumber numberWithBool:NO]),BatchTrack(@2,[NSNull null]),BatchTrack(@3,@"true"),BatchTrack(@4,[NSNumber numberWithBool:YES]),BatchTrack(@4,nil),BatchTrack(nil,nil),BatchTrack([NSNull null],nil),BatchTrack([NSArray array],nil),BatchTrack(@"abc",nil),BatchTrack(@-1,nil),BatchTrack(@1.5,nil),BatchTrack([NSNumber numberWithBool:YES],nil),BatchTrack(@0,nil),@"malformed row",nil]);
    tracks=nil;failure=nil;
    [[LMAPIClient sharedClient] tracksForIDs:[NSArray arrayWithObjects:@1,@2,@3,@4,@5,nil] completion:^(id result,NSError *error){tracks=result;failure=error;}];
    CHECK(!failure && [tracks count]==1 && [[[tracks objectAtIndex:0] objectForKey:@"id"] isEqual:@4],"unavailable/missing/malformed IDs and availability are skipped, duplicates not repeated");
    Reset(); Envelope([NSArray arrayWithObjects:BatchTrack(@2,nil),BatchTrack(@1,nil),nil]);
    tracks=nil;
    [[LMAPIClient sharedClient] tracksForIDs:[NSArray arrayWithObjects:@"01",@1,[NSNull null],@"invalid",@2,nil] completion:^(id result,NSError *error){tracks=result;failure=error;}];
    CHECK([tracks count]==2 && [[[tracks objectAtIndex:0] objectForKey:@"id"] isEqual:@1],"duplicate and malformed requested IDs cannot add/reorder unrelated tracks");
    Reset(); Envelope([NSArray arrayWithObject:BatchTrack(@999,nil)]);tracks=nil;
    [[LMAPIClient sharedClient] tracksForIDs:[NSArray arrayWithObject:@1] completion:^(id result,NSError *error){tracks=result;failure=error;}];
    CHECK([tracks isKindOfClass:[NSArray class]] && [tracks count]==0 && !failure,"no matching APItracks yields emptylikedbatch, never recommendations");
    for (id malformed in [NSArray arrayWithObjects:[NSNull null],@"not array",[NSDictionary dictionary],nil]) {
        Reset(); __block BOOL rejected=NO;
        [[LMAPIClient sharedClient] tracksForIDs:malformed completion:^(id result,NSError *error){rejected=!result && error!=nil;}];
        CHECK(rejected && [requests count]==0,"nonarray input rejects before enumeration or network");
    }
    Reset(); Envelope([NSDictionary dictionaryWithObject:@"bad" forKey:@"tracks"]);__block BOOL rejected=NO;
    [[LMAPIClient sharedClient] tracksForIDs:[NSArray arrayWithObject:@1] completion:^(id result,NSError *error){rejected=!result && error.code==14;}];
    CHECK(rejected,"nonarray batch response never reaches likedconsumer");
}

static void TestLikeAndAlbums(void) {
    for (NSNumber *liked in [NSArray arrayWithObjects:[NSNumber numberWithBool:YES],[NSNumber numberWithBool:NO],nil]) {
        Reset(); Envelope([NSDictionary dictionaryWithObject:@0 forKey:@"revision"]);
        __block id result=nil; __block NSError *failure=nil;
        [[LMAPIClient sharedClient] setTrackID:@"00123" liked:[liked boolValue] forUserID:@"456" completion:^(id r,NSError *e){result=r;failure=e;}];
        NSURLRequest *request=[requests lastObject];
        CHECK([result boolValue] && !failure && [requests count]==1,"Like/Unlike succeeds only with numeric revision, including zero");
        CHECK([request.HTTPMethod isEqual:@"POST"] && [request.URL.path isEqual:[liked boolValue] ? @"/users/456/likes/tracks/add-multiple" : @"/users/456/likes/tracks/remove"],"Like action chooses exact authenticated POST route");
        CHECK([[[[NSString alloc] initWithData:request.HTTPBody encoding:NSUTF8StringEncoding] autorelease] isEqual:@"track-ids=123"] && [[request valueForHTTPHeaderField:@"Content-Type"] isEqual:@"application/x-www-form-urlencoded"],"Like body is canonical single-track form");
        CHECK([[request valueForHTTPHeaderField:@"Authorization"] isEqual:@"OAuth local-test-token"] && [request.URL.host isEqual:@"api.music.yandex.net"],"Like OAuth goes only to API");
        CHECK([NSURLProtocol propertyForKey:@"LocalMusic.PlaybackPreparation" inRequest:request]==nil,"Like mutations do not occupy reserved playback queue");
    }
    for (id revision in [NSArray arrayWithObjects:@"12",[NSNull null],[NSNumber numberWithBool:YES],@-1,@1.5,nil]) {
        Reset();Envelope([NSDictionary dictionaryWithObject:revision forKey:@"revision"]);__block BOOL rejected=NO;
        [[LMAPIClient sharedClient] setTrackID:@"123" liked:YES forUserID:@"456" completion:^(id r,NSError *e){rejected=!r && e!=nil;}];
        CHECK(rejected && [requests count]==1,"malformed revision never confirms Like and never replays POST");
    }
    Reset();
    [fixtures addObject:[NSDictionary dictionaryWithObject:[NSError errorWithDomain:NSURLErrorDomain code:NSURLErrorTimedOut userInfo:nil] forKey:@"error"]];
    __block NSError *uncertain=nil;
    [[LMAPIClient sharedClient] setTrackID:@"123" liked:YES forUserID:@"456" completion:^(id r,NSError *e){uncertain=e;}];
    CHECK(uncertain.code==NSURLErrorTimedOut && [requests count]==1,"uncertain Like timeout is returned without automatic write replay");
    Reset();Envelope(@"ok");__block BOOL rejected=NO;
    [[LMAPIClient sharedClient] setTrackID:@"123" liked:YES forUserID:@"456" completion:^(id r,NSError *e){rejected=!r && e!=nil;}];
    CHECK(rejected && [requests count]==1,"track Like does not mistake generic ok for revision confirmation");
    for (NSString *bad in [NSArray arrayWithObjects:@"1/other",@"0",@"-1",@"1&other=2",nil]) {
        Reset();rejected=NO;
        [[LMAPIClient sharedClient] setTrackID:bad liked:YES forUserID:@"456" completion:^(id r,NSError *e){rejected=!r && e!=nil;}];
        CHECK(rejected && ![requests count],"Like malformed ID rejects locally");
    }
    Reset();token=nil;rejected=NO;
    [[LMAPIClient sharedClient] setTrackID:@"123" liked:YES forUserID:@"456" completion:^(id r,NSError *e){rejected=!r && e!=nil;}];
    CHECK(rejected && ![requests count],"Like without OAuth never reaches transport");
    Reset();Envelope([NSArray arrayWithObjects:
        [NSDictionary dictionaryWithObjectsAndKeys:@999,@"id",[NSDictionary dictionaryWithObjectsAndKeys:@12,@"id",@"Album",@"title",nil],@"album",nil],
        [NSDictionary dictionaryWithObject:[NSNull null] forKey:@"album"],
        [NSDictionary dictionaryWithObject:[NSDictionary dictionaryWithObject:@12 forKey:@"id"] forKey:@"album"],
        [NSDictionary dictionaryWithObject:[NSDictionary dictionaryWithObject:@"13" forKey:@"id"] forKey:@"album"],nil]);
    __block NSArray *albums=nil;
    [[LMAPIClient sharedClient] likedAlbumsForUserID:@"456" completion:^(id r,NSError *e){albums=r;}];
    CHECK([albums count]==2 && [[[albums objectAtIndex:0] objectForKey:@"id"] isEqual:@12],"liked albums unwrap nested album, not wrapper ID, and skip malformed/duplicates");
    CHECK([[[requests lastObject] URL].query isEqual:@"rich=True"] && [[requests lastObject] valueForHTTPHeaderField:@"Authorization"]!=nil,"liked albums exact rich query is authenticated");
    Reset();Envelope([NSDictionary dictionary]);rejected=NO;
    [[LMAPIClient sharedClient] likedAlbumsForUserID:@"456" completion:^(id r,NSError *e){rejected=!r && e.code==14;}];
    CHECK(rejected,"malformed liked-albums envelope cannot be mistaken for an album array");
    Reset();rejected=NO;
    [[LMAPIClient sharedClient] likedAlbumsForUserID:@"456/other" completion:^(id r,NSError *e){rejected=!r && e!=nil;}];
    CHECK(rejected && ![requests count],"album collection UID cannot inject a path");
}

static void SearchResponseFixture(NSString *body,NSString *mime) {
    NSDictionary *headers=mime?[NSDictionary dictionaryWithObject:mime forKey:@"cOnTeNt-TyPe"]:[NSDictionary dictionary];
    NSHTTPURLResponse *response=[[[NSHTTPURLResponse alloc] initWithURL:[NSURL URLWithString:@"https://api.music.yandex.net/search"] statusCode:200 HTTPVersion:@"HTTP/1.1" headerFields:headers] autorelease];
    [fixtures addObject:[NSDictionary dictionaryWithObjectsAndKeys:[body dataUsingEncoding:NSUTF8StringEncoding],@"data",response,@"response",nil]];
}
static void TestSearchResponseClassification(void) {
    NSString *valid=@"{\"result\":{\"text\":\"fixture\",\"tracks\":{\"results\":[]}}}";
    for(id mime in [NSArray arrayWithObjects:[NSNull null],@"application/json; charset=UTF-8",@"Application/Problem+JSON",@"application/octet-stream",nil]) {
        Reset();SearchResponseFixture([@" \r\n\t" stringByAppendingString:valid],mime==[NSNull null]?nil:mime);__block BOOL accepted=NO;
        [[LMAPIClient sharedClient] searchText:@"fixture" type:@"tracks" completion:^(id r,NSError *e){accepted=r!=nil && !e;}];
        CHECK(accepted,"JSON declared, generic or missing content type accepts object prefix after whitespace");
    }
    NSString *html=[@"<!doctype html><html>SENSITIVE-ERROR-CONTENT" stringByPaddingToLength:78698 withString:@"x" startingAtIndex:0];
    NSArray *bodies=[NSArray arrayWithObjects:html,html,@"temporarily unavailable",valid,@"",nil];
    NSArray *mimes=[NSArray arrayWithObjects:@"text/html",@"application/json",@"text/plain",@"text/plain",@"application/json",nil];
    for(NSUInteger i=0;i<bodies.count;i++) {
        Reset();SearchResponseFixture([bodies objectAtIndex:i],[mimes objectAtIndex:i]);__block BOOL rejected=NO;
        [[LMAPIClient sharedClient] searchText:@"fixture" type:@"tracks" completion:^(id r,NSError *e){
            rejected=!r && e.code==18 && [e.domain isEqual:@"LocalMusic.API"];
            CHECK([[e.userInfo objectForKey:@"httpStatus"] integerValue]==200 && [e.userInfo objectForKey:@"contentType"] && [e.userInfo objectForKey:@"format"],"HTTP200 nonJSON has safe status MIME format diagnostics");
            CHECK([e.localizedDescription rangeOfString:@"SENSITIVE"].location==NSNotFound,"nonJSON error never reflects response content");
        }];CHECK(rejected,"HTML plain text empty and mislabeled HTML rejected before decoding");
    }
    Reset();SearchResponseFixture(@"{\"error\":{\"name\":\"BadRequest\"}}",@"application/json");__block BOOL existing=NO;
    [[LMAPIClient sharedClient] searchText:@"fixture" type:@"tracks" completion:^(id r,NSError *e){existing=!r && e.code==7;}];CHECK(existing,"validJSON APIerror remains existing API classification");
    Reset();SearchResponseFixture([@"\ufeff" stringByAppendingString:html],@"application/octet-stream");__block BOOL rejected=NO;
    [[LMAPIClient sharedClient] searchText:@"fixture" type:@"tracks" completion:^(id r,NSError *e){rejected=!r && e.code==18 && [[e.userInfo objectForKey:@"format"] isEqual:@"HTML/XML"];}];CHECK(rejected,"UTF8BOM prefix classified without exposing content");
}

static void TestSearchProductionPipeline(void) {
    LMAPIClient *api=[LMAPIClient sharedClient];
    for(NSString *kind in [NSArray arrayWithObjects:@"tracks",@"artists",@"albums",@"playlists",nil]) {
        NSMutableArray *rows=[NSMutableArray array];
        for(int i=1;i<=120;i++) {
            NSMutableDictionary *row=[NSMutableDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithInt:i], [kind isEqual:@"playlists"]?@"kind":@"id", [@"Unicode Привет 😀 " stringByPaddingToLength:240 withString:@"é" startingAtIndex:0], [kind isEqual:@"artists"]?@"name":@"title", @"avatars.yandex.net/fixture/%%",@"coverUri",[NSArray arrayWithObject:[NSDictionary dictionaryWithObjectsAndKeys:@42,@"id",@"Artist",@"name",nil]],@"artists",[NSArray arrayWithObject:[NSDictionary dictionaryWithObjectsAndKeys:@43,@"id",@"Album",@"title",nil]],@"albums", @123456,@"durationMs",nil];
            if([kind isEqual:@"playlists"])[row setObject:[NSDictionary dictionaryWithObject:@99 forKey:@"uid"] forKey:@"owner"];
            [rows addObject:row];
        }
        [rows addObject:[NSNull null]];[rows addObject:[rows objectAtIndex:0]];
        [rows addObject:[NSDictionary dictionaryWithObjectsAndKeys:@999,@"id",@123,@"title",nil]];
        NSDictionary *bucket=[NSDictionary dictionaryWithObjectsAndKeys:rows,@"results",@777,@"total",nil];
        NSDictionary *response=[NSDictionary dictionaryWithObjectsAndKeys:@"fixture",@"text",bucket,kind,nil];
        Reset();Envelope(response);
        CHECK([[[fixtures lastObject] objectForKey:@"data"] length]>=78698,"search pipeline fixture is at least phone trace size");
        __block BOOL complete=NO;
        [api searchText:@"fixture" type:kind completion:^(id result,NSError *error){
            id actual=[result objectForKey:kind];NSArray *items=[actual objectForKey:@"results"];
            CHECK(!error && items.count==120,"request to real compatdecoder and model preserves valid rows, drops malformed and duplicates");
            CHECK([[actual objectForKey:@"total"] isEqual:@777],"normalizer preserves total without inventing semantics");
            NSDictionary *first=[items count]?[items objectAtIndex:0]:nil;
            CHECK([[first objectForKey:[kind isEqual:@"playlists"]?@"kind":@"id"] isEqual:@"1"],"IDs canonicalized in actual API search response");
            CHECK([[first objectForKey:@"artists"] isKindOfClass:[NSArray class]] && [[first objectForKey:@"coverUri"] isKindOfClass:[NSString class]],"playback and artwork metadata retained");
            if([kind isEqual:@"playlists"])CHECK([[first objectForKey:@"uid"] isEqual:@"99"],"playlist owner wrapper canonicalized");
            complete=YES;
        }];CHECK(complete && requests.count==1,"connected production API search completion");
        Reset();Envelope([NSDictionary dictionaryWithObjectsAndKeys:@"fixture",@"text",[NSNull null],kind,nil]);complete=NO;
        [api searchText:@"none" type:kind completion:^(id r,NSError *e){complete=!e && [[[r objectForKey:kind] objectForKey:@"results"] count]==0;}];
        CHECK(complete,"optional null result bucket is legitimate empty search");
    }
    for(id invalid in [NSArray arrayWithObjects:[NSNull null],[NSArray array], [NSDictionary dictionary], [NSDictionary dictionaryWithObject:@42 forKey:@"tracks"], [NSDictionary dictionaryWithObject:[NSDictionary dictionaryWithObject:@42 forKey:@"results"] forKey:@"tracks"],nil]) {
        Reset();Envelope(invalid);__block BOOL rejected=NO;
        [api searchText:@"fixture" type:@"tracks" completion:^(id r,NSError *e){rejected=!r && e!=nil;}];CHECK(rejected,"malformed search envelope rejected through actual API completion");
    }
    Reset();Raw(@"{\"result\":{\"tracks\":{\"results\":[]},\"text\":\"a\",\"text\":\"b\"}}");__block BOOL rejected=NO;
    [api searchText:@"fixture" type:@"tracks" completion:^(id r,NSError *e){rejected=!e && [[r objectForKey:@"text"] isEqual:@"b"];}];CHECK(rejected,"duplicate provider members decode last-member-wins through actual search API");
}

static void TestSearchResourceLimits(void) {
    LMAPIClient *api=[LMAPIClient sharedClient];
    Reset();
    NSMutableString *deep=[NSMutableString stringWithString:@"{\"result\":"];
    for (int i=0;i<64;i++) [deep appendString:@"["];
    [deep appendString:@"0"];
    for (int i=0;i<64;i++) [deep appendString:@"]"];
    [deep appendString:@"}"];Raw(deep);
    __block BOOL rejected=NO;
    [api searchText:@"fixture" type:@"tracks" completion:^(id r,NSError *e){rejected=!r && e.code==17;}];
    CHECK(rejected,"search JSON deeper than64 rejected before Foundation parser");
    Reset();[fixtures addObject:[NSDictionary dictionaryWithObject:[deep dataUsingEncoding:NSUTF16LittleEndianStringEncoding] forKey:@"data"]];rejected=NO;
    [api searchText:@"fixture" type:@"tracks" completion:^(id r,NSError *e){rejected=!r && e.code==17;}];
    CHECK(rejected,"nonUTF8 JSON cannot bypass byte-oriented search depth guard");
    Reset();NSMutableString *allowed=[NSMutableString stringWithString:@"{\"result\":{\"tracks\":{\"results\":[]},\"extra\":"];
    for (int i=0;i<62;i++) [allowed appendString:@"["];
    [allowed appendString:@"0"];
    for (int i=0;i<62;i++) [allowed appendString:@"]"];
    [allowed appendString:@"}}"];Raw(allowed);__block BOOL accepted=NO;
    [api searchText:@"fixture" type:@"tracks" completion:^(id r,NSError *e){accepted=r!=nil && !e;}];
    CHECK(accepted,"search JSON nesting exactly64 remains accepted");
    Reset();Envelope([NSDictionary dictionaryWithObject:@"braces [[[{{{ \"quoted\" \\ end" forKey:@"text"]);accepted=NO;
    [api searchText:@"fixture" type:@"tracks" completion:^(id r,NSError *e){accepted=r!=nil && !e;}];
    CHECK(accepted,"quoted braces, escaped quotes and backslashes do not affect JSON depth");
    NSString *prefix=@"{\"result\":{\"tracks\":{\"results\":[]}}}",*suffix=@"";
    NSUInteger padding=1024*1024-[prefix length]-[suffix length];
    NSString *limit=[NSString stringWithFormat:@"%@%@%@",prefix,[@" " stringByPaddingToLength:padding withString:@" " startingAtIndex:0],suffix];
    Reset();Raw(limit);accepted=NO;
    [api searchText:@"fixture" type:@"tracks" completion:^(id r,NSError *e){accepted=r!=nil && !e;}];
    CHECK(accepted,"search response exactly1MiB remains accepted");
    Reset();Raw([limit stringByAppendingString:@" "]);rejected=NO;
    [api searchText:@"fixture" type:@"tracks" completion:^(id r,NSError *e){rejected=!r && e.code==17;}];
    CHECK(rejected,"search response above1MiB rejected before JSON parse even with fake transport");
    Reset();Raw(deep);accepted=NO;
    [api accountStatusWithCompletion:^(id r,NSError *e){accepted=r!=nil && !e;}];
    CHECK(accepted,"search depth policy does not change ordinary account response parsing");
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
    TestSearch(); TestEnvelopes(); TestMediaOrigins(); TestStreamResolution(); TestHexAndJSONMetadata(); TestMalformedVariants(); TestCollectionRequests(); TestLikedBatchMembership(); TestStreamCancellation(); TestLikeAndAlbums(); TestSearchResourceLimits(); TestSearchProductionPipeline(); TestSearchResponseClassification();
    printf("API contract checks: %d, failures: %d\n", checks, failures);
    [requests release]; [fixtures release]; [pool drain];
    return failures ? 1 : 0;
}
