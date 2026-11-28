#import <Foundation/Foundation.h>
#import "LMOAuthClient.h"
#import "LMHTTPTransport.h"
#import "LMCredentials.h"
#import "LMTransportRules.h"
#import <Security/Security.h>
#include <Block.h>
#include <string.h>

static int checks, failures, schedules, writes, metadataAdds, metadataUpdates;
static BOOL randomFail, tokenFail, metadataFail, synchronous;
static NSDate *clockDate;
static NSString *storedToken;
static NSData *metadata;
static NSMutableArray *requests, *pending;
#define CHECK(x,label) do { checks++; if (!(x)) { failures++; fprintf(stderr,"FAIL: %s\n",label); } } while(0)

const void *kSecClassGenericPassword=@"generic", *kSecClass=@"class", *kSecAttrService=@"service", *kSecAttrAccount=@"account";
const void *kSecReturnData=@"return", *kSecMatchLimitOne=@"one", *kSecMatchLimit=@"limit", *kCFBooleanTrue=@"true";
const void *kSecValueData=@"data", *kSecAttrAccessible=@"accessible", *kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly=@"device-only";
OSStatus SecRandomCopyBytes(SecRandomRef source,size_t count,unsigned char *bytes) { (void)source; memset(bytes,0x7f,count); return randomFail ? -1 : 0; }
OSStatus SecItemUpdate(CFDictionaryRef query,CFDictionaryRef values) {
    (void)query; metadataUpdates++; if(metadataFail)return errSecAuthFailed;
    if(!metadata)return errSecItemNotFound;
    NSData *next=[[(NSDictionary *)values objectForKey:(id)kSecValueData] copy]; [metadata release]; metadata=next; return 0;
}
OSStatus SecItemAdd(CFDictionaryRef values,CFTypeRef *result) {
    (void)result; metadataAdds++; if (metadataFail) return errSecAuthFailed;
    NSDictionary *entry=(id)values;
    CHECK([[entry objectForKey:(id)kSecAttrService] isEqual:@"org.localmusic.legacy.oauth.expiration"],"expiry uses private Keychain service");
    CHECK([[entry objectForKey:(id)kSecAttrAccessible] isEqual:(id)kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly],"expiry stays on this device");
    [metadata release]; metadata=[[entry objectForKey:(id)kSecValueData] copy]; return 0;
}
@implementation LMCredentials
+ (NSString *)token { return storedToken; }
+ (BOOL)setToken:(NSString *)token error:(NSError **)error {
    writes++; if (tokenFail) { if(error)*error=[NSError errorWithDomain:@"Fixture" code:99 userInfo:nil]; return NO; }
    [storedToken release]; storedToken=[token copy]; return YES;
}
+ (void)deleteToken { [storedToken release]; storedToken=nil; }
@end

@interface FixtureOperation:NSOperation { LMHTTPCompletion callback; }
- (id)initWithCallback:(LMHTTPCompletion)value;
- (void)resolve:(id)json status:(NSInteger)status error:(NSError *)error;
@end
@implementation FixtureOperation
- (id)initWithCallback:(LMHTTPCompletion)value { if((self=[super init]))callback=Block_copy(value); return self; }
- (void)resolve:(id)json status:(NSInteger)status error:(NSError *)error {
    if(!callback)return; LMHTTPCompletion call=Block_copy(callback); Block_release(callback); callback=NULL;
    NSHTTPURLResponse *response=[[[NSHTTPURLResponse alloc] initWithURL:[NSURL URLWithString:@"https://oauth.yandex.ru/token"] statusCode:status HTTPVersion:@"HTTP/1.1" headerFields:nil] autorelease];
    NSData *data=[json isKindOfClass:[NSData class]] ? json : json ? [NSJSONSerialization dataWithJSONObject:json options:0 error:NULL] : nil;
    call(data,response,error); Block_release(call);
}
- (void)dealloc { if(callback)Block_release(callback); [super dealloc]; }
@end
static NSDictionary *Code(void) { return [NSDictionary dictionaryWithObjectsAndKeys:@"fixture-device-code",@"device_code",@"ABCD-EFGH",@"user_code",@"https://oauth.yandex.ru/device",@"verification_url",@600,@"expires_in",@2,@"interval",nil]; }
static NSDictionary *Token(void) { return [NSDictionary dictionaryWithObjectsAndKeys:@"fixture-access-private",@"access_token",@"fixture-refresh-private",@"refresh_token",@"bearer",@"token_type",@31536000,@"expires_in",nil]; }
static NSDictionary *OAuthError(NSString *error) { return [NSDictionary dictionaryWithObjectsAndKeys:error,@"error",@"must-not-leak-private-description",@"error_description",nil]; }
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wincomplete-implementation"
@implementation LMHTTPTransport
+ (NSOperation *)sendRequest:(NSURLRequest *)request completion:(LMHTTPCompletion)completion {
    [requests addObject:[[request copy] autorelease]];
    FixtureOperation *operation=[[[FixtureOperation alloc] initWithCallback:completion] autorelease];
    [pending addObject:operation];
    if(synchronous)[operation resolve:Code() status:200 error:nil];
    return operation;
}
@end
#pragma clang diagnostic pop
@interface LMOAuthClient(Clock)
- (NSDate *)now;
- (void)schedulePoll;
@end
@interface TestOAuth:LMOAuthClient @end
@implementation TestOAuth
- (NSDate *)now { return clockDate; }
- (void)schedulePoll { schedules++; }
@end
static void Advance(double amount) { NSDate *next=[clockDate dateByAddingTimeInterval:amount]; [next retain]; [clockDate release]; clockDate=next; }
static void Reset(void) {
    [requests removeAllObjects]; [pending removeAllObjects]; [clockDate release]; clockDate=[[NSDate dateWithTimeIntervalSince1970:1000000] retain];
    [storedToken release]; storedToken=[@"previous-access" copy]; [metadata release]; metadata=nil;
    randomFail=tokenFail=metadataFail=synchronous=NO; schedules=writes=metadataAdds=metadataUpdates=0;
}
static void Resolve(NSUInteger index,id value,NSInteger status) { [(FixtureOperation *)[pending objectAtIndex:index] resolve:value status:status error:nil]; }
static NSDictionary *Body(NSUInteger index) {
    NSString *text=[[[NSString alloc] initWithData:[[requests objectAtIndex:index] HTTPBody] encoding:NSUTF8StringEncoding] autorelease];
    NSMutableDictionary *result=[NSMutableDictionary dictionary];
    for(NSString *part in [text componentsSeparatedByString:@"&"]) {
        NSRange equal=[part rangeOfString:@"="]; if(equal.location==NSNotFound)continue;
        NSString *key=[[part substringToIndex:equal.location] stringByReplacingPercentEscapesUsingEncoding:NSUTF8StringEncoding];
        NSString *value=[[part substringFromIndex:equal.location+1] stringByReplacingPercentEscapesUsingEncoding:NSUTF8StringEncoding];
        [result setObject:value forKey:key];
    } return result;
}
static void CheckRequests(void) {
    for(NSURLRequest *request in requests) {
        CHECK([request.URL.host isEqual:@"oauth.yandex.ru"] && [request.URL.scheme isEqual:@"https"],"only exact Yandex OAuth origin");
        CHECK([request.HTTPMethod isEqual:@"POST"] && [[request valueForHTTPHeaderField:@"Content-Type"] isEqual:@"application/x-www-form-urlencoded"],"OAuth uses explicit form POST");
        CHECK(![request valueForHTTPHeaderField:@"Authorization"] && ![request valueForHTTPHeaderField:@"Cookie"],"account OAuth token/cookies never sent to login endpoint");
        CHECK(LMTransportOAuthRequestAllowed([request.URL.host UTF8String],[request.HTTPMethod UTF8String],[request.URL.path UTF8String],request.HTTPBody.length),"production transport policy accepts generated request");
    }
}
static void Happy(void) {
    Reset(); TestOAuth *client=[[TestOAuth alloc] init]; __block int done=0,shown=0; __block NSError *last=nil;
    [client startWithCode:^(NSDictionary *code) { shown++; CHECK(![code objectForKey:@"device_code"] && code.count==4,"UI sees only short code, URL and timing"); } completion:^(NSError *error){done++; last=error;}];
    CHECK(requests.count==1 && done==0,"start is nonblocking and creates one request");
    CHECK([[Body(0) objectForKey:@"client_id"] isEqual:@"23cabbbdc6cd418abb4b39c32c41195d"] && ![Body(0) objectForKey:@"client_secret"],"public client ID only for code acquisition");
    CHECK([[Body(0) objectForKey:@"device_id"] length]==32,"random device identifier generated");
    CHECK([[Body(0) objectForKey:@"scope"] isEqual:@"music:content music:read music:write"],"authorization explicitly requests only music rights, including likes");
    CHECK(![Body(0) objectForKey:@"optional_scope"] && [Body(0) count]==4,"no optional or unrelated scope can inherit broad profile rights");
    Resolve(0,Code(),200); CHECK(shown==1 && schedules==1,"validated code shown and polling scheduled");
    [client pollNow]; CHECK(requests.count==1,"poll cannot run before server interval");
    Advance(2); [client pollNow]; CHECK(requests.count==2,"poll starts at server interval");
    CHECK([[Body(1) objectForKey:@"grant_type"] isEqual:@"device_code"] && [[Body(1) objectForKey:@"code"] isEqual:@"fixture-device-code"] && [[Body(1) objectForKey:@"client_secret"] length]==32,"token exchange carries public compatibility profile, not account password");
    [client pollNow]; CHECK(requests.count==2,"no overlapping token polls");
    Resolve(1,OAuthError(@"authorization_pending"),400); CHECK(done==0,"pending is nonterminal");
    Advance(2); [client pollNow]; Resolve(2,OAuthError(@"slow_down"),429);
    Advance(6); [client pollNow]; CHECK(requests.count==3,"slow_down increases minimum interval by five seconds");
    Advance(1); [client pollNow]; Resolve(3,Token(),200);
    CHECK(done==1 && !last && [storedToken isEqual:@"fixture-access-private"],"success stores access token and completes exactly once");
    NSString *expiry=[[[NSString alloc] initWithData:metadata encoding:NSUTF8StringEncoding] autorelease];
    CHECK(expiry.doubleValue>clockDate.timeIntervalSince1970 && [expiry rangeOfString:@"fixture"].location==NSNotFound,"Keychain metadata contains only expiry timestamp");
    [client cancel]; [client pollNow]; CHECK(done==1 && requests.count==4,"terminal state ignores further cancel/poll");
    CheckRequests(); [client release];
}
static void Cancellation(void) {
    Reset(); TestOAuth *client=[[TestOAuth alloc] init]; __block int done=0,shown=0;
    [client startWithCode:^(NSDictionary *code){shown++;} completion:^(NSError *error){CHECK(error.code==NSURLErrorCancelled,"cancel reports cancellation"); done++;}];
    [client cancel]; Resolve(0,Code(),200);
    CHECK(done==1 && shown==0 && writes==0 && [[pending objectAtIndex:0] isCancelled],"cancel propagates and late code response ignored"); [client release];
    Reset(); client=[[TestOAuth alloc] init]; done=0;
    [client startWithCode:nil completion:^(NSError *error){done++;}]; Resolve(0,Code(),200); Advance(2); [client pollNow]; [client cancel]; Resolve(1,Token(),200);
    CHECK(done==1 && writes==0 && [storedToken isEqual:@"previous-access"],"late successful token cannot survive cancellation"); [client release];
    Reset(); client=[[TestOAuth alloc] init]; __block int old=0,new=0;
    [client startWithCode:nil completion:^(NSError *error){old++;}]; Resolve(0,Code(),200); Advance(2); [client pollNow];
    [client startWithCode:nil completion:^(NSError *error){new++;}]; Resolve(1,Token(),200); Resolve(2,Code(),200); Advance(2); [client pollNow]; Resolve(3,Token(),200);
    CHECK(old==1 && new==1 && writes==1,"new session cancels old generation and accepts only current token"); [client release];
}
static void Errors(void) {
    NSArray *errors=[NSArray arrayWithObjects:@"access_denied",@"expired_token",@"invalid_client",@"unsupported-error",nil];
    for(NSString *value in errors) {
        Reset(); TestOAuth *client=[[TestOAuth alloc] init]; __block int done=0;
        [client startWithCode:nil completion:^(NSError *error){done++; CHECK(error!=nil && [error.localizedDescription rangeOfString:@"must-not-leak"].location==NSNotFound,"OAuth error descriptions are sanitized");}];
        Resolve(0,Code(),200); Advance(2); [client pollNow]; Resolve(1,OAuthError(value),400);
        CHECK(done==1 && writes==0,"OAuth refusal is terminal without storage"); [client release];
    }
    NSArray *badValues=[NSArray arrayWithObjects:@0,[NSNumber numberWithBool:YES],@"600",[NSNull null],nil];
    for(id value in badValues) {
        Reset(); TestOAuth *client=[[TestOAuth alloc] init]; __block int done=0;
        NSMutableDictionary *bad=[NSMutableDictionary dictionaryWithDictionary:Code()]; [bad setObject:value forKey:@"expires_in"];
        [client startWithCode:nil completion:^(NSError *error){done++; CHECK(error!=nil,"malformed timing is rejected");}]; Resolve(0,bad,200);
        CHECK(done==1 && schedules==0,"bad code never starts timer"); [client release];
    }
    Reset(); TestOAuth *client=[[TestOAuth alloc] init]; __block int done=0;
    NSMutableDictionary *bad=[NSMutableDictionary dictionaryWithDictionary:Code()]; [bad setObject:@"https://evil.example/device" forKey:@"verification_url"];
    [client startWithCode:nil completion:^(NSError *error){done++;}]; Resolve(0,bad,200); CHECK(done==1 && writes==0,"untrusted verification URL rejected"); [client release];
    Reset(); client=[[TestOAuth alloc] init]; done=0;
    [client startWithCode:nil completion:^(NSError *error){done++; CHECK(error.code==4,"expiry reports timeout");}]; Resolve(0,Code(),200); Advance(600); [client pollNow];
    CHECK(done==1 && requests.count==1,"expired code never polls network"); [client release];
    Reset(); randomFail=YES; client=[[TestOAuth alloc] init]; done=0;
    [client startWithCode:nil completion:^(NSError *error){done++;}]; CHECK(done==1 && requests.count==0,"entropy failure stops before network"); [client release];
    for(int mode=0;mode<2;mode++) {
        Reset(); tokenFail=mode==0; metadataFail=mode==1; client=[[TestOAuth alloc] init]; done=0;
        [client startWithCode:nil completion:^(NSError *error){done++; CHECK(error.code==9,"storage failures propagate sanitized error");}];
        Resolve(0,Code(),200); Advance(2); [client pollNow]; Resolve(1,Token(),200);
        CHECK(done==1 && [storedToken isEqual:@"previous-access"],"storage failure preserves previous account token"); [client release];
    }
    Reset(); synchronous=YES; client=[[TestOAuth alloc] init];
    [client startWithCode:nil completion:nil]; synchronous=NO; Advance(2); [client pollNow];
    CHECK(requests.count==2,"synchronous transport completion does not leave a false in-flight operation"); [client cancel]; [client release];
}
static void Policy(void) {
    CHECK(LMTransportOAuthRequestAllowed("oauth.yandex.ru","POST","/token",65536),"maximum form body accepted");
    CHECK(!LMTransportOAuthRequestAllowed("oauth.yandex.ru.evil","POST","/token",1),"OAuth host suffix attack rejected");
    CHECK(!LMTransportOAuthRequestAllowed("api.music.yandex.net","POST","/token",1),"POST cannot reach API host");
    CHECK(!LMTransportOAuthRequestAllowed("oauth.yandex.ru","GET","/token",1),"GET not enabled for OAuth");
    CHECK(!LMTransportOAuthRequestAllowed("oauth.yandex.ru","POST","/token?extra=1",1),"query not allowed");
    CHECK(!LMTransportOAuthRequestAllowed("oauth.yandex.ru","POST","/%74oken",1),"encoded endpoint alias rejected");
    CHECK(!LMTransportOAuthRequestAllowed("oauth.yandex.ru","POST","/token/",1),"endpoint must match exactly");
    CHECK(!LMTransportOAuthRequestAllowed("oauth.yandex.ru","POST","/token",0) && !LMTransportOAuthRequestAllowed("oauth.yandex.ru","POST","/token",65537),"form bounds enforced");
    CHECK(LMTransportOAuthStatusAllowed(400) && !LMTransportOAuthStatusAllowed(302),"OAuth errors readable, redirects forbidden");
}
static void MalformedAndTransport(void) {
    NSArray *malformed=[NSArray arrayWithObjects:[@"{" dataUsingEncoding:NSUTF8StringEncoding],[NSArray array], [NSNull null], nil];
    for(id value in malformed) {
        Reset(); TestOAuth *client=[[TestOAuth alloc] init]; __block int done=0;
        [client startWithCode:nil completion:^(NSError *error){done++; CHECK(error!=nil,"invalid JSON/envelope rejected");}];
        Resolve(0,value,200); CHECK(done==1 && writes==0,"invalid envelope cannot write credentials"); [client release];
    }
    for(NSString *field in [NSArray arrayWithObjects:@"device_code",@"user_code",@"interval",nil]) {
        Reset(); TestOAuth *client=[[TestOAuth alloc] init]; __block int done=0;
        NSMutableDictionary *value=[NSMutableDictionary dictionaryWithDictionary:Code()]; [value setObject:[NSNull null] forKey:field];
        [client startWithCode:nil completion:^(NSError *error){done++;}]; Resolve(0,value,200);
        CHECK(done==1 && schedules==0,"nested code field types checked before UI/timers"); [client release];
    }
    Reset(); TestOAuth *client=[[TestOAuth alloc] init]; __block int done=0;
    [client startWithCode:nil completion:^(NSError *error){done++; CHECK([error.localizedDescription rangeOfString:@"private"].location==NSNotFound,"transport errors do not disclose raw details");}];
    [(FixtureOperation *)[pending objectAtIndex:0] resolve:nil status:0 error:[NSError errorWithDomain:@"private-fixture-url" code:1 userInfo:[NSDictionary dictionaryWithObject:@"private-token" forKey:NSLocalizedDescriptionKey]]];
    CHECK(done==1 && writes==0,"transport failure completes once without storage"); [client release];
    for(NSString *field in [NSArray arrayWithObjects:@"access_token",@"token_type",@"expires_in",nil]) {
        Reset(); client=[[TestOAuth alloc] init]; done=0;
        [client startWithCode:nil completion:^(NSError *error){done++; CHECK(error!=nil,"malformed token is an error");}]; Resolve(0,Code(),200); Advance(2); [client pollNow];
        NSMutableDictionary *value=[NSMutableDictionary dictionaryWithDictionary:Token()]; [value setObject:[NSNull null] forKey:field]; Resolve(1,value,200);
        CHECK(done==1 && writes==0,"token fields checked before Keychain storage"); [client release];
    }
    Reset(); client=[[TestOAuth alloc] init]; done=0;
    [client startWithCode:nil completion:^(NSError *error){done++;}]; Resolve(0,Code(),200); Advance(2); [client pollNow]; Advance(600); Resolve(1,Token(),200);
    CHECK(done==1 && writes==0,"in-flight success arriving after code expiry is rejected"); [client release];
    Reset(); client=[[TestOAuth alloc] init]; metadata=[[@"prior-expiry" dataUsingEncoding:NSUTF8StringEncoding] retain];
    [client startWithCode:nil completion:nil]; Resolve(0,Code(),200); Advance(2); [client pollNow]; Resolve(1,Token(),200);
    CHECK(metadataUpdates==1 && metadataAdds==0 && metadata.length>0,"existing Keychain expiry is updated without duplicate add"); [client release];
}
static void RealTimer(void) {
    Reset(); LMOAuthClient *client=[[LMOAuthClient alloc] init];
    [client startWithCode:nil completion:nil]; NSMutableDictionary *value=[NSMutableDictionary dictionaryWithDictionary:Code()]; [value setObject:@1 forKey:@"interval"]; Resolve(0,value,200);
    [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:1.2]];
    CHECK(requests.count==2,"actual Foundation timer initiates asynchronous token polling");
    [client cancel]; if(pending.count>1)Resolve(1,Token(),200);
    [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:1.1]];
    CHECK(requests.count==2 && writes==0,"cancel stops actual timer and late poll storage"); [client release];
}
static void VerificationAliases(void) {
    for(NSString *url in [NSArray arrayWithObjects:@"https://ya.ru/device",@"https://oauth.yandex.com/device",nil]) {
        Reset(); TestOAuth *client=[[TestOAuth alloc] init]; __block int shown=0,done=0;
        [client startWithCode:^(NSDictionary *code){shown++; CHECK([[code objectForKey:@"verification_url"] isEqual:url],"validated Yandex verification URL preserved for user");} completion:^(NSError *error){done++;}];
        NSMutableDictionary *code=[NSMutableDictionary dictionaryWithDictionary:Code()]; [code setObject:url forKey:@"verification_url"]; Resolve(0,code,200);
        CHECK(shown==1 && done==0 && schedules==1,"current official Yandex verification aliases accepted"); [client cancel]; [client release];
    }
    for(NSString *url in [NSArray arrayWithObjects:@"http://ya.ru/device",@"https://ya.ru.evil/device",@"https://ya.ru/device?code=fixture",@"https://user@ya.ru/device",@"https://ya.ru:443/device",@"https://ya.ru/device#fragment",nil]) {
        Reset(); TestOAuth *client=[[TestOAuth alloc] init]; __block int shown=0,done=0;
        [client startWithCode:^(NSDictionary *code){shown++;} completion:^(NSError *error){done++;}];
        NSMutableDictionary *code=[NSMutableDictionary dictionaryWithDictionary:Code()]; [code setObject:url forKey:@"verification_url"]; Resolve(0,code,200);
        CHECK(shown==0 && done==1 && schedules==0,"verification URL aliases cannot broaden origin/path policy"); [client release];
    }
}
static void ScopeResponses(void) {
    NSArray *values=[NSArray arrayWithObjects:@"music:content music:read music:write", @"music:write music:content music:read",
        @"music:content music:read music:write payments:all", @"music:content music:read music:write messenger:music",
        @"music:content music:read music:write mobile:all", @"music:content music:read", @"", @42, [NSNull null], nil];
    for(NSUInteger i=0;i<values.count;i++) {
        Reset(); TestOAuth *client=[[TestOAuth alloc] init]; __block int done=0; __block BOOL failed=NO;
        [client startWithCode:nil completion:^(NSError *error){done++; failed=error!=nil;}];
        Resolve(0,Code(),200); Advance(2); [client pollNow];
        NSMutableDictionary *token=[NSMutableDictionary dictionaryWithDictionary:Token()];
        [token setObject:[values objectAtIndex:i] forKey:@"scope"]; Resolve(1,token,200);
        CHECK(done==1 && failed==(i>=2),"returned scope accepts exact music rights and rejects extra/missing/malformed rights");
        CHECK(writes==(i<2?1:0),"unexpected token authority is rejected before Keychain storage");
        if(i>=2)CHECK([storedToken isEqual:@"previous-access"] && metadataUpdates==0,"scope failure preserves previous credential and expiration");
        [client release];
    }
}
int main(void) {
    NSAutoreleasePool *pool=[[NSAutoreleasePool alloc] init]; requests=[[NSMutableArray alloc] init]; pending=[[NSMutableArray alloc] init];
    Happy(); Cancellation(); Errors(); Policy(); MalformedAndTransport(); RealTimer(); VerificationAliases(); ScopeResponses();
    fprintf(stdout,"OAuthContractTests: %d checks, %d failures\n",checks,failures);
    [pending release]; [requests release]; [clockDate release]; [metadata release]; [storedToken release]; [pool drain]; return failures?1:0;
}
