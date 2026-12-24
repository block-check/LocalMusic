#import <Foundation/Foundation.h>

@class LMPlaybackSelection;
@protocol LMPlaybackSelectionObserver <NSObject>
- (void)playbackSelectionChanged:(LMPlaybackSelection *)selection;
@end

/* Selected metadata exists independently of a playable audio item. All methods
 * run on the main thread. Async audio callbacks carry the selection generation;
 * only explicit actions may advance it. The observer is not retained. */
@interface LMPlaybackSelection : NSObject {
    NSDictionary *_track;
    NSString *_state;
    NSTimeInterval _position;
    NSUInteger _generation;
    BOOL _flipRight;
    id<LMPlaybackSelectionObserver> _observer;
}
@property(nonatomic, assign) id<LMPlaybackSelectionObserver> observer;
@property(nonatomic, readonly) NSDictionary *track;
@property(nonatomic, readonly) NSString *state;
@property(nonatomic, readonly) NSTimeInterval position;
@property(nonatomic, readonly) NSUInteger generation;
@property(nonatomic, readonly) BOOL flipRight;
- (BOOL)selectTrack:(NSDictionary *)track position:(NSTimeInterval)position generation:(NSUInteger)generation flipRight:(BOOL)flipRight;
- (BOOL)transitionTo:(NSString *)state position:(NSTimeInterval)position generation:(NSUInteger)generation;
- (BOOL)advanceTo:(NSString *)state position:(NSTimeInterval)position generation:(NSUInteger)generation;
- (NSDictionary *)userInfoForPlayer:(id)player;
- (void)reset;
@end
