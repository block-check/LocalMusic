#import <Foundation/Foundation.h>

/* Every completion runs on the main thread. Results are unwrapped API result
 * objects (NSDictionary/NSArray), except streamURLForTrackID: returns NSURL.
 * Completion blocks are copied until completion; avoid retaining the client UI
 * indefinitely in callbacks. No access token is sent to CDN requests. */
typedef void (^LMAPICompletion)(id result, NSError *error);

@interface LMAPIClient : NSObject
+ (LMAPIClient *)sharedClient;
+ (BOOL)isAllowedMediaURL:(NSURL *)url;
- (void)accountStatusWithCompletion:(LMAPICompletion)completion;
- (void)searchText:(NSString *)text type:(NSString *)type completion:(LMAPICompletion)completion;
- (void)streamURLForTrackID:(NSString *)trackID completion:(LMAPICompletion)completion;
- (void)likedTracksForUserID:(NSString *)userID completion:(LMAPICompletion)completion;
- (void)tracksForIDs:(NSArray *)trackIDs completion:(LMAPICompletion)completion;
- (void)playlistsForUserID:(NSString *)userID completion:(LMAPICompletion)completion;
- (void)playlistForUserID:(NSString *)userID kind:(NSString *)kind completion:(LMAPICompletion)completion;
@end
