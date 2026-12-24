#import <Foundation/Foundation.h>
@class LMPlaybackQueue;

/* Authoritative server membership and current playback history are separate.
 * These projections never start/stop an AVPlayer or replace an active queue. */
@interface LMLikedTracks : NSObject
+ (NSArray *)trackIDsFromReferences:(id)references;
+ (NSArray *)tracks:(NSArray *)tracks matchingIDs:(NSArray *)identifiers;
+ (NSSet *)queueMembershipForOrigin:(NSString *)origin knownIDs:(NSSet *)identifiers;
+ (NSInteger)nextIndexInQueue:(LMPlaybackQueue *)queue tracks:(NSArray *)tracks allowedIDs:(NSSet *)allowed automatically:(BOOL)automatic;
+ (NSInteger)peekNextIndexInQueue:(LMPlaybackQueue *)queue tracks:(NSArray *)tracks allowedIDs:(NSSet *)allowed automatically:(BOOL)automatic;
+ (NSInteger)previousIndexInQueue:(LMPlaybackQueue *)queue tracks:(NSArray *)tracks allowedIDs:(NSSet *)allowed elapsed:(NSTimeInterval)elapsed;
@end
