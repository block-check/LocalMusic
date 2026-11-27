#import <Foundation/Foundation.h>

/* Every completion runs on the main thread. Results are unwrapped API result
 * objects (NSDictionary/NSArray), except streamURLForTrackID: returns NSURL.
 * Completion blocks are copied until completion; avoid retaining the client UI
 * indefinitely in callbacks. No access token is sent to CDN requests. */
typedef void (^LMAPICompletion)(id result, NSError *error);

/* Autoreleased composite handle. Retain while stored. Cancellation stops the
 * current transport, prevents subsequent stages, and suppresses completion. */
@interface LMAPIRequest : NSObject {
@private
    NSOperation *_operation;
    LMAPICompletion _completion;
    NSUInteger _stage;
    BOOL _cancelled, _finished, _playback;
}
- (void)cancel;
- (BOOL)isCancelled;
@end

@interface LMAPIClient : NSObject
+ (LMAPIClient *)sharedClient;
+ (BOOL)isAllowedMediaURL:(NSURL *)url;
- (void)accountStatusWithCompletion:(LMAPICompletion)completion;
- (void)searchText:(NSString *)text type:(NSString *)type completion:(LMAPICompletion)completion;
- (LMAPIRequest *)streamURLForTrackID:(NSString *)trackID completion:(LMAPICompletion)completion;
/* Like writes are never retried automatically. Result is NSNumber YES only
 * after a validated revision response; cancellation cannot undo server writes. */
- (LMAPIRequest *)setTrackID:(NSString *)trackID liked:(BOOL)liked forUserID:(NSString *)userID completion:(LMAPICompletion)completion;
/* Unwrapped nested album dictionaries in server order, excluding bad entries. */
- (void)likedAlbumsForUserID:(NSString *)userID completion:(LMAPICompletion)completion;
- (void)likedTracksForUserID:(NSString *)userID completion:(LMAPICompletion)completion;
- (void)tracksForIDs:(NSArray *)trackIDs completion:(LMAPICompletion)completion;
- (void)playlistsForUserID:(NSString *)userID completion:(LMAPICompletion)completion;
- (void)playlistForUserID:(NSString *)userID kind:(NSString *)kind completion:(LMAPICompletion)completion;
@end
