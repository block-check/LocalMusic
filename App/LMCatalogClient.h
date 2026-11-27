#import <Foundation/Foundation.h>
#import "LMAPIClient.h"

/* Main-thread completions. Track methods return a validated NSArray of track
 * dictionaries, playlists returns playlist dictionaries. No separate backend. */
@interface LMCatalogClient : NSObject
+ (LMCatalogClient *)sharedClient;
- (void)artistTracksForID:(NSString *)artistID completion:(LMAPICompletion)completion;
- (void)albumTracksForID:(NSString *)albumID completion:(LMAPICompletion)completion;
- (void)playlistTracksForUserID:(NSString *)userID kind:(NSString *)kind completion:(LMAPICompletion)completion;
- (void)playlistsForUserID:(NSString *)userID completion:(LMAPICompletion)completion;
- (void)waveTracksAfterID:(NSString *)trackID completion:(LMAPICompletion)completion;
@end
