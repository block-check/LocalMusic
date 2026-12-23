#import <Foundation/Foundation.h>
#import "LMPlaybackQueue.h"
#include <stdio.h>
#include <math.h>

static int checks, failures;
#define CHECK(condition, message) do { ++checks; if (!(condition)) { ++failures; fprintf(stderr, "FAIL: %s\n", message); } } while (0)

static NSArray *Tracks(NSUInteger count) {
    NSMutableArray *tracks = [NSMutableArray array];
    for (NSUInteger i = 0; i < count; i++) [tracks addObject:[NSNumber numberWithUnsignedInteger:i]];
    return tracks;
}
static LMPlaybackQueue *Queue(NSUInteger count, NSInteger start) { return [[[LMPlaybackQueue alloc] initWithTracks:Tracks(count) startIndex:start] autorelease]; }

static void Linear(void) {
    LMPlaybackQueue *queue = Queue(4, 1);
    CHECK(queue.currentIndex == 1 && !queue.shuffled && queue.repeatMode == LMRepeatOff, "initial index and defaults");
    CHECK([queue nextIndexAutomatically:YES] == 2, "automatic next in original order");
    CHECK([queue previousIndex] == 1, "previous reverses last next");
    CHECK([queue selectIndex:3] && queue.currentIndex == 3, "select original index");
    CHECK([queue nextIndexAutomatically:NO] == -1 && queue.currentIndex == 3, "manual end leaves selected index");
    CHECK([queue nextIndexAutomatically:YES] == -1 && queue.currentIndex == 3, "automatic end leaves selected index");
    CHECK(![queue selectIndex:-1] && ![queue selectIndex:4] && queue.currentIndex == 3, "invalid selection cannot mutate state");
    CHECK([queue selectIndex:0] && [queue previousIndex] == -1 && queue.currentIndex == 0, "previous at beginning does not mutate off queue");
    CHECK(Queue(3, -1).currentIndex == 0 && Queue(3, 3).currentIndex == 0, "invalid initial selection defaults to first track");
}
static void Repeats(void) {
    LMPlaybackQueue *queue = Queue(3, 1);
    queue.repeatMode = LMRepeatOne;
    for (int i = 0; i < 20; i++) CHECK([queue nextIndexAutomatically:YES] == 1 && queue.currentIndex == 1, "repeat-one automatic retains current track");
    CHECK([queue nextIndexAutomatically:NO] == 2, "manual next ignores repeat-one");
    CHECK([queue nextIndexAutomatically:NO] == -1 && queue.currentIndex == 2, "manual next does not wrap repeat-one");
    CHECK([queue previousIndex] == 1, "manual previous ignores repeat-one");
    queue.repeatMode = LMRepeatAll;
    CHECK([queue selectIndex:2] && [queue nextIndexAutomatically:YES] == 0, "repeat-all automatic wraps last to first");
    CHECK([queue previousIndex] == 2, "repeat-all previous wraps first to last");
    CHECK([queue nextIndexAutomatically:NO] == 0, "repeat-all manual wraps");
    queue.repeatMode = (LMRepeatMode)999;
    CHECK(queue.repeatMode == LMRepeatOff, "invalid repeat mode resets safely");
}
static void EmptyAndSingleton(void) {
    LMPlaybackQueue *empty = Queue(0, 0);
    CHECK(empty.currentIndex == -1 && ![empty selectIndex:0], "empty queue has no selected track");
    for (int mode = LMRepeatOff; mode <= LMRepeatAll; mode++) {
        empty.repeatMode = (LMRepeatMode)mode; empty.shuffled = YES;
        CHECK([empty nextIndexAutomatically:YES] == -1 && [empty previousIndex] == -1, "empty queue remains empty in every mode");
        empty.shuffled = NO;
    }
    LMPlaybackQueue *invalid = [[[LMPlaybackQueue alloc] initWithTracks:(id)[NSNull null] startIndex:0] autorelease];
    CHECK(invalid.currentIndex == -1 && [invalid nextIndexAutomatically:NO] == -1, "malformed tracks act as empty queue");
    LMPlaybackQueue *one = Queue(1, 0); one.shuffled = YES;
    CHECK([one nextIndexAutomatically:YES] == -1 && [one previousIndex] == -1 && one.currentIndex == 0, "single track off mode stops safely");
    one.repeatMode = LMRepeatOne;
    CHECK([one nextIndexAutomatically:YES] == 0 && [one nextIndexAutomatically:NO] == -1, "single-track repeat-one automatic only");
    one.repeatMode = LMRepeatAll;
    CHECK([one nextIndexAutomatically:YES] == 0 && [one previousIndex] == 0, "single-track repeat-all wraps to itself");
}
static void Shuffle(void) {
    LMPlaybackQueue *queue = Queue(23, 11);
    queue.shuffled = YES;
    CHECK(queue.currentIndex == 11 && [queue previousIndex] == -1, "enabling shuffle pins selected original index first");
    NSMutableArray *permutation = [NSMutableArray arrayWithObject:[NSNumber numberWithInteger:queue.currentIndex]];
    NSMutableSet *seen = [NSMutableSet setWithArray:permutation];
    for (NSUInteger i = 1; i < 23; i++) {
        NSInteger next = [queue nextIndexAutomatically:YES];
        CHECK(next >= 0 && next < 23 && ![seen containsObject:[NSNumber numberWithInteger:next]], "shuffle visits each original index exactly once");
        [seen addObject:[NSNumber numberWithInteger:next]]; [permutation addObject:[NSNumber numberWithInteger:next]];
    }
    CHECK(seen.count == 23 && [queue nextIndexAutomatically:YES] == -1, "off shuffle ends after complete permutation");
    for (NSInteger i = 21; i >= 0; i--) CHECK([queue previousIndex] == [[permutation objectAtIndex:(NSUInteger)i] integerValue], "previous retraces actual shuffled order");
    CHECK([queue previousIndex] == -1 && queue.currentIndex == 11, "off shuffled previous stops at beginning");
    queue.repeatMode = LMRepeatAll;
    for (int cycle = 0; cycle < 100; cycle++) {
        [seen removeAllObjects];
        for (NSUInteger i = 0; i < 23; i++) {
            NSInteger current = queue.currentIndex;
            CHECK(current >= 0 && current < 23 && ![seen containsObject:[NSNumber numberWithInteger:current]], "repeat-all shuffled cycle has no duplicate or invalid original index");
            [seen addObject:[NSNumber numberWithInteger:current]];
            CHECK([queue nextIndexAutomatically:YES] >= 0, "repeat-all shuffled traversal always advances");
        }
        CHECK(seen.count == 23 && queue.currentIndex == 11, "each repeat-all cycle covers the complete permutation");
    }
    NSInteger firstNext = [queue nextIndexAutomatically:NO];
    CHECK([queue previousIndex] == 11, "shuffle next and previous are inverses");
    queue.shuffled = YES;
    CHECK([queue nextIndexAutomatically:NO] == firstNext, "setting shuffle to existing value is idempotent");
    queue.repeatMode = LMRepeatOne;
    CHECK([queue nextIndexAutomatically:YES] == firstNext && queue.currentIndex == firstNext, "repeat-one does not advance shuffled position");
    queue.shuffled = NO;
    CHECK(queue.currentIndex == firstNext, "disabling shuffle preserves current original index");
    queue.repeatMode = LMRepeatOff;
    CHECK([queue nextIndexAutomatically:NO] == (firstNext == 22 ? -1 : firstNext + 1), "disabling shuffle restores original traversal order");
    CHECK([queue selectIndex:7], "explicit selection works after shuffle off");
    queue.shuffled = YES;
    CHECK(queue.currentIndex == 7 && [queue previousIndex] == -1, "re-enabling shuffle begins at new selected track");
    CHECK([queue selectIndex:12] && queue.currentIndex == 12, "explicit shuffled selection uses original index");
}
static void PreviousRestartsCurrentTrack(void) {
    LMPlaybackQueue *queue = Queue(3, 1);
    CHECK([queue previousIndexForElapsedTime:4.0] == 1 && queue.currentIndex == 1, "previous after threshold restarts without changing queue position");
    CHECK([queue nextIndexAutomatically:NO] == 2, "restart leaves subsequent next in original order");
    CHECK([queue previousIndexForElapsedTime:3.0] == 1, "at the threshold previous still selects previous track");
    CHECK([queue previousIndexForElapsedTime:0.0] == 0, "previous near start traverses queue");
    CHECK([queue previousIndexForElapsedTime:1.0] == 0, "first track without repeat restarts");
    [queue selectIndex:1];
    CHECK([queue previousIndexForElapsedTime:NAN] == 0, "unknown elapsed time does not imply a played track");
    [queue selectIndex:1];
    CHECK([queue previousIndexForElapsedTime:INFINITY] == 0, "indefinite elapsed time does not imply a played track");
    CHECK([Queue(0, 0) previousIndexForElapsedTime:10] == -1, "empty queue has no restart target");
    CHECK([Queue(1, 0) previousIndexForElapsedTime:0] == 0, "singleton restarts at its beginning");
    queue = Queue(7, 3); queue.shuffled = YES;
    CHECK([queue previousIndexForElapsedTime:9] == 3, "restart preserves selected shuffled track");
    NSInteger next = [queue nextIndexAutomatically:NO];
    CHECK(next != 3 && [queue previousIndexForElapsedTime:9] == next, "restart preserves shuffled cursor");
    CHECK([queue previousIndexForElapsedTime:0] == 3, "early previous follows actual shuffled history");
}
static NSArray *TrackIDs(NSInteger first,NSInteger count) {
    NSMutableArray *tracks=[NSMutableArray array];for(NSInteger i=first;i<first+count;i++)[tracks addObject:[NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithInteger:i],@"id",@"Fixture",@"title",nil]];return tracks;
}
static void WaveAppend(void) {
    NSMutableArray *history=[NSMutableArray arrayWithArray:TrackIDs(1,5)];LMPlaybackQueue *queue=[[[LMPlaybackQueue alloc] initWithTracks:history startIndex:0] autorelease];
    for(NSInteger batch=1;batch<=2;batch++) {
        while(!queue.isAtEnd)CHECK([queue nextIndexAutomatically:NO]>=0,"advance through initial or appended Wave batch");
        NSInteger old=queue.currentIndex;NSDictionary *before=queue.sessionState;
        NSArray *fresh=[LMPlaybackQueue tracksFromBatch:TrackIDs(batch*5+1,5) excludingTracks:history];
        CHECK(fresh.count==5 && [queue appendTracks:fresh],"append second/third five-track Wave batch");[history addObjectsFromArray:fresh];
        CHECK(queue.currentIndex==old && !queue.isAtEnd && [[[queue.sessionState objectForKey:@"order"] subarrayWithRange:NSMakeRange(0,(NSUInteger)(batch*5))] isEqual:[before objectForKey:@"order"]],"append preserves old cursor and complete old traversal history");
        CHECK([queue nextIndexAutomatically:NO]==batch*5,"advance exactly once into fresh tail");
    }
    CHECK(history.count==15,"three Wave batches retain fifteen metadata records");
    while(!queue.isAtEnd)[queue nextIndexAutomatically:NO];
    for(NSInteger i=13;i>=0;i--)CHECK([queue previousIndex]==i,"previous crosses both five-track batch boundaries");
    NSDictionary *state=queue.sessionState;
    LMPlaybackQueue *restored=[[[LMPlaybackQueue alloc] initWithTracks:history sessionState:state] autorelease];
    CHECK([restored.sessionState isEqual:state] && [restored nextIndexAutomatically:NO]==1,"appended Wave traversal restores exact state and future next");
    state=queue.sessionState;CHECK(![queue appendTracks:[NSArray array]] && ![queue appendTracks:(id)[NSNull null]] && [queue.sessionState isEqual:state],"invalid/empty append cannot change queue");
    LMPlaybackQueue *empty=Queue(0,0);CHECK([empty appendTracks:Tracks(2)] && empty.currentIndex==0 && [empty nextIndexAutomatically:NO]==1,"append can initialize empty queue");
    NSArray *overlap=[NSArray arrayWithObjects:[NSDictionary dictionaryWithObject:@"00001:9" forKey:@"id"],[NSDictionary dictionaryWithObject:@16 forKey:@"id"],[NSDictionary dictionaryWithObject:@"16" forKey:@"id"],[NSDictionary dictionaryWithObject:@"0" forKey:@"id"],[NSDictionary dictionaryWithObject:@"bad" forKey:@"id"],[NSNull null],nil];
    NSArray *fresh=[LMPlaybackQueue tracksFromBatch:overlap excludingTracks:history];
    CHECK(fresh.count==1 && [[[fresh objectAtIndex:0] objectForKey:@"id"] isEqual:@16],"canonical overlap and within-batch duplicates are skipped without evicting history");
    CHECK([[LMPlaybackQueue canonicalTrackID:[NSDictionary dictionaryWithObject:@"001:2" forKey:@"id"]] isEqual:@"1"] && ![LMPlaybackQueue canonicalTrackID:[NSDictionary dictionaryWithObject:[NSNumber numberWithBool:YES] forKey:@"id"]],"queue IDs normalize positive strings/numbers/album suffix and reject booleans");
    CHECK([LMPlaybackQueue tracksFromBatch:(id)[NSNull null] excludingTracks:history].count==0,"malformed Wave batch is empty");
}
static void ShuffledAppend(void) {
    for(int cycle=0;cycle<100;cycle++) {
        LMPlaybackQueue *queue=Queue(5,2);queue.shuffled=YES;queue.repeatMode=LMRepeatOne;
        [queue nextIndexAutomatically:NO];NSDictionary *before=queue.sessionState;
        CHECK([queue appendTracks:Tracks(5)] && queue.currentIndex==[[before objectForKey:@"index"] integerValue] && queue.shuffled && queue.repeatMode==LMRepeatOne,"append preserves current shuffle repeat-one mode");
        NSArray *order=[queue.sessionState objectForKey:@"order"];
        CHECK([[order subarrayWithRange:NSMakeRange(0,5)] isEqual:[before objectForKey:@"order"]],"shuffle append never reshuffles old history or unplayed old tail");
        NSSet *newTail=[NSSet setWithArray:[order subarrayWithRange:NSMakeRange(5,5)]];
        CHECK(newTail.count==5 && [newTail containsObject:@5] && [newTail containsObject:@9],"only new indices shuffled into a complete fresh tail permutation");
        CHECK([queue nextIndexAutomatically:YES]==queue.currentIndex,"repeat one survives append automatic next");
        queue.repeatMode=LMRepeatOff;while(!queue.isAtEnd)[queue nextIndexAutomatically:NO];
        for(NSInteger i=8;i>=0;i--)CHECK([queue previousIndex]==[[order objectAtIndex:(NSUInteger)i] integerValue],"previous retraces exact preserved and appended shuffled order");
        queue.repeatMode=LMRepeatAll;NSDictionary *state=queue.sessionState;
        LMPlaybackQueue *restored=[[[LMPlaybackQueue alloc] initWithTracks:Tracks(10) sessionState:state] autorelease];
        CHECK([restored.sessionState isEqual:state],"session restores complete appended shuffle permutation and repeat mode");
        CHECK([restored previousIndex]==[[order lastObject] integerValue],"repeat all wraps across complete appended history");
        NSInteger selected=restored.currentIndex;restored.shuffled=NO;CHECK(restored.currentIndex==selected,"shuffle toggle retains selected original index after append");
    }
}
static void PrefetchLookahead(void) {
    CHECK([Queue(0,0) peekNextIndexAutomatically:YES]==-1,"empty queue has no prefetch target");
    for(NSInteger shuffle=0;shuffle<2;shuffle++)for(NSInteger repeat=0;repeat<3;repeat++) {
        LMPlaybackQueue *q=Queue(5,2);q.shuffled=shuffle;q.repeatMode=repeat;
        for(NSInteger step=0;step<8;step++) {
            NSDictionary *before=q.sessionState;
            NSInteger target=[q peekNextIndexAutomatically:YES];
            CHECK([q.sessionState isEqual:before] && [q peekNextIndexAutomatically:YES]==target,"repeated lookahead cannot advance or reshuffle history");
            CHECK([q nextIndexAutomatically:YES]==target,"prefetch target matches actual automatic next in every repeat/shuffle mode");
        }
        NSInteger manual=[q peekNextIndexAutomatically:NO];
        CHECK(manual==[q nextIndexAutomatically:NO],"manual lookahead also matches next when repeat-one is enabled");
    }
}
int main(void) {
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    Linear(); Repeats(); EmptyAndSingleton(); Shuffle(); PreviousRestartsCurrentTrack(); WaveAppend(); ShuffledAppend(); PrefetchLookahead();
    printf("Queue contract checks: %d, failures: %d\n", checks, failures);
    [pool drain]; return failures ? 1 : 0;
}
