/* Actual API/transport/parser, queued main callbacks, local verified TLS.
 * GNU runtime ABI adapters and lifetime probes exist ONLY in this executable. */
#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import "LMAPIClient.h"
#import "LMHTTPTransport.h"
#import "LMCredentials.h"
#import "LMDiagnosticReport.h"
#include <Block.h>
#include <Block_private.h>
#include <dlfcn.h>
#include <netdb.h>
#include <unistd.h>
#include <sys/time.h>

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
static NSCondition *queueLock;
static NSMutableArray *mainBlocks;
static NSUInteger workerPosted, workerDrained, mainPumped, foundationParses, canaryReleased;
static BOOL callbackThreadCorrect=YES;
@interface LMSearchBlock : NSObject {
@public BOOL ready, fromWorker;
@private void (^_block)(void);
}
- (id)initWithBlock:(void (^)(void))block;
- (void)run;
@end
@implementation LMSearchBlock
- (id)initWithBlock:(void (^)(void))block { if((self=[super init])) _block=Block_copy(block);return self; }
- (void)run { _block(); }
- (void)dealloc { Block_release(_block);[super dealloc]; }
@end
static __thread LMSearchBlock *lastWorkerBlock;
static BOOL debugQueue;
void LMSearchTestDispatch(void (^block)(void)) {
    LMSearchBlock *box=[[LMSearchBlock alloc] initWithBlock:block];
    box->fromWorker=![NSThread isMainThread]; box->ready=!box->fromWorker;
    if(debugQueue)fprintf(stderr,"queued %p worker=%d\n",box,box->fromWorker);
    [queueLock lock]; [mainBlocks addObject:box];if(box->fromWorker){workerPosted++;lastWorkerBlock=box;}[queueLock signal];[queueLock unlock];[box release];
}
@interface LMSearchPoolSentinel : NSObject { LMSearchBlock *_box; }
- (id)initWithBox:(LMSearchBlock *)box;
@end
@implementation LMSearchPoolSentinel
- (id)initWithBox:(LMSearchBlock *)box { if((self=[super init])) _box=[box retain];return self; }
- (void)dealloc { [queueLock lock];_box->ready=YES;workerDrained++;[queueLock signal];[queueLock unlock];[_box release];[super dealloc]; }
@end
static IMP originalDelivery;
static void ObserveDelivery(id self,SEL selector,NSData *data,NSHTTPURLResponse *response,NSError *error) {
    lastWorkerBlock=nil;
    ((void(*)(id,SEL,NSData *,NSHTTPURLResponse *,NSError *))originalDelivery)(self,selector,data,response,error);
    if(lastWorkerBlock) { [[[LMSearchPoolSentinel alloc] initWithBox:lastWorkerBlock] autorelease];lastWorkerBlock=nil; }
}
static BOOL Pump(void) {
    LMSearchBlock *box=nil;
    [queueLock lock];
    for(LMSearchBlock *candidate in mainBlocks) if(candidate->ready){box=[candidate retain];[mainBlocks removeObjectIdenticalTo:candidate];break;}
    [queueLock unlock];
    if(!box)return NO;
    if(debugQueue)fprintf(stderr,"run %p worker=%d\n",box,box->fromWorker);
    NSAutoreleasePool *pool=[NSAutoreleasePool new];[box run];mainPumped++;[box release];[pool drain];return YES;
}
static double Now(void){struct timeval t;gettimeofday(&t,NULL);return t.tv_sec+t.tv_usec/1000000.;}
@implementation LMCredentials
+ (NSString *)token { return @"search-local-fixture-token"; }
+ (BOOL)setToken:(NSString *)value error:(NSError **)error { (void)value;(void)error;return NO; }
+ (void)deleteToken {}
@end
int __real_getaddrinfo(const char *,const char *,const struct addrinfo *,struct addrinfo **);
int __wrap_getaddrinfo(const char *node,const char *service,const struct addrinfo *hints,struct addrinfo **result) {
    if(!node||!service||strcmp(service,"443")||strcmp(node,"api.music.yandex.net"))return EAI_NONAME;
    return __real_getaddrinfo("127.0.0.1",getenv("LMTEST_PORT"),hints,result);
}
NSArray *__real_NSSearchPathForDirectoriesInDomains(NSSearchPathDirectory,NSSearchPathDomainMask,BOOL);
NSArray *__wrap_NSSearchPathForDirectoriesInDomains(NSSearchPathDirectory directory,NSSearchPathDomainMask domain,BOOL expand) {
    if(directory==NSDocumentDirectory && getenv("LMTEST_DOCUMENTS"))return [NSArray arrayWithObject:[NSString stringWithUTF8String:getenv("LMTEST_DOCUMENTS")]];
    return __real_NSSearchPathForDirectoriesInDomains(directory,domain,expand);
}
static IMP originalBundle;
static NSString *TestCA(id self,SEL selector,NSString *name,NSString *type) {
    if([name isEqual:@"cacert"]&&[type isEqual:@"pem"])return [NSString stringWithUTF8String:getenv("LMTEST_CA")];
    return ((NSString *(*)(id,SEL,NSString *,NSString *))originalBundle)(self,selector,name,type);
}
static id RejectFoundationParse(id self,SEL selector,NSData *data,NSJSONReadingOptions options,NSError **error) {
    (void)self;(void)selector;(void)data;(void)options;foundationParses++;
    if(error)*error=[NSError errorWithDomain:@"UnexpectedFoundationJSON" code:1 userInfo:nil];return nil;
}
@interface LMHTTPTransport (SearchQueueProbe)
+ (NSOperationQueue *)queue;
@end
/* GNUstep1.29 _execute uses the starting-list count BEFORE appending a
 * second job, so an already-busy sole worker can strand another ready job.
 * Warm its pool without I/O, then restore the production limit before Search. */
@interface LMSearchQueueWarmup : NSObject { NSCondition *_gate; NSUInteger _started; BOOL _released; }
- (void)waitForRelease;
- (NSUInteger)started;
- (void)releaseAll;
@end
@implementation LMSearchQueueWarmup
- (id)init { if((self=[super init]))_gate=[NSCondition new];return self; }
- (void)waitForRelease { [_gate lock];_started++;while(!_released)[_gate waitUntilDate:[NSDate dateWithTimeIntervalSinceNow:5]];[_gate unlock]; }
- (NSUInteger)started { [_gate lock];NSUInteger count=_started;[_gate unlock];return count; }
- (void)releaseAll { [_gate lock];_released=YES;[_gate broadcast];[_gate unlock]; }
- (void)dealloc { [_gate release];[super dealloc]; }
@end
static BOOL WarmGNUstepQueue(void) {
    NSOperationQueue *queue=[LMHTTPTransport queue];LMSearchQueueWarmup *gate=[LMSearchQueueWarmup new];
    [queue setMaxConcurrentOperationCount:3];
    for(NSUInteger i=0;i<3;i++)[queue addOperation:[[[NSInvocationOperation alloc] initWithTarget:gate selector:@selector(waitForRelease) object:nil] autorelease]];
    double deadline=Now()+3;while([gate started]<2 && Now()<deadline)usleep(1000);
    BOOL warmed=[gate started]>=2;[gate releaseAll];[queue waitUntilAllOperationsAreFinished];[queue setMaxConcurrentOperationCount:2];[gate release];
    return warmed;
}
@interface LMSearchCall : NSObject {
@public BOOL done;NSUInteger callbacks;id result;NSError *error;double completedAt;
}
- (void)start:(NSString *)query type:(NSString *)type;
@end
@implementation LMSearchCall
- (void)start:(NSString *)query type:(NSString *)type {
    [[LMAPIClient sharedClient] searchText:query type:type completion:^(id value,NSError *failure){
        callbackThreadCorrect=callbackThreadCorrect&&[NSThread isMainThread];
        if([query isEqual:@"fast"] && getenv("LMTEST_FAST_ACK")) [[@"ack" dataUsingEncoding:NSUTF8StringEncoding] writeToFile:[NSString stringWithUTF8String:getenv("LMTEST_FAST_ACK")] atomically:YES];
        callbacks++;[result release];result=[value retain];[error release];error=[failure retain];done=YES;completedAt=Now();
    }];
}
- (void)dealloc { [result release];[error release];[super dealloc]; }
@end
@interface LMLifetimeCanary : NSObject @end
@implementation LMLifetimeCanary
- (void)dealloc { canaryReleased++;[super dealloc]; }
@end
int main(int argc,char **argv) {
    NSAutoreleasePool *pool=[NSAutoreleasePool new];
    if(argc!=3||!getenv("LMTEST_CA")||!getenv("LMTEST_PORT"))return 2;
    debugQueue=getenv("LMSEARCH_DEBUG")!=NULL;
    queueLock=[NSCondition new];mainBlocks=[NSMutableArray new];
    Method ca=class_getInstanceMethod([NSBundle class],@selector(pathForResource:ofType:));originalBundle=method_setImplementation(ca,(IMP)TestCA);
    Method delivery=class_getInstanceMethod(NSClassFromString(@"LMHTTPOperation"),sel_registerName("deliverData:response:error:"));
    if(!delivery)return 3;originalDelivery=method_setImplementation(delivery,(IMP)ObserveDelivery);
    method_setImplementation(class_getClassMethod([NSJSONSerialization class],@selector(JSONObjectWithData:options:error:)),(IMP)RejectFoundationParse);
    NSAutoreleasePool *inner=[NSAutoreleasePool new];LMLifetimeCanary *canary=[[[LMLifetimeCanary alloc] init] autorelease];
    LMSearchTestDispatch(^{ (void)[canary description]; });[inner drain];BOOL retained=canaryReleased==0;Pump();BOOL released=canaryReleased==1;
    NSString *query=[NSString stringWithUTF8String:argv[1]],*type=[NSString stringWithUTF8String:argv[2]];
    [LMDiagnosticReport recordSearchPhase:@"ui-submit" bytes:0 items:0];
    BOOL warmed=![query isEqual:@"slow"] || WarmGNUstepQueue();
    LMSearchCall *call=[LMSearchCall new];[call start:query type:type];
    BOOL asyncStart=!call->done;LMSearchCall *other=nil;
    if([query isEqual:@"slow"]) { other=[LMSearchCall new];[other start:@"fast" type:type]; }
    double deadline=Now()+20;BOOL probed=NO;
    while((!call->done || (other&&!other->done))&&Now()<deadline){
        if(debugQueue&&!probed&&Now()>deadline-18){probed=YES;NSOperationQueue *q=[LMHTTPTransport queue];fprintf(stderr,"queue max=%ld count=%lu\n",(long)q.maxConcurrentOperationCount,(unsigned long)q.operationCount);for(NSOperation *op in q.operations)fprintf(stderr,"operation=%p executing=%d finished=%d ready=%d\n",op,op.isExecuting,op.isFinished,op.isReady);}
        if(!Pump())[[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.001]];}
    while(Pump()){}
    id bucket=[call->result isKindOfClass:[NSDictionary class]]?[call->result objectForKey:type]:nil;
    id items=[bucket isKindOfClass:[NSDictionary class]]?[bucket objectForKey:@"results"]:nil;
    BOOL array=[items isKindOfClass:[NSArray class]];
    id first=array&&[items count]?[items objectAtIndex:0]:nil;
    NSString *title=[first isKindOfClass:[NSDictionary class]]?([first objectForKey:@"title"]?:[first objectForKey:@"name"]):nil;
    NSString *escaped=[first isKindOfClass:[NSDictionary class]]?[first objectForKey:@"fixtureEscapes"]:nil;
    id albums=[first isKindOfClass:[NSDictionary class]]?[first objectForKey:@"albums"]:nil;
    id album=[albums isKindOfClass:[NSArray class]]&&[albums count]?[albums objectAtIndex:0]:nil;
    id albumID=[album isKindOfClass:[NSDictionary class]]?[album objectForKey:@"id"]:nil;
    NSString *albumText=[albumID isKindOfClass:[NSString class]]?albumID:([albumID isKindOfClass:[NSNumber class]]?[albumID stringValue]:@"");
    [queueLock lock];NSUInteger pending=[mainBlocks count];[queueLock unlock];
    NSDictionary *report=[NSDictionary dictionaryWithObjectsAndKeys:
        [NSNumber numberWithBool:call->done],@"done",[NSNumber numberWithUnsignedInteger:call->callbacks],@"callbacks",
        [NSNumber numberWithBool:warmed],@"hostQueueWarmupPassed",
        [NSNumber numberWithInteger:[LMHTTPTransport queue].maxConcurrentOperationCount],@"productionQueueLimit",
        [NSNumber numberWithBool:asyncStart],@"deferredStart",[NSNumber numberWithBool:callbackThreadCorrect],@"callbacksOnMainThread",
        [NSNumber numberWithUnsignedInteger:workerPosted],@"workerCallbacksQueued",[NSNumber numberWithUnsignedInteger:workerDrained],@"workerPoolsDrainedBeforeCallback",
        [NSNumber numberWithUnsignedInteger:mainPumped],@"mainBlocksPumped",[NSNumber numberWithUnsignedInteger:pending],@"pendingMainBlocks",
        [NSNumber numberWithUnsignedInteger:foundationParses],@"foundationJSONParseCalls",
        [NSNumber numberWithBool:retained&&released],@"capturedObjectLifetimePassed",
        [NSNumber numberWithInteger:call->error.code],@"errorCode",call->error.domain?:@"",@"errorDomain",
        [NSNumber numberWithBool:array],@"itemsArray",[NSNumber numberWithUnsignedInteger:array?[items count]:0],@"itemsCount",
        title?:@"",@"firstTitle",escaped?:@"",@"firstEscapes",albumText?:@"",@"firstAlbumID",
        [NSNumber numberWithDouble:call->completedAt],@"firstRequestCompletedAt",
        [NSNumber numberWithDouble:other?other->completedAt:0],@"newerRequestCompletedAt",
        [NSNumber numberWithInteger:other?other->error.code:0],@"newerRequestError",
        [NSNumber numberWithBool:other&&other->done],@"newerRequestDone",
        [NSNumber numberWithBool:other&&other->done&&!other->error&&other->completedAt<call->completedAt],@"newerRequestCompletedFirst",nil];
    NSData *json=[NSJSONSerialization dataWithJSONObject:report options:0 error:NULL];fwrite(json.bytes,1,json.length,stdout);fputc('\n',stdout);
    BOOL ok=call->done&&(!other||other->done);[call release];[other release];[mainBlocks release];[queueLock release];[pool drain];return ok?0:4;
}
