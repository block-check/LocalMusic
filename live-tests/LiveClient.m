#import "LiveSupport.h"
#import "LMOAuthClient.h"
#import "LMContentClient.h"
#import "LMHTTPTransport.h"
#import "LMCredentials.h"
#import "ReadOnlyChecks.h"
#import <Security/Security.h>
#import <objc/runtime.h>
#include <fcntl.h>
#include <unistd.h>
#include <errno.h>
#include <stdint.h>
#include <math.h>
#ifndef LM_APP_CA_PATH
#error Exact application CA resource required
#endif
static NSString *LiveToken;
static BOOL Transfer(int fd,void *bytes,size_t length,BOOL writeMode){size_t at=0;while(at<length){ssize_t n=writeMode?write(fd,(char *)bytes+at,length-at):read(fd,(char *)bytes+at,length-at);if(n<0&&errno==EINTR)continue;if(n<=0)return NO;at+=(size_t)n;}return YES;}
static int Descriptor(const char *name){const char *text=getenv(name);return text?atoi(text):-1;}
static BOOL SendToken(NSString *token){NSData *data=[token dataUsingEncoding:NSUTF8StringEncoding];if(!data.length||data.length>8192)return NO;uint32_t count=(uint32_t)data.length;unsigned char size[4]={count>>24,count>>16,count>>8,count};int fd=Descriptor("LM_LIVE_STORE_FD"),ack=Descriptor("LM_LIVE_ACK_FD");unsigned char accepted=0;return fd>=0&&ack>=0&&Transfer(fd,size,4,YES)&&Transfer(fd,(void *)data.bytes,data.length,YES)&&Transfer(ack,&accepted,1,NO)&&accepted==1;}
static void ReadInitialToken(void){int fd=Descriptor("LM_LIVE_INPUT_FD");if(fd<0)return;unsigned char size[4];if(!Transfer(fd,size,4,NO)){close(fd);return;}uint32_t count=((uint32_t)size[0]<<24)|((uint32_t)size[1]<<16)|((uint32_t)size[2]<<8)|size[3];if(count&&count<=8192){NSMutableData *data=[NSMutableData dataWithLength:count];if(Transfer(fd,data.mutableBytes,count,NO))LiveToken=[[NSString alloc]initWithData:data encoding:NSUTF8StringEncoding];}close(fd);}
@implementation LMCredentials
+ (NSString *)token{return LiveToken;}
+ (BOOL)setToken:(NSString *)token error:(NSError **)error{if(!SendToken(token)){if(error)*error=[NSError errorWithDomain:@"LocalMusic.Live" code:2 userInfo:nil];return NO;}[LiveToken release];LiveToken=[token copy];return YES;}
+ (void)deleteToken{[LiveToken release];LiveToken=nil;}
@end
/* Host metadata store only. OAuth access tokens use the private Python pipe
 * writer, never this stand-in for the app's expiration-only Keychain entry. */
const void *kSecClassGenericPassword=@"generic",*kSecClass=@"class",*kSecAttrService=@"service",*kSecAttrAccount=@"account",*kSecReturnData=@"return",*kSecMatchLimitOne=@"one",*kSecMatchLimit=@"limit",*kCFBooleanTrue=@"true",*kSecValueData=@"data",*kSecAttrAccessible=@"accessible",*kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly=@"device-only";
OSStatus SecItemUpdate(CFDictionaryRef q,CFDictionaryRef v){(void)q;(void)v;return errSecSuccess;}
OSStatus SecItemAdd(CFDictionaryRef v,CFTypeRef *r){(void)v;(void)r;return errSecSuccess;}
OSStatus SecItemCopyMatching(CFDictionaryRef q,CFTypeRef *r){(void)q;(void)r;return errSecItemNotFound;}
OSStatus SecItemDelete(CFDictionaryRef q){(void)q;return errSecSuccess;}
OSStatus SecRandomCopyBytes(SecRandomRef source,size_t count,unsigned char *bytes){(void)source;int fd=open("/dev/urandom",O_RDONLY);BOOL ok=fd>=0&&Transfer(fd,bytes,count,NO);if(fd>=0)close(fd);return ok?errSecSuccess:errSecAuthFailed;}
static IMP OriginalBundle;
static NSString *ApplicationCA(id self,SEL selector,NSString *name,NSString *type){if([name isEqual:@"cacert"]&&[type isEqual:@"pem"])return @LM_APP_CA_PATH;return ((NSString *(*)(id,SEL,NSString *,NSString *))OriginalBundle)(self,selector,name,type);}
static void Emit(NSDictionary *safe){NSData *data=[NSJSONSerialization dataWithJSONObject:safe options:0 error:NULL];fwrite(data.bytes,1,data.length,stdout);fputc('\n',stdout);fflush(stdout);}
static IMP OriginalLyricsURL;
static NSURL *ObserveLyricsURL(id self,SEL selector,NSString *address,NSError **error){
    NSURL *url=((NSURL *(*)(id,SEL,NSString *,NSError **))OriginalLyricsURL)(self,selector,address,error);
    NSString *host=[url host];
    if(host.length&&host.length<=253&&[host rangeOfCharacterFromSet:[[NSCharacterSet characterSetWithCharactersInString:@"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-"]invertedSet]].location==NSNotFound)Emit(@{@"event":@"lyrics-resource-host",@"host":host});
    return url;
}
static int Login(void){Emit(@{@"status":@"BLOCKED",@"reason":@"Use the explicit read-only scoped Python login bootstrap"});return 2;}
static int Test(NSString *identifier){
    if(!LiveToken.length){Emit(@{@"event":@"SKIP",@"reason":@"YANDEX_MUSIC_TOKEN is absent"});return 0;}
    NSError *error=nil;NSDictionary *track=nil;
    if(identifier.length)track=@{@"id":identifier};
    else{
        id result=LMLiveAwait(^(LMAPICompletion completion){[[LMAPIClient sharedClient]searchText:@"lil peep"type:@"tracks"completion:completion];},&error);
        id rows=[result isKindOfClass:[NSDictionary class]]?[[result objectForKey:@"tracks"]objectForKey:@"results"]:nil;
        if([rows isKindOfClass:[NSArray class]])for(id row in rows){id info=[row isKindOfClass:[NSDictionary class]]?[row objectForKey:@"lyricsInfo"]:nil;if([info isKindOfClass:[NSDictionary class]]&&([[info objectForKey:@"hasAvailableSyncLyrics"]boolValue]||[[info objectForKey:@"hasAvailableTextLyrics"]boolValue])){track=row;break;}}
        NSMutableDictionary *safe=[NSMutableDictionary dictionaryWithDictionary:LMLiveSafeError(error)];[safe setObject:@"authenticated-search"forKey:@"component"];[safe setObject:[NSNumber numberWithBool:error==nil&&[rows isKindOfClass:[NSArray class]]]forKey:@"success"];[safe setObject:[NSNumber numberWithUnsignedInteger:[rows isKindOfClass:[NSArray class]]?[rows count]:0]forKey:@"count"];Emit(safe);
    }
    if(!track){Emit(@{@"component":@"lyrics",@"status":@"SKIP",@"reason":@"No advertised lyrics track"});BOOL valid=error==nil;for(NSDictionary *report in LMLiveReadOnlyChecks(nil)){Emit(report);if([[report objectForKey:@"status"]isEqual:@"FAIL"])valid=NO;}return valid?0:1;}
    id result=LMLiveAwait(^(LMAPICompletion completion){[[LMContentClient sharedClient]lyricsForTrack:track completion:completion];},&error);
    id text=[result isKindOfClass:[NSDictionary class]]?[result objectForKey:@"text"]:nil;id lines=[result isKindOfClass:[NSDictionary class]]?[result objectForKey:@"lines"]:nil;
    BOOL ok=!error&&[text isKindOfClass:[NSString class]]&&[text length]>0&&[text length]<=1024*1024;
    NSMutableDictionary *safe=[NSMutableDictionary dictionaryWithDictionary:LMLiveSafeError(error)];[safe setObject:@"lyrics"forKey:@"component"];[safe setObject:[NSNumber numberWithBool:ok]forKey:@"success"];[safe setObject:[NSNumber numberWithUnsignedInteger:[text isKindOfClass:[NSString class]]?[text length]:0]forKey:@"textLength"];[safe setObject:[NSNumber numberWithUnsignedInteger:[lines isKindOfClass:[NSArray class]]?[lines count]:0]forKey:@"timedLines"];id format=[result objectForKey:@"format"];if([format isEqual:@"LRC"]||[format isEqual:@"TEXT"])[safe setObject:format forKey:@"format"];Emit(safe);
    BOOL componentsOK=YES;
    for(NSDictionary *report in LMLiveReadOnlyChecks(track)){Emit(report);if([[report objectForKey:@"status"]isEqual:@"FAIL"])componentsOK=NO;}
    return ok&&componentsOK?0:1;
}
static void SafeUncaught(NSException *exception){(void)exception;Emit(@{@"event":@"exception",@"status":@"FAIL"});_exit(5);}
int main(int argc,char **argv){NSAutoreleasePool *pool=[NSAutoreleasePool new];NSSetUncaughtExceptionHandler(SafeUncaught);LMLiveInitializeQueue();ReadInitialToken();Method method=class_getInstanceMethod([NSBundle class],@selector(pathForResource:ofType:));OriginalBundle=method_setImplementation(method,(IMP)ApplicationCA);Method lyricsURL=class_getClassMethod([LMContentParser class],@selector(lyricsResourceURLForString:error:));if(lyricsURL)OriginalLyricsURL=method_setImplementation(lyricsURL,(IMP)ObserveLyricsURL);int result=argc>1&&!strcmp(argv[1],"login")?Login():Test(argc>2?[NSString stringWithUTF8String:argv[2]]:nil);[LiveToken release];[pool drain];return result;}
