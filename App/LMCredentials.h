#import <Foundation/Foundation.h>

/* Tokens are provided by the user and are never written to preferences or logs. */
@interface LMCredentials : NSObject
+ (NSString *)token;
+ (BOOL)setToken:(NSString *)token error:(NSError **)error;
+ (void)deleteToken;
@end
