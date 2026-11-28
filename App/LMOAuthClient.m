#import "LMOAuthClient.h"
#import "LMHTTPTransport.h"
#import "LMCredentials.h"
#import <Security/Security.h>
#import <dispatch/dispatch.h>
#include <Block.h>
#include <math.h>
#include <string.h>

/* Public Android OAuth compatibility profile, not an account credential.
 * Profile source: MarshalX/yandex-music-token, revision
 * 4d90e6b25cccf99d53893b0597272ddb5c3651bf, web-app/src/api.ts.
 * Protocol implementation below is independent. License notice follows.
 * MIT License
 * 
 * Copyright (c) 2023 Ilya (Marshal)
 * 
 * Permission is hereby granted, free of charge, to any person obtaining a copy
 * of this software and associated documentation files (the "Software"), to deal
 * in the Software without restriction, including without limitation the rights
 * to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
 * copies of the Software, and to permit persons to whom the Software is
 * furnished to do so, subject to the following conditions:
 * 
 * The above copyright notice and this permission notice shall be included in all
 * copies or substantial portions of the Software.
 * 
 * THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
 * IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
 * FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
 * AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
 * LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
 * OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
 * SOFTWARE.
 */
static NSString *const LMClientID = @"23cabbbdc6cd418abb4b39c32c41195d";
static NSString *const LMClientCredential = @"53bc75238f0c4d08a118e51fe9203300";
/* Never omit scope: the compatibility profile also registers unrelated rights.
 * music:write is needed for liking/unliking, not payment or account changes.
 * https://www.yandex.ru/dev/id/doc/ru/codes/screen-code-oauth */
static NSString *const LMMusicScope = @"music:content music:read music:write";

static BOOL LMAuthScopeAllowed(id scope) {
    /* Yandex documents this response field as optional. If supplied, require
     * exactly the requested authority before storing the credential. */
    if (!scope) return YES;
    if (![scope isKindOfClass:[NSString class]] || [scope length] > 256) return NO;
    NSMutableSet *actual = [NSMutableSet set];
    for (NSString *part in [scope componentsSeparatedByCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]])
        if (part.length) [actual addObject:part];
    NSSet *expected = [NSSet setWithArray:[LMMusicScope componentsSeparatedByString:@" "]];
    return [actual isEqualToSet:expected];
}

static NSError *LMAuthError(NSInteger code, NSString *message) {
    return [NSError errorWithDomain:@"LocalMusic.OAuth" code:code userInfo:
        [NSDictionary dictionaryWithObject:message forKey:NSLocalizedDescriptionKey]];
}
static NSString *LMFormEscape(NSString *text) {
    NSData *bytes = [text dataUsingEncoding:NSUTF8StringEncoding];
    NSMutableString *result = [NSMutableString string];
    const unsigned char *p = bytes.bytes;
    for (NSUInteger i = 0; i < bytes.length; i++) {
        unsigned c = p[i];
        if ((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '-' || c == '_' || c == '.' || c == '~') [result appendFormat:@"%c", c];
        else [result appendFormat:@"%%%02X", c];
    }
    return result;
}
static BOOL LMAuthString(id value, NSUInteger maximum) {
    return [value isKindOfClass:[NSString class]] && [value length] && [value length] <= maximum &&
        [value rangeOfCharacterFromSet:[NSCharacterSet controlCharacterSet]].location == NSNotFound;
}
static BOOL LMAuthVerificationURL(id address) {
    /* Current Yandex endpoint returns its short official alias. Exact strings
     * also exclude credentials, alternate ports, query/fragment and redirects. */
    return [address isKindOfClass:[NSString class]] &&
        ([address isEqualToString:@"https://ya.ru/device"] ||
         [address isEqualToString:@"https://oauth.yandex.ru/device"] ||
         [address isEqualToString:@"https://oauth.yandex.com/device"]);
}
static BOOL LMAuthSeconds(id value, double maximum, double *number) {
    if (![value isKindOfClass:[NSNumber class]] || strcmp([value objCType], @encode(BOOL)) == 0) return NO;
    double result = [value doubleValue];
    if (!isfinite(result) || result <= 0 || result > maximum) return NO;
    *number = result; return YES;
}
static BOOL LMStoreExpiry(NSDate *expiry, NSError **error) {
    NSDictionary *query = [NSDictionary dictionaryWithObjectsAndKeys:(id)kSecClassGenericPassword, (id)kSecClass,
        @"org.localmusic.legacy.oauth.expiration", (id)kSecAttrService, @"access-token", (id)kSecAttrAccount, nil];
    NSData *data = [[NSString stringWithFormat:@"%.0f", expiry.timeIntervalSince1970] dataUsingEncoding:NSUTF8StringEncoding];
    NSDictionary *update = [NSDictionary dictionaryWithObject:data forKey:(id)kSecValueData];
    OSStatus status = SecItemUpdate((CFDictionaryRef)query, (CFDictionaryRef)update);
    if (status == errSecItemNotFound) {
        NSMutableDictionary *add = [NSMutableDictionary dictionaryWithDictionary:query];
        [add addEntriesFromDictionary:update];
        [add setObject:(id)kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly forKey:(id)kSecAttrAccessible];
        status = SecItemAdd((CFDictionaryRef)add, NULL);
    }
    if (status != errSecSuccess && error) *error = LMAuthError(9, @"Could not save the expiration date in Keychain.");
    return status == errSecSuccess;
}

@interface LMOAuthClient ()
- (NSDate *)now;
- (void)schedulePoll;
- (void)finish:(NSError *)error;
- (void)sendPath:(NSString *)path fields:(NSDictionary *)fields generation:(NSUInteger)generation initial:(BOOL)initial;
@end

@implementation LMOAuthClient
+ (LMOAuthClient *)sharedClient { static LMOAuthClient *client; @synchronized(self) { if (!client) client = [[self alloc] init]; } return client; }
- (NSDate *)now { return [NSDate date]; }
- (void)startWithCode:(LMOAuthCodeHandler)codeHandler completion:(LMOAuthCompletion)completion {
    if (![NSThread isMainThread]) { dispatch_async(dispatch_get_main_queue(), ^{ [self startWithCode:codeHandler completion:completion]; }); return; }
    [self cancel];
    if (_active) return; /* A cancelled session's completion started a newer one. */
    _active = YES; ++_generation;
    _codeHandler = codeHandler ? Block_copy(codeHandler) : NULL;
    _completion = completion ? Block_copy(completion) : NULL;
    unsigned char random[16];
    if (SecRandomCopyBytes(kSecRandomDefault, sizeof(random), random) != errSecSuccess) { [self finish:LMAuthError(1, @"Could not create a device identifier.")]; return; }
    NSMutableString *device = [NSMutableString string];
    for (NSUInteger i = 0; i < sizeof(random); i++) [device appendFormat:@"%02x", random[i]];
    [self sendPath:@"/device/code" fields:[NSDictionary dictionaryWithObjectsAndKeys:LMClientID, @"client_id", device, @"device_id", @"LocalMusic · iPhone", @"device_name", LMMusicScope, @"scope", nil] generation:_generation initial:YES];
}
- (void)sendPath:(NSString *)path fields:(NSDictionary *)fields generation:(NSUInteger)generation initial:(BOOL)initial {
    NSMutableArray *pieces = [NSMutableArray array];
    for (NSString *key in [[fields allKeys] sortedArrayUsingSelector:@selector(compare:)])
        [pieces addObject:[NSString stringWithFormat:@"%@=%@", LMFormEscape(key), LMFormEscape([fields objectForKey:key])]];
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:[@"https://oauth.yandex.ru" stringByAppendingString:path]]];
    request.HTTPMethod = @"POST";
    request.HTTPBody = [[pieces componentsJoinedByString:@"&"] dataUsingEncoding:NSUTF8StringEncoding];
    [request setValue:@"application/x-www-form-urlencoded" forHTTPHeaderField:@"Content-Type"];
    [request setValue:@"application/json" forHTTPHeaderField:@"Accept"];
    __block BOOL completed = NO;
    NSOperation *operation = [LMHTTPTransport sendRequest:request completion:^(NSData *data, NSHTTPURLResponse *response, NSError *transportError) {
        completed = YES;
        if (!_active || generation != _generation) return;
        [_operation release]; _operation = nil;
        if (transportError) { [self finish:LMAuthError(2, @"Could not connect to Yandex. Check your network and sign in again.")]; return; }
        if (![data isKindOfClass:[NSData class]] || data.length > 65536) { [self finish:LMAuthError(3, @"Unsupported authorization response.")]; return; }
        id json = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
        if (![json isKindOfClass:[NSDictionary class]]) { [self finish:LMAuthError(3, @"Unsupported authorization response.")]; return; }
        id oauthError = [json objectForKey:@"error"];
        if (oauthError) {
            if (!initial && [oauthError isKindOfClass:[NSString class]] &&
                ([oauthError isEqualToString:@"authorization_pending"] || [oauthError isEqualToString:@"slow_down"])) {
                if ([oauthError isEqualToString:@"slow_down"]) _interval += 5.0;
                if ([_expires compare:[self now]] != NSOrderedDescending) { [self finish:LMAuthError(4, @"The code has expired. Sign in again.")]; return; }
                [_nextPoll release]; _nextPoll = [[[self now] dateByAddingTimeInterval:_interval] retain];
                [self schedulePoll]; return;
            }
            NSString *message = [oauthError isEqual:@"access_denied"] ? @"Access was denied. Sign-in cancelled." :
                [oauthError isEqual:@"expired_token"] ? @"The code has expired. Sign in again." :
                [oauthError isEqual:@"invalid_client"] ? @"Yandex rejected the application profile. Update the app." : @"Yandex rejected authorization. Sign in again.";
            [self finish:LMAuthError(5, message)]; return;
        }
        if (response.statusCode != 200) { [self finish:LMAuthError(3, @"Unsupported authorization response.")]; return; }
        double seconds = 0;
        if (initial) {
            id code = [json objectForKey:@"device_code"], user = [json objectForKey:@"user_code"], address = [json objectForKey:@"verification_url"];
            double interval = 5;
            if (!LMAuthString(code, 2048) || !LMAuthString(user, 128) ||
                !LMAuthVerificationURL(address) ||
                !LMAuthSeconds([json objectForKey:@"expires_in"], 86400, &seconds) ||
                ([json objectForKey:@"interval"] && !LMAuthSeconds([json objectForKey:@"interval"], 300, &interval))) {
                [self finish:LMAuthError(3, @"Unsupported authorization code.")]; return;
            }
            _deviceCode = [code copy]; _interval = MAX(1, interval);
            _expires = [[[self now] dateByAddingTimeInterval:seconds] retain];
            _nextPoll = [[[self now] dateByAddingTimeInterval:_interval] retain];
            NSDictionary *visible = [NSDictionary dictionaryWithObjectsAndKeys:user, @"user_code", address, @"verification_url",
                [NSNumber numberWithDouble:seconds], @"expires_in", [NSNumber numberWithDouble:_interval], @"interval", nil];
            LMOAuthCodeHandler callback = _codeHandler ? Block_copy(_codeHandler) : NULL;
            if (callback) { callback(visible); Block_release(callback); }
            if (_active && generation == _generation) [self schedulePoll];
        } else {
            if (!LMAuthScopeAllowed([json objectForKey:@"scope"])) {
                [self finish:LMAuthError(10, @"Yandex returned unexpected access rights. Sign in again.")]; return;
            }
            id token = [json objectForKey:@"access_token"], type = [json objectForKey:@"token_type"];
            if (!LMAuthString(token, 8192) || ![type isKindOfClass:[NSString class]] || [type caseInsensitiveCompare:@"bearer"] != NSOrderedSame ||
                !LMAuthSeconds([json objectForKey:@"expires_in"], 10.0 * 366 * 86400, &seconds) ||
                [_expires compare:[self now]] != NSOrderedDescending) { [self finish:LMAuthError(3, @"Unsupported authorization token.")]; return; }
            NSString *previous = [[LMCredentials token] copy];
            NSError *storage = nil;
            BOOL stored = [LMCredentials setToken:token error:&storage];
            if (stored && !LMStoreExpiry([[self now] dateByAddingTimeInterval:seconds], &storage)) {
                if (previous.length) [LMCredentials setToken:previous error:NULL]; else [LMCredentials deleteToken];
                stored = NO;
            }
            [previous release];
            [self finish:stored ? nil : LMAuthError(9, @"Could not save the token in Keychain.")];
        }
    }];
    if (!completed && _active && generation == _generation) _operation = [operation retain];
}
- (void)schedulePoll {
    [_timer invalidate]; [_timer release]; _timer = nil;
    if (!_active || !_deviceCode) return;
    NSTimeInterval delay = MIN([_nextPoll timeIntervalSinceDate:[self now]], [_expires timeIntervalSinceDate:[self now]]);
    _timer = [[NSTimer scheduledTimerWithTimeInterval:MAX(0.05, delay) target:self selector:@selector(pollTimer:) userInfo:nil repeats:NO] retain];
}
- (void)pollTimer:(NSTimer *)timer { [self pollNow]; }
- (void)pollNow {
    if (!_active || !_deviceCode) return;
    if ([_expires compare:[self now]] != NSOrderedDescending) { [self finish:LMAuthError(4, @"The code has expired. Sign in again.")]; return; }
    if (_operation) return;
    if ([_nextPoll compare:[self now]] == NSOrderedDescending) { [self schedulePoll]; return; }
    [_timer invalidate]; [_timer release]; _timer = nil;
    [self sendPath:@"/token" fields:[NSDictionary dictionaryWithObjectsAndKeys:@"device_code", @"grant_type", _deviceCode, @"code", LMClientID, @"client_id", LMClientCredential, @"client_secret", nil] generation:_generation initial:NO];
}
- (void)finish:(NSError *)error {
    if (!_active) return;
    _active = NO; ++_generation;
    [_timer invalidate]; [_timer release]; _timer = nil;
    NSOperation *operation = _operation; _operation = nil; [operation cancel]; [operation release];
    [_deviceCode release]; _deviceCode = nil; [_expires release]; _expires = nil; [_nextPoll release]; _nextPoll = nil;
    LMOAuthCompletion callback = _completion ? Block_copy(_completion) : NULL;
    if (_completion) Block_release(_completion); _completion = NULL;
    if (_codeHandler) Block_release(_codeHandler); _codeHandler = NULL;
    if (callback) { callback(error); Block_release(callback); }
}
- (void)cancel {
    if (![NSThread isMainThread]) { dispatch_async(dispatch_get_main_queue(), ^{ [self cancel]; }); return; }
    [self finish:LMAuthError(NSURLErrorCancelled, @"Sign-in cancelled.")];
}
- (void)dealloc {
    _active = NO; ++_generation;
    [_timer invalidate]; [_timer release]; [_operation cancel]; [_operation release];
    [_deviceCode release]; [_expires release]; [_nextPoll release];
    if (_codeHandler) Block_release(_codeHandler); if (_completion) Block_release(_completion);
    [super dealloc];
}
@end
