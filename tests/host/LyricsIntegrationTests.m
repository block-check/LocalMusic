/* Reuse the separately owned Search test's queued main adapter, worker-pool
 * sentinel and explicit GNU MRC Block ownership bridge; never its main(). */
#define main LMUnusedSearchIntegrationMain
#define __wrap_getaddrinfo LMUnusedSearchDNSWrapper
#define __wrap_NSSearchPathForDirectoriesInDomains LMUnusedLyricsSearchDirectories
#include "SearchIntegrationTests.m"
#undef __wrap_NSSearchPathForDirectoriesInDomains
#undef __wrap_getaddrinfo
#undef main
#import "LMContentClient.h"
static BOOL LyricsMutationPerformed, LyricsUseLegacy;
static NSString *LyricsScenario;
static NSOperation *LyricsOperation;
static IMP LyricsOriginalSend;
static NSOperation *ObserveLyricsSend(id self,SEL selector,NSURLRequest *request,LMHTTPCompletion completion){
    NSOperation *operation=((NSOperation *(*)(id,SEL,NSURLRequest *,LMHTTPCompletion))LyricsOriginalSend)(self,selector,request,completion);
    [LyricsOperation release];LyricsOperation=[operation retain];return operation;
}
static NSString *LyricsToken=@"lyrics-local-fixture-A";
static NSString *LyricsCredential(id self,SEL selector){(void)self;(void)selector;return LyricsToken;}
int __wrap_getaddrinfo(const char *node,const char *service,const struct addrinfo *hints,struct addrinfo **result){
    if(!node||!service||strcmp(service,"443")||(strcmp(node,"api.music.yandex.net")&&strcmp(node,"music-lyrics.s3-private.mds.yandex.net")&&strcmp(node,"music-lyric.s3-private.mds.yandex.net")&&strcmp(node,"music-lyrics.s3.mds.yandex.net")&&strcmp(node,"storage.mds.yandex.net")))return EAI_NONAME;
    return __real_getaddrinfo("127.0.0.1",getenv("LMTEST_PORT"),hints,result);
}
NSArray *__wrap_NSSearchPathForDirectoriesInDomains(NSSearchPathDirectory directory,NSSearchPathDomainMask domain,BOOL expand) {
    if(directory==NSCachesDirectory && getenv("LMTEST_CACHES"))return [NSArray arrayWithObject:[NSString stringWithUTF8String:getenv("LMTEST_CACHES")]];
    return LMUnusedLyricsSearchDirectories(directory,domain,expand);
}
@interface LMLyricsCall : NSObject { @public BOOL done;NSUInteger callbacks;NSDictionary *value;NSError *failure; }
- (void)start;
@end
@implementation LMLyricsCall
- (void)start {
    LMAPICompletion receive=^(id result,NSError *error){
        callbackThreadCorrect=callbackThreadCorrect&&[NSThread isMainThread];callbacks++;value=[result retain];failure=[error retain];done=YES;
    };
    if([LyricsScenario hasPrefix:@"hint-"]&&!LyricsUseLegacy) {
        NSDictionary *info=[NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithBool:[LyricsScenario isEqual:@"hint-both"]],@"hasAvailableSyncLyrics",[NSNumber numberWithBool:YES],@"hasAvailableTextLyrics",nil];
        [[LMContentClient sharedClient] lyricsForTrack:[NSDictionary dictionaryWithObjectsAndKeys:@"123",@"id",info,@"lyricsInfo",nil] completion:receive];
    } else [[LMContentClient sharedClient] lyricsForTrackID:@"123" completion:receive];
}

- (void)dealloc{[value release];[failure release];[super dealloc];}
@end
static BOOL WaitLyrics(LMLyricsCall *call,NSString *scenario){
    double deadline=Now()+15;
    while(!call->done&&Now()<deadline){
        if(!LyricsMutationPerformed&&getenv("LMLYRICS_READY")&&access(getenv("LMLYRICS_READY"),F_OK)==0){
            if([scenario hasPrefix:@"account-switch"])LyricsToken=@"lyrics-local-fixture-B";
            else if([scenario hasPrefix:@"cancel-"])[LyricsOperation cancel];
            else if([scenario isEqual:@"purge-inflight"])[[LMContentClient sharedClient] purgePlayerCache];
            LyricsMutationPerformed=YES;[[@"ready" dataUsingEncoding:NSUTF8StringEncoding] writeToFile:[NSString stringWithUTF8String:getenv("LMLYRICS_CHANGED")] atomically:YES];
        }
        if(!Pump())[[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.001]];
    }
    while(Pump()){}return call->done;
}
int main(int argc,char **argv){
    NSAutoreleasePool *pool=[NSAutoreleasePool new];if(argc!=2||!getenv("LMTEST_CA")||!getenv("LMTEST_PORT"))return 2;
    queueLock=[NSCondition new];mainBlocks=[NSMutableArray new];
    Method ca=class_getInstanceMethod([NSBundle class],@selector(pathForResource:ofType:));originalBundle=method_setImplementation(ca,(IMP)TestCA);
    Method delivery=class_getInstanceMethod(NSClassFromString(@"LMHTTPOperation"),sel_registerName("deliverData:response:error:"));originalDelivery=method_setImplementation(delivery,(IMP)ObserveDelivery);
    method_setImplementation(class_getClassMethod([LMCredentials class],@selector(token)),(IMP)LyricsCredential);
    NSString *scenario=[NSString stringWithUTF8String:argv[1]];LyricsScenario=scenario;
    if([scenario hasPrefix:@"cancel-"]) LyricsOriginalSend=method_setImplementation(class_getClassMethod([LMHTTPTransport class],@selector(sendRequest:completion:)),(IMP)ObserveLyricsSend);
    LMLyricsCall *first=[LMLyricsCall new];[first start];BOOL deferred=!first->done;BOOL done=WaitLyrics(first,scenario);
    LMLyricsCall *second=nil;NSUInteger beforeSecond=workerPosted;
    if([scenario isEqual:@"cache-hit"]||[scenario isEqual:@"cache-account-change"]||[scenario isEqual:@"purge-inflight"]||[scenario isEqual:@"error-not-cached"]||[scenario hasPrefix:@"cancel-"]||[scenario isEqual:@"hint-format-switch"]){
        if([scenario isEqual:@"hint-format-switch"])LyricsUseLegacy=YES;
        if([scenario isEqual:@"cache-account-change"])LyricsToken=@"lyrics-local-fixture-B";
        second=[LMLyricsCall new];[second start];done=WaitLyrics(second,scenario)&&done;
    }
    NSArray *lines=[first->value objectForKey:@"lines"];id line=[lines isKindOfClass:[NSArray class]]&&lines.count?[lines objectAtIndex:0]:nil;
    NSDictionary *report=[NSDictionary dictionaryWithObjectsAndKeys:
        [NSNumber numberWithBool:done],@"done",[NSNumber numberWithBool:deferred],@"deferredStart",[NSNumber numberWithBool:callbackThreadCorrect],@"callbacksOnMain",
        [NSNumber numberWithUnsignedInteger:first->callbacks],@"callbacks",[NSNumber numberWithUnsignedInteger:workerPosted],@"workerCallbacksQueued",[NSNumber numberWithUnsignedInteger:workerDrained],@"workerPoolsDrainedBeforeCallback",
        [NSNumber numberWithInteger:first->failure.code],@"errorCode",first->failure.domain?:@"",@"errorDomain",
        [first->failure.userInfo objectForKey:@"stage"]?:@"",@"errorStage",[first->failure.userInfo objectForKey:@"format"]?:@"",@"errorFormat",
        [first->value objectForKey:@"format"]?:@"",@"format",[NSNumber numberWithUnsignedInteger:lines.count],@"lines",
        [line isKindOfClass:[NSDictionary class]]?[line objectForKey:@"time"]:@(-1),@"firstTime",
        [NSNumber numberWithBool:[[first->value objectForKey:@"text"] isEqual:@"Fixture line\nSecond line"]||[[first->value objectForKey:@"text"] isEqual:@"Fixture plain words"]],@"expectedFixtureText",
        [NSNumber numberWithBool:second!=nil],@"secondRequested",[NSNumber numberWithUnsignedInteger:second?second->callbacks:0],@"secondCallbacks",[NSNumber numberWithInteger:second?second->failure.code:0],@"secondErrorCode",second?[second->value objectForKey:@"format"]?:@"":@"",@"secondFormat",
        [NSNumber numberWithUnsignedInteger:workerPosted-beforeSecond],@"secondNetworkCallbacks",[NSNumber numberWithUnsignedInteger:mainBlocks.count],@"pendingMainBlocks",nil];
    NSData *json=[NSJSONSerialization dataWithJSONObject:report options:0 error:NULL];fwrite(json.bytes,1,json.length,stdout);fputc('\n',stdout);
    [first release];[second release];[LyricsOperation release];[[LMContentClient sharedClient] purgePlayerCache];[mainBlocks release];[queueLock release];[pool drain];return done?0:4;
}
