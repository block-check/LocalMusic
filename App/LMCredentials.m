#import "LMCredentials.h"
#import <Security/Security.h>

@implementation LMCredentials
+ (NSMutableDictionary *)query {
    return [NSMutableDictionary dictionaryWithObjectsAndKeys:
        (id)kSecClassGenericPassword, (id)kSecClass,
        @"org.localmusic.legacy.oauth", (id)kSecAttrService,
        @"yandex-music", (id)kSecAttrAccount, nil];
}
+ (NSString *)token {
    NSMutableDictionary *query = [self query];
    [query setObject:(id)kCFBooleanTrue forKey:(id)kSecReturnData];
    [query setObject:(id)kSecMatchLimitOne forKey:(id)kSecMatchLimit];
    CFTypeRef value = NULL;
    OSStatus status = SecItemCopyMatching((CFDictionaryRef)query, &value);
    if (status != errSecSuccess || !value) return nil;
    NSString *result = [[[NSString alloc] initWithData:(NSData *)value encoding:NSUTF8StringEncoding] autorelease];
    CFRelease(value);
    return result;
}
+ (BOOL)setToken:(NSString *)token error:(NSError **)error {
    if (![token isKindOfClass:[NSString class]] || [token length] < 1 || [token length] > 8192 ||
        [token rangeOfCharacterFromSet:[[NSCharacterSet characterSetWithCharactersInString:
            @"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._~+/=-"] invertedSet]].location != NSNotFound) {
        if (error) *error = [NSError errorWithDomain:@"LocalMusic.Credentials" code:1 userInfo:
            [NSDictionary dictionaryWithObject:@"Enter the token only, without the OAuth prefix or spaces." forKey:NSLocalizedDescriptionKey]];
        return NO;
    }
    NSMutableDictionary *query = [self query];
    NSDictionary *values = [NSDictionary dictionaryWithObjectsAndKeys:
        [token dataUsingEncoding:NSUTF8StringEncoding], (id)kSecValueData,
        (id)kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly, (id)kSecAttrAccessible, nil];
    OSStatus status = SecItemUpdate((CFDictionaryRef)query, (CFDictionaryRef)values);
    if (status == errSecItemNotFound) {
        [query addEntriesFromDictionary:values];
        status = SecItemAdd((CFDictionaryRef)query, NULL);
    }
    if (status != errSecSuccess && error) *error = [NSError errorWithDomain:@"LocalMusic.Credentials" code:status userInfo:
        [NSDictionary dictionaryWithObject:[NSString stringWithFormat:@"Could not save the token in Keychain (error %ld).", (long)status] forKey:NSLocalizedDescriptionKey]];
    return status == errSecSuccess;
}
+ (void)deleteToken { SecItemDelete((CFDictionaryRef)[self query]); }
@end
