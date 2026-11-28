/* Real public HTTPS, no fixture/DNS wrapper/Authorization/trust bypass.
 * The bundle-resource pointer selects the exact App/cacert.pem built into IPA. */
#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import "LMHTTPTransport.h"
#include <sys/time.h>
#ifndef LM_APP_CA_PATH
#error "Build must name the exact application cacert.pem resource."
#endif
static IMP originalBundle;
static NSString *ApplicationCA(id self,SEL selector,NSString *name,NSString *type) {
    if([name isEqual:@"cacert"]&&[type isEqual:@"pem"])return @LM_APP_CA_PATH;
    return ((NSString *(*)(id,SEL,NSString *,NSString *))originalBundle)(self,selector,name,type);
}
static double Now(void){struct timeval t;gettimeofday(&t,NULL);return t.tv_sec+t.tv_usec/1000000.;}
static NSString *BodyKind(NSData *data,BOOL notRead) {
    if(notRead)return @"not-read-on-http-error";
    const unsigned char *bytes=[data bytes];NSUInteger at=0,length=[data length];
    if(length>=3 && bytes[0]==0xef&&bytes[1]==0xbb&&bytes[2]==0xbf)at=3;
    while(at<length && (bytes[at]==' '||bytes[at]=='\r'||bytes[at]=='\n'||bytes[at]=='\t'))at++;
    if(at==length)return @"empty";
    if(bytes[at]=='{'||bytes[at]=='[')return @"json-shaped";
    if(bytes[at]=='<')return @"html-shaped";
    return @"other";
}
int main(int argc,char **argv) {
    NSAutoreleasePool *pool=[NSAutoreleasePool new];
    if(argc!=3)return 2;
    NSString *address=[NSString stringWithUTF8String:argv[1]],*output=[NSString stringWithUTF8String:argv[2]];
    NSURL *url=[NSURL URLWithString:address];
    if(![[url scheme] isEqual:@"https"]||![[url host] isEqual:@"api.music.yandex.net"]||[url port]||[url user]||[url password]||[url fragment]||!([[url path] isEqual:@"/search"]||[[url path] isEqual:@"/account/status"]))return 3;
    Method method=class_getInstanceMethod([NSBundle class],@selector(pathForResource:ofType:));originalBundle=method_setImplementation(method,(IMP)ApplicationCA);
    NSMutableURLRequest *request=[NSMutableURLRequest requestWithURL:url];[request setValue:@"application/json" forHTTPHeaderField:@"Accept"];
    __block NSData *body=nil;__block NSHTTPURLResponse *reply=nil;__block NSError *failure=nil;__block NSUInteger callbacks=0;
    double started=Now();
    NSOperation *operation=[[LMHTTPTransport sendRequest:request completion:^(NSData *data,NSHTTPURLResponse *response,NSError *error){
        callbacks++;body=[data copy];reply=[response retain];failure=[error retain];
    }] retain];
    [operation waitUntilFinished];
    BOOL verified=reply!=nil;
    NSString *contentType=[[reply allHeaderFields] objectForKey:@"content-type"];
    if(![contentType isKindOfClass:[NSString class]])contentType=@"";
    if([contentType length]>256)contentType=[contentType substringToIndex:256];
    BOOL saved=NO;
    if(reply.statusCode==200&&[[url path] isEqual:@"/search"]&&[body length]&&[body length]<=1024*1024) saved=[body writeToFile:output atomically:YES];
    NSDictionary *report=[NSDictionary dictionaryWithObjectsAndKeys:
        [NSNumber numberWithBool:verified],@"tlsVerified",[NSNumber numberWithInteger:reply.statusCode],@"httpStatus",
        [NSNumber numberWithBool:failure==nil],@"transportSuccess",[NSNumber numberWithInteger:failure.code],@"errorCode",failure.domain?:@"",@"errorDomain",
        contentType,@"contentType",[NSNumber numberWithUnsignedInteger:body.length],@"bodyLength",BodyKind(body,reply&&reply.statusCode>=300&&!body),@"bodyClassification",
        [NSNumber numberWithBool:saved],@"publicSearchBodySaved",[NSNumber numberWithUnsignedInteger:callbacks],@"callbacks",
        [NSNumber numberWithDouble:Now()-started],@"elapsedSeconds",[NSNumber numberWithBool:YES],@"noAuthorizationHeader",[NSNumber numberWithBool:NO],@"authenticated",nil];
    NSData *json=[NSJSONSerialization dataWithJSONObject:report options:0 error:NULL];fwrite(json.bytes,1,json.length,stdout);fputc('\n',stdout);
    [operation release];[body release];[reply release];[failure release];[pool drain];return callbacks==1?0:4;
}
