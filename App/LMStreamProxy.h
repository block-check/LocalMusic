#import <Foundation/Foundation.h>
@class LMAPIRequest;

/* A capability-protected loopback HTTP endpoint for AVPlayer. Upstream remains
 * verified HTTPS; only validated media URLs and Range are forwarded. */
@interface LMStreamProxy : NSObject {
    NSURL *_remoteURL;
    NSURL *_localURL;
    NSString *_capabilityPath;
    NSOperationQueue *_acceptQueue;
    NSOperationQueue *_workers;
    NSMutableSet *_clients;
    int _listener;
    BOOL _stopped;
    NSString *_trackID;
    NSDate *_remoteURLDate;
    NSCondition *_refreshCondition;
    BOOL _refreshing;
    NSUInteger _refreshGeneration;
    NSError *_refreshError;
    LMAPIRequest *_refreshRequest;
}
@property(nonatomic, readonly, retain) NSURL *localURL;
- (id)initWithURL:(NSURL *)remote error:(NSError **)error;
- (id)initWithTrackID:(NSString *)trackID initialURL:(NSURL *)remote error:(NSError **)error;
- (void)stop;
@end
