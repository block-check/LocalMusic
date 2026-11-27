#import <Foundation/Foundation.h>

typedef NS_ENUM(NSInteger, LMRepeatMode) {
    LMRepeatOff = 0,
    LMRepeatOne = 1,
    LMRepeatAll = 2
};

/* Values returned are always indices into the original tracks array. Shuffle
 * changes traversal order, preserving the currently selected original index. */
@interface LMPlaybackQueue : NSObject {
    NSUInteger _count;
    NSInteger _currentIndex;
    NSMutableArray *_order;
    NSUInteger _position;
    BOOL _shuffled;
    LMRepeatMode _repeatMode;
}
@property(nonatomic, readonly) NSInteger currentIndex;
@property(nonatomic, assign, getter=isShuffled) BOOL shuffled;
@property(nonatomic, assign) LMRepeatMode repeatMode;
- (id)initWithTracks:(NSArray *)tracks startIndex:(NSInteger)index;
/* Versioned, validated permutation preserves shuffle history and repeat mode. */
- (NSDictionary *)sessionState;
- (id)initWithTracks:(NSArray *)tracks sessionState:(NSDictionary *)state;
- (BOOL)selectIndex:(NSInteger)index;
- (NSInteger)nextIndexAutomatically:(BOOL)automatic;
- (NSInteger)previousIndex;
- (NSInteger)previousIndexForElapsedTime:(NSTimeInterval)elapsed;
@end
