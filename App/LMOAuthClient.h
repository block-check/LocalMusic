#import <Foundation/Foundation.h>

typedef void (^LMOAuthCodeHandler)(NSDictionary *code);
typedef void (^LMOAuthCompletion)(NSError *error);

/* Direct Yandex device authorization. Code contains user_code,
 * verification_url, expires_in and interval; never an account token.
 * Call on the main thread. Completion runs there exactly once. Successful
 * access tokens go only to LMCredentials/Keychain. A new start cancels the old.
 * Refresh is intentionally not automatic; expiration requires authorization. */
@interface LMOAuthClient : NSObject {
    NSOperation *_operation;
    NSTimer *_timer;
    NSString *_deviceCode;
    NSDate *_expires;
    NSDate *_nextPoll;
    NSTimeInterval _interval;
    NSUInteger _generation;
    LMOAuthCodeHandler _codeHandler;
    LMOAuthCompletion _completion;
    BOOL _active;
}
+ (LMOAuthClient *)sharedClient;
- (void)startWithCode:(LMOAuthCodeHandler)codeHandler completion:(LMOAuthCompletion)completion;
- (void)cancel;
/* Safe deterministic trigger for foreground resume and contract tests.
 * Honors the current deadline and minimum polling interval. */
- (void)pollNow;
@end
