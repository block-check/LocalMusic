#import <Foundation/Foundation.h>

typedef NS_ENUM(NSInteger, LMRepeatMode) {
    LMRepeatOff = 0,
    LMRepeatOne = 1,
    LMRepeatAll = 2
};

/* Values returned are always indices into the original tracks array. Shuffle
 * changes traversal order, preserving the currently selected original index. */
@interface LMPlaybackQueue : NSObject <NSCopying> {
    NSUInteger _count;
    NSInteger _currentIndex;
    NSMutableArray *_order;
    NSUInteger _position;
    BOOL _shuffled;
    LMRepeatMode _repeatMode;
}
@property(nonatomic, readonly) NSInteger currentIndex;
@property(nonatomic, readonly, getter=isAtEnd) BOOL atEnd;
@property(nonatomic, assign, getter=isShuffled) BOOL shuffled;
@property(nonatomic, assign) LMRepeatMode repeatMode;
- (id)initWithTracks:(NSArray *)tracks startIndex:(NSInteger)index;
/* Versioned, validated permutation preserves shuffle history and repeat mode. */
- (NSDictionary *)sessionState;
- (id)initWithTracks:(NSArray *)tracks sessionState:(NSDictionary *)state;
/* Appends traversal positions without moving the cursor or changing options.
 * Shuffle, when enabled, affects only the newly appended tail. */
- (BOOL)appendTracks:(NSArray *)tracks;
/* Wave boundary overlap is removed by canonical numeric track ID. All existing
 * history remains; malformed/missing IDs and within-batch duplicates are skipped. */
+ (NSString *)canonicalTrackID:(id)track;
+ (NSArray *)tracksFromBatch:(id)batch excludingTracks:(NSArray *)existing;
- (BOOL)selectIndex:(NSInteger)index;
- (NSInteger)nextIndexAutomatically:(BOOL)automatic;
/* Read-only lookahead: same next result, without advancing shuffle/history. */
- (NSInteger)peekNextIndexAutomatically:(BOOL)automatic;
- (NSInteger)previousIndex;
- (NSInteger)previousIndexForElapsedTime:(NSTimeInterval)elapsed;
@end
