#import "LiveSupport.h"
#import <objc/runtime.h>
#include <Block.h>
#include <Block_private.h>
#include <dlfcn.h>
#include <unistd.h>
/* GNU host runtime bridge for Apple's MRC captured-ObjC ownership. */
void _Block_object_assign(void *destination,const void *object,int flags){
    if((flags&(BLOCK_FIELD_IS_BLOCK|BLOCK_FIELD_IS_WEAK|BLOCK_BYREF_CALLER))==BLOCK_FIELD_IS_OBJECT){*(id *)destination=[(id)object retain];return;}
    static void(*original)(void *,const void *,int);if(!original)original=dlsym(RTLD_NEXT,"_Block_object_assign");original(destination,object,flags);
}
void _Block_object_dispose(const void *object,int flags){
    if((flags&(BLOCK_FIELD_IS_BLOCK|BLOCK_FIELD_IS_WEAK|BLOCK_BYREF_CALLER))==BLOCK_FIELD_IS_OBJECT){[(id)object release];return;}
    static void(*original)(const void *,int);if(!original)original=dlsym(RTLD_NEXT,"_Block_object_dispose");original(object,flags);
}
@interface LMLiveBlock:NSObject { void(^_work)(void); }
- (id)initWithWork:(void(^)(void))work;
- (void)run;
@end
@implementation LMLiveBlock
- (id)initWithWork:(void(^)(void))work{if((self=[super init]))_work=Block_copy(work);return self;}
- (void)run{_work();}
- (void)dealloc{Block_release(_work);[super dealloc];}
@end
static NSLock *MainLock;static NSMutableArray *MainWork;
void LMLiveInitializeQueue(void){MainLock=[NSLock new];MainWork=[NSMutableArray new];}
void LMLiveDispatch(void(^work)(void)){LMLiveBlock *box=[[LMLiveBlock alloc]initWithWork:work];[MainLock lock];[MainWork addObject:box];[MainLock unlock];[box release];}
BOOL LMLivePumpOnce(void){
    LMLiveBlock *box=nil;[MainLock lock];if(MainWork.count){box=[[MainWork objectAtIndex:0]retain];[MainWork removeObjectAtIndex:0];}[MainLock unlock];
    if(!box){[[NSRunLoop currentRunLoop]runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.01]];return NO;}
    NSAutoreleasePool *pool=[NSAutoreleasePool new];[box run];[box release];[pool drain];return YES;
}
@interface LMLiveReply:NSObject{@public id value;NSError *error;BOOL done,expired;}
@end
@implementation LMLiveReply
- (void)dealloc{[value release];[error release];[super dealloc];}
@end
id LMLiveAwait(void(^start)(LMAPICompletion),NSError **error){
    LMLiveReply *reply=[LMLiveReply new];
    start(^(id value,NSError *failure){@synchronized(reply){if(reply->expired||reply->done)return;reply->value=[value retain];reply->error=[failure retain];reply->done=YES;}});
    NSDate *deadline=[NSDate dateWithTimeIntervalSinceNow:90];BOOL done=NO;
    while([deadline timeIntervalSinceNow]>0){@synchronized(reply){done=reply->done;}if(done)break;LMLivePumpOnce();}
    id value=nil;NSError *failure=nil;@synchronized(reply){reply->expired=YES;value=[[reply->value retain]autorelease];failure=[[reply->error retain]autorelease];}
    if(!done)failure=[NSError errorWithDomain:@"LocalMusic.Live" code:1 userInfo:nil];if(error)*error=failure;[reply release];return value;
}
NSDictionary *LMLiveSafeError(NSError *error){
    NSMutableDictionary *safe=[NSMutableDictionary dictionary];if(!error)return safe;
    [safe setObject:[NSNumber numberWithInteger:error.code]forKey:@"errorCode"];
    NSArray *domains=[NSArray arrayWithObjects:@"LocalMusic.API",@"LocalMusic.Stream",@"LocalMusic.Transport",@"LocalMusic.Content",@"LocalMusic.OAuth",@"LocalMusic.Live",NSCocoaErrorDomain,NSURLErrorDomain,nil];
    [safe setObject:[domains containsObject:error.domain]?error.domain:@"other" forKey:@"errorDomain"];
    for(NSString *key in [NSArray arrayWithObjects:@"stage",@"format",nil]){id text=[error.userInfo objectForKey:key];if([text isKindOfClass:[NSString class]]&&[@[@"metadata",@"download",@"decode",@"LRC",@"TEXT"]containsObject:text])[safe setObject:text forKey:key];}
    id status=[error.userInfo objectForKey:@"httpStatus"];if([status isKindOfClass:[NSNumber class]]&&[status integerValue]>=100&&[status integerValue]<=599)[safe setObject:status forKey:@"httpStatus"];
    id reason=[error.userInfo objectForKey:@"redirectReason"];if([@[@"hop-limit",@"target-policy",@"cycle",@"not-enabled",@"origin-policy",@"request-policy"]containsObject:reason])[safe setObject:reason forKey:@"redirectReason"];
    id host=[error.userInfo objectForKey:@"host"];if([host isKindOfClass:[NSString class]]&&[host length]<=253&&[host rangeOfCharacterFromSet:[[NSCharacterSet characterSetWithCharactersInString:@"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-"]invertedSet]].location==NSNotFound)[safe setObject:host forKey:@"host"];
    return safe;
}
