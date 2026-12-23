#define main ContentLegacyMain
#include "ContentContractTests.m"
#undef main
#import "LMTrackPrefetcher.h"
static NSUInteger streamCalls,resolveCalls;
static NSString *resolvedID;
static NSInteger streamMode;
static LMDiskCache *activeCache;
static LMTrackPrefetcher *activePrefetcher;
@implementation LMAPIRequest
- (void)cancel {}
- (BOOL)isCancelled {return NO;}
@end
@implementation LMAPIClient
+ (LMAPIClient *)sharedClient {static LMAPIClient *client;if(!client)client=[LMAPIClient new];return client;}
+ (BOOL)isAllowedMediaURL:(NSURL *)url {return [[url host] isEqual:@"storage.mds.yandex.net"];}
- (LMAPIRequest *)streamURLForTrackID:(NSString *)identifier completion:(LMAPICompletion)c {
    resolveCalls++;[resolvedID release];resolvedID=[identifier copy];c([NSURL URLWithString:@"https://storage.mds.yandex.net/fixture.mp3"],nil);return [[[LMAPIRequest alloc] init] autorelease];
}
@end
@implementation LMHTTPTransport (PrefetchFixture)
+ (BOOL)streamRequest:(NSURLRequest *)request response:(BOOL (^)(NSHTTPURLResponse *))response data:(BOOL (^)(NSData *))data cancelled:(BOOL (^)(void))cancelled error:(NSError **)error {
    (void)error;streamCalls++;
    CHECK(![request valueForHTTPHeaderField:@"Authorization"],"audio CDN receives no account token");
    NSMutableDictionary *headers=[NSMutableDictionary dictionaryWithObjectsAndKeys:streamMode==3?@"text/html":@"audio/mpeg",@"Content-Type",@"9",@"Content-Length",nil];
    if(streamMode==2)[headers setObject:@"bytes 0-8/100" forKey:@"Content-Range"];
    NSHTTPURLResponse *r=[[[NSHTTPURLResponse alloc] initWithURL:request.URL statusCode:streamMode==2?206:200 HTTPVersion:@"HTTP/1.1" headerFields:headers] autorelease];
    if(!response(r))return NO;
    if(!data([(streamMode==7?@"ID3abc":@"ID3abcdef") dataUsingEncoding:NSUTF8StringEncoding]))return NO;
    if(streamMode==4)[activeCache clear];
    if(streamMode==5)fixtureToken=@"changed-account";
    if(streamMode==6)[activePrefetcher cancel];
    return streamMode!=1 && !cancelled();
}
@end
static NSDictionary *Track(NSString *identifier) {return [NSDictionary dictionaryWithObjectsAndKeys:identifier,@"id",@"avatars.yandex.net/prefetch/%%",@"coverUri",nil];}
static void EnqueueContent(void) {Body(@"cover");LyricsMetadata(@"https://storage.mds.yandex.net/lyrics");Body(@"[00:01]prefetch lyric");}
static void Drain(void) {for(NSUInteger i=0;i<5;i++)Pump();}
int main(void) {
    NSAutoreleasePool *pool=[NSAutoreleasePool new];requests=[NSMutableArray new];fixtures=[NSMutableArray new];pending=[NSMutableArray new];
    [[NSUserDefaults standardUserDefaults] setBool:YES forKey:@"LMPrefetchNext"];
    NSString *directory=[NSTemporaryDirectory() stringByAppendingPathComponent:[[NSProcessInfo processInfo] globallyUniqueString]];
    activeCache=[[LMDiskCache alloc] initWithDirectory:directory byteLimit:1024*1024];activePrefetcher=[[LMTrackPrefetcher alloc] initWithCache:activeCache];
    for(NSString *invalid in [NSArray arrayWithObjects:@"0",@"-1",@"１２３",@"9223372036854775808",@"00000000000000000001",@"1:2:3",@"1:0",nil]){
        [activePrefetcher prefetchTrack:Track(invalid)];Drain();CHECK(requests.count==0 && resolveCalls==0,"invalid non-ASCII, overflow or oversized ID has no external effects");
    }
    EnqueueContent();[activePrefetcher prefetchTrack:Track(@"000123:456")];[activePrefetcher prefetchTrack:Track(@"123")];Drain();
    NSString *key=[LMDiskCache keyForKind:@"audio" identifier:@"123" accountToken:fixtureToken];
    CHECK(requests.count==3 && resolveCalls==1 && streamCalls==1 && [resolvedID isEqual:@"123"],"same canonical target coalesces cover lyrics audio chain");
    CHECK(![activePrefetcher valueForKey:@"worker"] && ![activePrefetcher valueForKey:@"contentRequest"] && ![activePrefetcher valueForKey:@"streamRequest"],"completed worker releases all request references");
    CHECK([[activeCache dataForKey:key maxBytes:100] isEqual:[@"ID3abcdef" dataUsingEncoding:NSUTF8StringEncoding]],"complete MP3 promotes through real bounded cache writer");
    [activePrefetcher prefetchTrack:Track(@"123")];Drain();CHECK(resolveCalls==1,"completed target remains coalesced");
    for(NSInteger mode=1;mode<=7;mode++){
        [activePrefetcher cancel];[activeCache clear];Reset();streamMode=mode;EnqueueContent();[activePrefetcher prefetchTrack:Track(@"123")];Drain();
        CHECK(![activeCache fileURLForKey:key],"partial body/range, wrong MIME, clear, account change and cancellation prevent audio promotion");
    }
    streamMode=0;[activePrefetcher cancel];[activeCache clear];Reset();deferReplies=YES;Body(@"stale-account cover");
    NSUInteger oldResolves=resolveCalls;[activePrefetcher prefetchTrack:Track(@"123")];Pump();fixtureToken=@"changed-account";Deliver(0);Drain();
    CHECK(requests.count==1 && resolveCalls==oldResolves && ![activePrefetcher valueForKey:@"contentRequest"],"account change after cover stops chain and releases completed request");
    streamMode=0;[activePrefetcher cancel];[activeCache clear];Reset();deferReplies=YES;Body(@"old cover");
    [activePrefetcher prefetchTrack:Track(@"123")];Pump();EnqueueContent();[activePrefetcher prefetchTrack:Track(@"456")];Pump();
    Deliver(0);CHECK(resolveCalls==8,"superseded cover cannot start lyrics or audio");
    deferReplies=NO;Deliver(0);Drain();CHECK([resolvedID isEqual:@"456"],"new target completes while old chain is cancelled");
    [activePrefetcher cancel];Reset();fixtureToken=nil;NSUInteger before=requests.count;[activePrefetcher prefetchTrack:Track(@"789")];Drain();CHECK(requests.count==before,"no token starts no prefetch stages");
    fixtureToken=@"fixture_only_token";[[NSUserDefaults standardUserDefaults] setBool:NO forKey:@"LMPrefetchNext"];[activePrefetcher prefetchTrack:Track(@"789")];Drain();CHECK(requests.count==before,"disabled preference starts no prefetch stages");
    [[NSUserDefaults standardUserDefaults] setBool:YES forKey:@"LMPrefetchNext"];activeCache.byteLimit=0;[activePrefetcher prefetchTrack:Track(@"789")];Drain();CHECK(requests.count==before,"zero cache limit starts no prefetch stages");
    [activePrefetcher cancel];[activePrefetcher release];[activeCache release];[[NSFileManager defaultManager] removeItemAtPath:directory error:NULL];
    printf("Prefetch contract checks: %u, failures: %u\n",checks,failures);[pool drain];return failures?1:0;
}
