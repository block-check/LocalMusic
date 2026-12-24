#import "LMLikedTracks.h"
#import "LMPlaybackQueue.h"

static BOOL LMLikedAllowed(NSArray *tracks, NSInteger index, NSSet *allowed) {
    if(index<0 || (NSUInteger)index>=tracks.count)return NO;
    NSString *identifier=[LMPlaybackQueue canonicalTrackID:[tracks objectAtIndex:(NSUInteger)index]];
    return identifier && [allowed containsObject:identifier];
}
static BOOL LMLikedAllAllowed(NSArray *tracks, NSSet *allowed) {
    if(!allowed)return YES;
    for(id track in tracks){NSString *identifier=[LMPlaybackQueue canonicalTrackID:track];if(!identifier || ![allowed containsObject:identifier])return NO;}
    return YES;
}
static NSInteger LMLikedNext(LMPlaybackQueue *queue, NSArray *tracks, NSSet *allowed, BOOL automatic, BOOL commit) {
    if(LMLikedAllAllowed(tracks,allowed))return commit?[queue nextIndexAutomatically:automatic]:[queue peekNextIndexAutomatically:automatic];
    if(!tracks.count || !allowed.count)return -1;
    LMPlaybackQueue *probe=[[queue copy]autorelease];
    if(!probe)return -1;
    NSInteger index=[probe nextIndexAutomatically:automatic];
    for(NSUInteger visited=0;visited<tracks.count && index>=0;visited++) {
        if(LMLikedAllowed(tracks,index,allowed)){if(commit)[queue selectIndex:index];return index;}
        /* A removed current track must not repeat forever under Repeat One. */
        index=[probe nextIndexAutomatically:NO];
    }
    return -1;
}
@implementation LMLikedTracks
+ (NSArray *)trackIDsFromReferences:(id)references {
    if(![references isKindOfClass:[NSArray class]])return nil;
    NSMutableArray *ids=[NSMutableArray array];NSMutableSet *seen=[NSMutableSet set];
    for(id ref in references){NSString *identifier=[LMPlaybackQueue canonicalTrackID:ref];if(identifier && ![seen containsObject:identifier]){[ids addObject:identifier];[seen addObject:identifier];}}
    return [[ids copy]autorelease];
}
+ (NSArray *)tracks:(NSArray *)tracks matchingIDs:(NSArray *)identifiers {
    NSSet *allowed=[NSSet setWithArray:identifiers?:[NSArray array]];NSMutableSet *seen=[NSMutableSet set];NSMutableArray *result=[NSMutableArray array];
    for(id track in tracks){NSString *identifier=[LMPlaybackQueue canonicalTrackID:track];if(identifier && [allowed containsObject:identifier] && ![seen containsObject:identifier]){[result addObject:track];[seen addObject:identifier];}}
    return [[result copy]autorelease];
}
+ (NSSet *)queueMembershipForOrigin:(NSString *)origin knownIDs:(NSSet *)identifiers {
    /* nil is unrestricted traversal, reserved for ordinary queues. A restored
     * Liked queue must wait for current server membership before advancing. */
    return [origin isEqualToString:@"Liked Tracks"] ? (identifiers ?: [NSSet set]) : nil;
}
+ (NSInteger)nextIndexInQueue:(LMPlaybackQueue *)queue tracks:(NSArray *)tracks allowedIDs:(NSSet *)allowed automatically:(BOOL)automatic {return LMLikedNext(queue,tracks,allowed,automatic,YES);}
+ (NSInteger)peekNextIndexInQueue:(LMPlaybackQueue *)queue tracks:(NSArray *)tracks allowedIDs:(NSSet *)allowed automatically:(BOOL)automatic {return LMLikedNext(queue,tracks,allowed,automatic,NO);}
+ (NSInteger)previousIndexInQueue:(LMPlaybackQueue *)queue tracks:(NSArray *)tracks allowedIDs:(NSSet *)allowed elapsed:(NSTimeInterval)elapsed {
    if(LMLikedAllAllowed(tracks,allowed))return [queue previousIndexForElapsedTime:elapsed];
    if(!tracks.count)return -1;
    LMPlaybackQueue *probe=[[queue copy]autorelease];if(!probe)return -1;
    NSInteger index=[probe previousIndexForElapsedTime:elapsed];
    /* Restarting the already current track is not navigation through stale
     * membership. Preserve the existing >3s/first-track Previous contract. */
    if(index==queue.currentIndex)return index;
    if(!allowed.count)return -1;
    for(NSUInteger visited=0;visited<tracks.count && index>=0;visited++){
        if(LMLikedAllowed(tracks,index,allowed)){[queue selectIndex:index];return index;}
        index=[probe previousIndex];
    }
    return -1;
}
@end
