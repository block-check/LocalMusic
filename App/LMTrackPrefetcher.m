#import "LMTrackPrefetcher.h"
#import "LMContentClient.h"
#import "LMAPIClient.h"
#import "LMHTTPTransport.h"
#import "LMCredentials.h"
#import "LMDiskCache.h"
#include <stdlib.h>
#include <limits.h>

static NSString *PrefetchID(id value) {
    NSString *s=[value isKindOfClass:[NSNumber class]]?[value stringValue]:([value isKindOfClass:[NSString class]]?value:nil);
    if(!s || s.length>80)return nil;
    NSArray *parts=[s componentsSeparatedByString:@":"];if(parts.count>2)return nil;
    unsigned long long number=0;
    for(NSUInteger part=0;part<parts.count;part++){
        NSString *digits=[parts objectAtIndex:part];if(!digits.length || digits.length>19)return nil;
        unsigned long long value=0;
        for(NSUInteger i=0;i<digits.length;i++){unichar c=[digits characterAtIndex:i];if(c<'0'||c>'9'||value>((unsigned long long)LLONG_MAX-(c-'0'))/10)return nil;value=value*10+c-'0';}
        if(!value)return nil;if(part==0)number=value;
    }
    return [NSString stringWithFormat:@"%llu",number];
}
static NSString *Account(void) { NSString *token=[LMCredentials token];return token.length?[LMDiskCache keyForKind:@"prefetch-account" identifier:@"session" accountToken:token]:nil; }
static NSString *Header(NSHTTPURLResponse *response,NSString *name) { for(id key in response.allHeaderFields)if([key isKindOfClass:[NSString class]] && [key caseInsensitiveCompare:name]==NSOrderedSame){id value=[response.allHeaderFields objectForKey:key];return [value isKindOfClass:[NSString class]]?value:nil;}return nil; }
static BOOL Count(NSString *text,unsigned long long *value) {
    if(!text.length || text.length>20)return NO;unsigned long long n=0;
    for(NSUInteger i=0;i<text.length;i++){unichar c=[text characterAtIndex:i];if(c<'0'||c>'9'||n>(ULLONG_MAX-(c-'0'))/10)return NO;n=n*10+(c-'0');}*value=n;return YES;
}
@interface LMTrackPrefetcher ()
- (BOOL)active:(NSUInteger)serial;
- (void)lyrics:(NSDictionary *)track serial:(NSUInteger)serial;
- (void)audio:(NSDictionary *)track serial:(NSUInteger)serial;
- (void)receiveAudio:(NSDictionary *)job;
- (void)finishWorker:(NSUInteger)serial;
- (void)attachContent:(LMContentRequest *)request serial:(NSUInteger)serial phase:(NSUInteger)phase;
@end
@implementation LMTrackPrefetcher
+ (LMTrackPrefetcher *)sharedPrefetcher {static LMTrackPrefetcher *p;@synchronized(self){if(!p)p=[[self alloc] initWithCache:[LMDiskCache sharedCache]];}return p;}
- (id)init {return [self initWithCache:[LMDiskCache sharedCache]];}
- (id)initWithCache:(LMDiskCache *)cache {if((self=[super init])){_cache=[cache retain];_content=[[LMContentClient alloc] initWithCache:cache];_queue=[NSOperationQueue new];[_queue setMaxConcurrentOperationCount:1];}return self;}
- (void)cancel {
    LMContentRequest *content;LMAPIRequest *stream;NSOperation *worker;
    @synchronized(self){++_serial;_phase=0;content=_contentRequest;_contentRequest=nil;stream=_streamRequest;_streamRequest=nil;worker=_worker;_worker=nil;[_accountKey release];_accountKey=nil;[_targetID release];_targetID=nil;}
    [content cancel];[content release];[stream cancel];[stream release];[worker cancel];[worker release];[_content purgePlayerCache];
}
- (void)dealloc {[self cancel];[_queue cancelAllOperations];[_queue release];[_content release];[_cache release];[super dealloc];}
- (BOOL)active:(NSUInteger)serial {@synchronized(self){return serial==_serial && _cache.byteLimit>0 && _cache.generation==_cacheGeneration && [[NSUserDefaults standardUserDefaults] boolForKey:@"LMPrefetchNext"] && [_accountKey isEqual:Account()];}}
- (void)attachContent:(LMContentRequest *)request serial:(NSUInteger)serial phase:(NSUInteger)phase {BOOL reject;LMContentRequest *old=nil;@synchronized(self){reject=serial!=_serial || phase!=_phase;if(!reject){old=_contentRequest;_contentRequest=[request retain];}}[old release];if(reject)[request cancel];}
- (void)prefetchTrack:(NSDictionary *)track {
    NSString *identifier=[track isKindOfClass:[NSDictionary class]]?PrefetchID([track objectForKey:@"id"]):nil;
    NSString *account=Account();
    @synchronized(self){if(identifier && account && [_targetID isEqual:identifier] && [_accountKey isEqual:account] && [self active:_serial])return;}
    [self cancel];if(!identifier || !account || !_cache.byteLimit || ![[NSUserDefaults standardUserDefaults] boolForKey:@"LMPrefetchNext"])return;
    NSUInteger serial;@synchronized(self){_accountKey=[account copy];_targetID=[identifier copy];_cacheGeneration=_cache.generation;serial=_serial;_phase=1;}
    NSMutableDictionary *snapshot=[[track mutableCopy] autorelease];[snapshot setObject:identifier forKey:@"id"];id cover=[snapshot objectForKey:@"coverUri"];
    id albums=[snapshot objectForKey:@"albums"];if(![cover isKindOfClass:[NSString class]] && [albums isKindOfClass:[NSArray class]] && [albums count] && [[albums objectAtIndex:0] isKindOfClass:[NSDictionary class]])cover=[[albums objectAtIndex:0] objectForKey:@"coverUri"];
    if(![cover isKindOfClass:[NSString class]]){[self lyrics:snapshot serial:serial];return;}
    LMContentRequest *request=[_content coverForURI:cover completion:^(id result,NSError *error){(void)result;(void)error;if([self active:serial])[self lyrics:snapshot serial:serial];else [self finishWorker:serial];}];
    [self attachContent:request serial:serial phase:1];
}
- (void)lyrics:(NSDictionary *)track serial:(NSUInteger)serial {
    if(![self active:serial])return;@synchronized(self){_phase=2;}
    LMContentRequest *request=[_content lyricsForTrack:track completion:^(id result,NSError *error){(void)result;(void)error;if([self active:serial])[self audio:track serial:serial];else [self finishWorker:serial];}];
    [self attachContent:request serial:serial phase:2];
}
- (void)audio:(NSDictionary *)track serial:(NSUInteger)serial {
    if(![self active:serial])return;NSString *identifier=PrefetchID([track objectForKey:@"id"]);
    NSString *key=[LMDiskCache keyForKind:@"audio" identifier:identifier accountToken:[LMCredentials token]];
    @synchronized(self){_phase=3;}
    
    LMAPIRequest *request=[[LMAPIClient sharedClient] streamURLForTrackID:identifier completion:^(id result,NSError *error){
        if(![self active:serial]){[self finishWorker:serial];return;}@synchronized(self){_phase=4;}
        if(error || ![result isKindOfClass:[NSURL class]] || ![LMAPIClient isAllowedMediaURL:result]){[self finishWorker:serial];return;}
        NSDictionary *job=[NSDictionary dictionaryWithObjectsAndKeys:result,@"url",key,@"key",[NSNumber numberWithUnsignedInteger:serial],@"serial",nil];
        NSInvocationOperation *operation=[[[NSInvocationOperation alloc] initWithTarget:self selector:@selector(receiveAudio:) object:job] autorelease];
        @synchronized(self){if(serial!=_serial)return;[_worker release];_worker=[operation retain];}[_queue addOperation:operation];
    }];
    BOOL reject;LMAPIRequest *old=nil;@synchronized(self){reject=serial!=_serial || _phase!=3;if(!reject){old=_streamRequest;_streamRequest=[request retain];}}[old release];if(reject)[request cancel];
}
- (void)finishWorker:(NSUInteger)serial {
    NSOperation *worker=nil;LMAPIRequest *stream=nil;LMContentRequest *content=nil;
    @synchronized(self){if(serial!=_serial)return;worker=_worker;_worker=nil;stream=_streamRequest;_streamRequest=nil;content=_contentRequest;_contentRequest=nil;_phase=5;}
    [worker release];[stream release];[content release];
}
- (void)receiveAudio:(NSDictionary *)job {
    NSAutoreleasePool *pool=[NSAutoreleasePool new];NSUInteger serial=[[job objectForKey:@"serial"] unsignedIntegerValue];
    if(![self active:serial]){[self finishWorker:serial];[pool drain];return;}
    if([_cache fileURLForKey:[job objectForKey:@"key"]]){[self finishWorker:serial];[pool drain];return;}
    LMDiskCacheWriter *writer=[[_cache writerForKey:[job objectForKey:@"key"]] retain];
    if(!writer){[self finishWorker:serial];[pool drain];return;}
    NSMutableURLRequest *request=[NSMutableURLRequest requestWithURL:[job objectForKey:@"url"] cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:30];
    [request setValue:@"audio/mpeg" forHTTPHeaderField:@"Accept"];[LMHTTPTransport allowMediaRedirectsForRequest:request];
    __block unsigned long long expected=0,received=0;__block BOOL accepted=NO,magic=NO;NSMutableData *prefix=[NSMutableData data];
    BOOL success=[LMHTTPTransport streamRequest:request response:^BOOL(NSHTTPURLResponse *response){
        if(![self active:serial])return NO;NSString *mime=[[Header(response,@"Content-Type") componentsSeparatedByString:@";"] objectAtIndex:0];
        mime=[[mime lowercaseString] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        if(![mime isEqual:@"audio/mpeg"] && ![mime isEqual:@"audio/mp3"] && ![mime isEqual:@"application/octet-stream"])return NO;
        if(!Count(Header(response,@"Content-Length"),&expected) || !expected || expected>_cache.byteLimit)return NO;
        if(response.statusCode==206){NSString *range=Header(response,@"Content-Range");NSString *whole=[NSString stringWithFormat:@"bytes 0-%llu/%llu",expected-1,expected];if(![range isEqual:whole])return NO;}
        else if(response.statusCode!=200)return NO;
        accepted=YES;return YES;
    } data:^BOOL(NSData *chunk){
        if(![self active:serial] || !accepted || chunk.length>expected-received)return NO;
        if(prefix.length<3){NSUInteger count=MIN((NSUInteger)3-prefix.length,chunk.length);[prefix appendBytes:chunk.bytes length:count];if(prefix.length==3){const unsigned char *p=prefix.bytes;magic=(p[0]=='I'&&p[1]=='D'&&p[2]=='3') || (p[0]==0xff && (p[1]&0xe0)==0xe0);if(!magic)return NO;}}
        received+=chunk.length;return [writer appendData:chunk];
    } cancelled:^BOOL{return ![self active:serial];} error:NULL];
    @synchronized(self){if(success && accepted && magic && received==expected && [self active:serial])[writer finish];else [writer cancel];}
    [writer release];[self finishWorker:serial];[pool drain];
}
@end
