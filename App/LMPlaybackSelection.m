#import "LMPlaybackSelection.h"
#import "LMPlaybackQueue.h"
#include <math.h>

static BOOL LMSelectionState(NSString *state) {
    return [state isKindOfClass:[NSString class]] &&
        [@[@"preparing",@"buffering",@"ready",@"paused",@"failed"] containsObject:state];
}
static NSTimeInterval LMSelectionPosition(NSTimeInterval position) {
    return isfinite(position) && position >= 0 ? position : 0;
}
@implementation LMPlaybackSelection
@synthesize observer = _observer;
- (NSDictionary *)track { return _track; }
- (NSString *)state { return _state ?: @"paused"; }
- (NSTimeInterval)position { return _position; }
- (NSUInteger)generation { return _generation; }
- (BOOL)flipRight { return _flipRight; }
- (BOOL)selectTrack:(NSDictionary *)track position:(NSTimeInterval)position generation:(NSUInteger)generation flipRight:(BOOL)flipRight {
    if (![LMPlaybackQueue canonicalTrackID:track] || generation < _generation) return NO;
    NSDictionary *snapshot = [track copy];
    [_track release]; _track = snapshot;
    [_state release]; _state = [@"preparing" copy];
    _position = LMSelectionPosition(position); _generation = generation; _flipRight = flipRight;
    [_observer playbackSelectionChanged:self];
    return YES;
}
- (BOOL)transitionTo:(NSString *)state position:(NSTimeInterval)position generation:(NSUInteger)generation {
    if (!_track || generation != _generation || !LMSelectionState(state)) return NO;
    NSString *snapshot = [state copy];
    [_state release]; _state = snapshot; _position = LMSelectionPosition(position);
    [_observer playbackSelectionChanged:self]; return YES;
}
- (BOOL)advanceTo:(NSString *)state position:(NSTimeInterval)position generation:(NSUInteger)generation {
    if (!_track || generation < _generation || !LMSelectionState(state)) return NO;
    _generation = generation;
    return [self transitionTo:state position:position generation:generation];
}
- (NSDictionary *)userInfoForPlayer:(id)player {
    NSMutableDictionary *info = [NSMutableDictionary dictionaryWithObjectsAndKeys:
        self.state,@"playbackState",[NSNumber numberWithDouble:_position],@"position",
        [NSNumber numberWithBool:_flipRight],@"artworkFlipRight",nil];
    if (player) [info setObject:player forKey:@"player"];
    return info;
}
- (void)reset {
    [_track release]; _track = nil; [_state release]; _state = nil;
    _position = 0; _generation = 0; _flipRight = NO;
}
- (void)dealloc { [_track release]; [_state release]; [super dealloc]; }
@end
