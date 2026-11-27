#import "LMPlaybackQueue.h"
#include <stdlib.h>
#include <math.h>

@implementation LMPlaybackQueue
@synthesize currentIndex = _currentIndex;
@synthesize shuffled = _shuffled;
@synthesize repeatMode = _repeatMode;

- (id)initWithTracks:(NSArray *)tracks startIndex:(NSInteger)index {
    if ((self = [super init])) {
        _count = [tracks isKindOfClass:[NSArray class]] ? [tracks count] : 0;
        _order = [[NSMutableArray alloc] initWithCapacity:_count];
        for (NSUInteger i = 0; i < _count; i++) [_order addObject:[NSNumber numberWithUnsignedInteger:i]];
        _currentIndex = _count ? ((index >= 0 && (NSUInteger)index < _count) ? index : 0) : -1;
        _position = _currentIndex >= 0 ? (NSUInteger)_currentIndex : 0;
        _repeatMode = LMRepeatOff;
    }
    return self;
}

- (NSDictionary *)sessionState {
    return [NSDictionary dictionaryWithObjectsAndKeys:@1, @"version",
        [NSNumber numberWithInteger:_currentIndex], @"index",
        [NSNumber numberWithUnsignedInteger:_position], @"position",
        [NSNumber numberWithBool:_shuffled], @"shuffle",
        [NSNumber numberWithInteger:_repeatMode], @"repeat",
        [[_order copy] autorelease], @"order", nil];
}
- (id)initWithTracks:(NSArray *)tracks sessionState:(NSDictionary *)state {
    if (![tracks isKindOfClass:[NSArray class]] || ![tracks count] || [tracks count] > 1000 || ![state isKindOfClass:[NSDictionary class]]) { [self release]; return nil; }
    for (NSString *key in [NSArray arrayWithObjects:@"version", @"index", @"position", @"shuffle", @"repeat", nil]) {
        id value = [state objectForKey:key];
        if (![value isKindOfClass:[NSNumber class]] || !isfinite([value doubleValue]) || [value doubleValue] != (double)[value integerValue]) { [self release]; return nil; }
    }
    NSInteger index = [[state objectForKey:@"index"] integerValue], position = [[state objectForKey:@"position"] integerValue];
    NSInteger repeat = [[state objectForKey:@"repeat"] integerValue], shuffle = [[state objectForKey:@"shuffle"] integerValue];
    NSArray *order = [state objectForKey:@"order"];
    if ([[state objectForKey:@"version"] integerValue] != 1 || index < 0 || (NSUInteger)index >= [tracks count] || position < 0 || (NSUInteger)position >= [tracks count] || repeat < LMRepeatOff || repeat > LMRepeatAll || (shuffle != 0 && shuffle != 1) || ![order isKindOfClass:[NSArray class]] || [order count] != [tracks count]) { [self release]; return nil; }
    NSMutableIndexSet *seen = [NSMutableIndexSet indexSet];
    for (NSUInteger i = 0; i < [order count]; i++) {
        id value = [order objectAtIndex:i]; NSInteger item = [value isKindOfClass:[NSNumber class]] ? [value integerValue] : -1;
        if (item < 0 || (NSUInteger)item >= [tracks count] || [value doubleValue] != (double)item || [seen containsIndex:(NSUInteger)item] || (!shuffle && item != (NSInteger)i)) { [self release]; return nil; }
        [seen addIndex:(NSUInteger)item];
    }
    if ([[order objectAtIndex:(NSUInteger)position] integerValue] != index) { [self release]; return nil; }
    if ((self = [self initWithTracks:tracks startIndex:index])) {
        [_order release]; _order = [order mutableCopy]; _position = (NSUInteger)position;
        _shuffled = (BOOL)shuffle; _repeatMode = (LMRepeatMode)repeat;
    }
    return self;
}

- (void)setRepeatMode:(LMRepeatMode)mode {
    _repeatMode = mode >= LMRepeatOff && mode <= LMRepeatAll ? mode : LMRepeatOff;
}

- (BOOL)selectIndex:(NSInteger)index {
    if (index < 0 || (NSUInteger)index >= _count) return NO;
    NSUInteger position = [_order indexOfObject:[NSNumber numberWithInteger:index]];
    if (position == NSNotFound) return NO;
    _currentIndex = index; _position = position; return YES;
}

- (void)setShuffled:(BOOL)shuffled {
    shuffled = !!shuffled;
    if (_shuffled == shuffled) return;
    _shuffled = shuffled;
    [_order removeAllObjects];
    for (NSUInteger i = 0; i < _count; i++) [_order addObject:[NSNumber numberWithUnsignedInteger:i]];
    if (_shuffled && _count) {
        /* Pin the current track first, then Fisher-Yates the remaining indices.
         * Enabling shuffle starts a complete cycle without skipping tracks. */
        [_order exchangeObjectAtIndex:0 withObjectAtIndex:(NSUInteger)_currentIndex];
        for (NSUInteger i = _count - 1; i > 1; i--) {
            NSUInteger j = 1 + arc4random_uniform((uint32_t)i);
            [_order exchangeObjectAtIndex:i withObjectAtIndex:j];
        }
        _position = 0;
    } else {
        _position = _currentIndex >= 0 ? (NSUInteger)_currentIndex : 0;
    }
}

- (NSInteger)nextIndexAutomatically:(BOOL)automatic {
    if (_currentIndex < 0 || !_count) return -1;
    if (automatic && _repeatMode == LMRepeatOne) return _currentIndex;
    if (_position + 1 < _count) _position++;
    else if (_repeatMode == LMRepeatAll) _position = 0;
    else return -1;
    _currentIndex = [[_order objectAtIndex:_position] integerValue]; return _currentIndex;
}

- (NSInteger)previousIndex {
    if (_currentIndex < 0 || !_count) return -1;
    if (_position) _position--;
    else if (_repeatMode == LMRepeatAll) _position = _count - 1;
    else return -1;
    _currentIndex = [[_order objectAtIndex:_position] integerValue]; return _currentIndex;
}

- (NSInteger)previousIndexForElapsedTime:(NSTimeInterval)elapsed {
    if (_currentIndex < 0 || !_count) return -1;
    if (isfinite(elapsed) && elapsed > 3.0) return _currentIndex;
    NSInteger previous = [self previousIndex];
    return previous >= 0 ? previous : _currentIndex;
}

- (void)dealloc { [_order release]; [super dealloc]; }
@end
