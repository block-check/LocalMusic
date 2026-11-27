#import <Foundation/Foundation.h>
#import <Security/Security.h>
#import "LMCredentials.h"

const void *kSecClassGenericPassword = @"class.genericPassword", *kSecClass = @"class";
const void *kSecAttrService = @"service", *kSecAttrAccount = @"account";
const void *kSecReturnData = @"returnData", *kSecMatchLimitOne = @"one";
const void *kSecMatchLimit = @"limit", *kCFBooleanTrue = @"true";
const void *kSecValueData = @"data", *kSecAttrAccessible = @"accessible";
const void *kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly = @"afterFirstUnlockThisDeviceOnly";
static NSData *stored;
static NSDictionary *lastQuery, *lastValues;
static OSStatus copyStatus, updateStatus, addStatus;
static unsigned copies, updates, adds, deletes;
static unsigned checks, failures;
#define CHECK(condition, description) do { checks++; if (!(condition)) { failures++; fprintf(stderr,"FAIL: %s\n",description); } } while (0)

static void Record(CFDictionaryRef query, CFDictionaryRef values) {
    [lastQuery release]; lastQuery = [(NSDictionary *)query copy];
    [lastValues release]; lastValues = [(NSDictionary *)values copy];
}
static void Store(NSData *data) { [stored release]; stored = [data copy]; }
static void Reset(void) {
    Store(nil); [lastQuery release]; lastQuery = nil; [lastValues release]; lastValues = nil;
    copyStatus = errSecItemNotFound; updateStatus = errSecSuccess; addStatus = errSecSuccess;
    copies = updates = adds = deletes = 0;
}
static BOOL Scoped(NSDictionary *query) {
    return [[query objectForKey:(id)kSecClass] isEqual:(id)kSecClassGenericPassword] &&
        [[query objectForKey:(id)kSecAttrService] isEqual:@"org.localmusic.legacy.oauth"] &&
        [[query objectForKey:(id)kSecAttrAccount] isEqual:@"yandex-music"];
}
OSStatus SecItemCopyMatching(CFDictionaryRef query, CFTypeRef *result) {
    copies++; Record(query, NULL); if (result) *result = NULL;
    if (copyStatus == errSecSuccess && result) *result = (CFTypeRef)[stored retain];
    return copyStatus;
}
OSStatus SecItemUpdate(CFDictionaryRef query, CFDictionaryRef values) {
    updates++; Record(query, values);
    if (updateStatus == errSecSuccess) { Store([(NSDictionary *)values objectForKey:(id)kSecValueData]); copyStatus = errSecSuccess; }
    return updateStatus;
}
OSStatus SecItemAdd(CFDictionaryRef query, CFTypeRef *result) {
    adds++; Record(query, NULL); if (result) *result = NULL;
    if (addStatus == errSecSuccess) { Store([(NSDictionary *)query objectForKey:(id)kSecValueData]); copyStatus = errSecSuccess; }
    return addStatus;
}
OSStatus SecItemDelete(CFDictionaryRef query) { deletes++; Record(query, NULL); Store(nil); copyStatus = errSecItemNotFound; return errSecSuccess; }

static void TestValidation(void) {
    NSString *oversized = [@"a" stringByPaddingToLength:8193 withString:@"a" startingAtIndex:0];
    NSArray *invalid = [NSArray arrayWithObjects:@"", @"OAuth abc", @"abc\nAuthorization: forged", @"abc\r\n", @"a:b", @"ümlaut", oversized, [NSNull null], nil];
    for (id value in invalid) {
        Reset(); NSError *error = nil;
        BOOL saved = [LMCredentials setToken:value error:&error];
        CHECK(!saved && error.code == 1 && updates == 0 && adds == 0, "invalid input rejected before Keychain call");
    }
    Reset(); CHECK(![LMCredentials setToken:nil error:NULL] && updates == 0, "nil input/error pointer safe");
    NSString *limit = [@"a" stringByPaddingToLength:8192 withString:@"a" startingAtIndex:0];
    Reset(); CHECK([LMCredentials setToken:limit error:NULL] && updates == 1, "maximum token length accepted");
}
static void TestWrites(void) {
    NSString *fixture = @"fixture_only.ABC123+/=-"; NSData *bytes = [fixture dataUsingEncoding:NSUTF8StringEncoding];
    Reset(); NSError *error = nil;
    CHECK([LMCredentials setToken:fixture error:&error] && error == nil, "update success");
    CHECK(updates == 1 && adds == 0 && copies == 0 && deletes == 0, "update does not read/add/delete");
    CHECK(Scoped(lastQuery) && [lastQuery count] == 3, "update exact service/account/class scope");
    CHECK([[lastValues objectForKey:(id)kSecValueData] isEqual:bytes], "token encoded as UTF8 data");
    CHECK([[lastValues objectForKey:(id)kSecAttrAccessible] isEqual:(id)kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly], "device-only background accessibility");
    CHECK([lastValues count] == 2, "only data and accessibility updated");
    Reset(); updateStatus = errSecItemNotFound;
    CHECK([LMCredentials setToken:fixture error:NULL] && updates == 1 && adds == 1, "missing item invokes add once");
    CHECK(Scoped(lastQuery) && [lastQuery count] == 5 && [[lastQuery objectForKey:(id)kSecValueData] isEqual:bytes], "add combines exact scope with data");
    CHECK([[lastQuery objectForKey:(id)kSecAttrAccessible] isEqual:(id)kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly], "add retains device-only accessibility");
    Reset(); updateStatus = errSecAuthFailed; error = nil;
    CHECK(![LMCredentials setToken:fixture error:&error] && error.code == errSecAuthFailed && [error.domain isEqual:@"LocalMusic.Credentials"], "update denial propagated");
    CHECK(updates == 1 && adds == 0 && stored == nil, "denial never falls back to add or plaintext");
    Reset(); updateStatus = errSecItemNotFound; addStatus = errSecAuthFailed; error = nil;
    CHECK(![LMCredentials setToken:fixture error:&error] && error.code == errSecAuthFailed && adds == 1 && stored == nil, "add denial propagated");
}
static void TestReadsAndDelete(void) {
    Reset(); CHECK([LMCredentials token] == nil && copies == 1, "missing item returns nil");
    CHECK(Scoped(lastQuery) && [lastQuery count] == 5 && [[lastQuery objectForKey:(id)kSecReturnData] isEqual:(id)kCFBooleanTrue] && [[lastQuery objectForKey:(id)kSecMatchLimit] isEqual:(id)kSecMatchLimitOne], "read scope/data/single-result flags");
    Reset(); Store([@"fixture_read" dataUsingEncoding:NSUTF8StringEncoding]); copyStatus = errSecSuccess;
    CHECK([[LMCredentials token] isEqual:@"fixture_read"], "UTF8 fixture read exactly");
    Reset(); copyStatus = errSecSuccess; CHECK([LMCredentials token] == nil, "success with no returned object safe");
    Reset(); const unsigned char malformed[] = {0xff,0xff}; Store([NSData dataWithBytes:malformed length:2]); copyStatus = errSecSuccess;
    CHECK([LMCredentials token] == nil, "invalid UTF8 read rejected");
    Reset(); copyStatus = errSecAuthFailed; CHECK([LMCredentials token] == nil, "read denial returns nil");
    Reset(); Store([@"fixture_delete" dataUsingEncoding:NSUTF8StringEncoding]); [LMCredentials deleteToken];
    CHECK(deletes == 1 && Scoped(lastQuery) && [lastQuery count] == 3, "delete exact service/account scope");
    CHECK(stored == nil && updates == 0 && adds == 0, "delete only clears scoped fixture");
}
int main(void) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    TestValidation(); TestWrites(); TestReadsAndDelete(); Reset();
    printf("Credentials contract checks: %u, failures: %u\n", checks, failures);
    [pool drain]; return failures ? 1 : 0;
}
