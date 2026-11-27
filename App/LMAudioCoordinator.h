#import <Foundation/Foundation.h>

@protocol LMAudioRemoteOwner <NSObject>
- (void)handleRemoteSubtype:(NSInteger)subtype;
@end

/* Last play notification selects the remote-control owner. The coordinator
 * intentionally retains that owner until replaced or explicitly deactivated.
 * Controllers should not retain the coordinator. There is no UIKit dependency. */
@interface LMAudioCoordinator : NSObject {
    id<LMAudioRemoteOwner> _owner;
}
+ (LMAudioCoordinator *)sharedCoordinator;
- (void)activateOwner:(id)owner;
- (void)deactivateOwner:(id)owner;
- (void)handleRemoteSubtype:(NSInteger)subtype;
@end
