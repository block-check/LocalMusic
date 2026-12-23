#import <Foundation/Foundation.h>
@class LMDiskCache, LMContentClient, LMContentRequest, LMAPIRequest;
/* One replaceable next-track job. No playback/UI effects and no errors surfaced.
 * Respects LMPrefetchNext and the shared disk limit; clear invalidates writes. */
@interface LMTrackPrefetcher : NSObject {
    LMDiskCache *_cache;
    LMContentClient *_content;
    LMContentRequest *_contentRequest;
    LMAPIRequest *_streamRequest;
    NSOperationQueue *_queue;
    NSOperation *_worker;
    NSString *_accountKey, *_targetID;
    NSUInteger _serial, _phase, _cacheGeneration;
}
+ (LMTrackPrefetcher *)sharedPrefetcher;
- (id)initWithCache:(LMDiskCache *)cache;
- (void)prefetchTrack:(NSDictionary *)track;
- (void)cancel;
@end
