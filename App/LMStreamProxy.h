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
    NSError *_lastError;
}
@property(nonatomic, readonly, retain) NSURL *localURL;
/* Fixed messages and numeric causes only; no URLs, credentials or API bodies. */
@property(nonatomic, readonly, retain) NSError *lastError;
- (id)initWithURL:(NSURL *)remote error:(NSError **)error;
- (id)initWithTrackID:(NSString *)trackID initialURL:(NSURL *)remote error:(NSError **)error;
- (void)stop;
@end
