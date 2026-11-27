#ifndef LM_TEST_KEYCHAIN_SECURITY_H
#define LM_TEST_KEYCHAIN_SECURITY_H
/* Test-only Security ABI; no operating-system credential store is used. */
#import <Foundation/Foundation.h>
#include <stdint.h>
typedef int32_t OSStatus;
typedef const void *CFTypeRef;
typedef const void *CFDictionaryRef;
#define errSecSuccess ((OSStatus)0)
#define errSecItemNotFound ((OSStatus)-25300)
#define errSecAuthFailed ((OSStatus)-25293)
extern const void *kSecClassGenericPassword, *kSecClass, *kSecAttrService, *kSecAttrAccount;
extern const void *kSecReturnData, *kSecMatchLimitOne, *kSecMatchLimit, *kCFBooleanTrue;
extern const void *kSecValueData, *kSecAttrAccessible, *kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly;
OSStatus SecItemCopyMatching(CFDictionaryRef query, CFTypeRef *result);
OSStatus SecItemUpdate(CFDictionaryRef query, CFDictionaryRef values);
OSStatus SecItemAdd(CFDictionaryRef values, CFTypeRef *result);
OSStatus SecItemDelete(CFDictionaryRef query);
#define CFRelease(value) [(id)(value) release]
#endif
