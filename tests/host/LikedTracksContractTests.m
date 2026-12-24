#import <Foundation/Foundation.h>
#import "LMLikedTracks.h"
#import "LMPlaybackQueue.h"
#import "LMPlaybackSession.h"
#import "LMCredentials.h"
#include <stdio.h>

@implementation LMCredentials
+ (NSString *)token { return @"liked-state-fixture-only"; }
+ (BOOL)setToken:(NSString *)token error:(NSError **)error { (void)token;(void)error;return YES; }
+ (void)deleteToken {}
@end
static unsigned checks,failures;
#define CHECK(x,description) do {checks++;if(!(x)){failures++;fprintf(stderr,"FAIL: %s\n",description);}}while(0)
static NSDictionary *Track(NSString *identifier){return [NSDictionary dictionaryWithObjectsAndKeys:identifier,@"id",identifier,@"title",nil];}
static NSArray *Tracks(void){return [NSArray arrayWithObjects:Track(@"1"),Track(@"2"),Track(@"3"),Track(@"4"),nil];}
static LMPlaybackQueue *Queue(NSArray *tracks,NSInteger index){return [[[LMPlaybackQueue alloc]initWithTracks:tracks startIndex:index]autorelease];}
static void Membership(void){
    NSArray *refs=[NSArray arrayWithObjects:Track(@"001:9"),Track(@"2"),Track(@"1"),Track(@"3"),nil];
    NSArray *ids=[LMLikedTracks trackIDsFromReferences:refs];
    NSArray *expected=[NSArray arrayWithObjects:@"1",@"2",@"3",nil];
    CHECK([ids isEqual:expected],"server refs canonicalize album suffix and deduplicate ordered IDs");
    CHECK(![LMLikedTracks trackIDsFromReferences:[NSNull null]],"malformed refs do not masquerade as an authoritative empty library");
    CHECK([[LMLikedTracks trackIDsFromReferences:[NSArray array]]count]==0,"empty authoritative likes remain empty");
    NSArray *visible=[LMLikedTracks tracks:Tracks() matchingIDs:[NSArray arrayWithObjects:@"1",@"3",nil]];
    CHECK(visible.count==2 && ![[LMLikedTracks trackIDsFromReferences:visible]containsObject:@"2"],"unlike removes row rather than only changing the Player button");
    NSArray *late=[LMLikedTracks tracks:[visible arrayByAddingObjectsFromArray:Tracks()] matchingIDs:[NSArray arrayWithObjects:@"1",@"3",nil]];
    CHECK(late.count==2,"late hydrated rows cannot reintroduce removed IDs or duplicates");
}
static void Relaunch(void){
    NSString *directory=[NSTemporaryDirectory()stringByAppendingPathComponent:[[NSProcessInfo processInfo]globallyUniqueString]];
    NSArray *old=Tracks();LMPlaybackQueue *history=Queue(old,1);
    CHECK([LMPlaybackSession saveTracks:old queue:history time:21 origin:@"Liked Tracks" wave:NO directory:directory error:NULL],"old liked playback history can be persisted independently");
    NSDictionary *snapshot=[LMPlaybackSession loadFromDirectory:directory error:NULL];
    CHECK([[snapshot objectForKey:@"tracks"]count]==4,"restored Player history still contains the historical current track");
    NSArray *freshIDs=[LMLikedTracks trackIDsFromReferences:[NSArray arrayWithObjects:Track(@"1"),Track(@"3"),Track(@"4"),nil]];
    NSArray *fresh=[LMLikedTracks tracks:[snapshot objectForKey:@"tracks"] matchingIDs:freshIDs];
    CHECK(fresh.count==3 && ![[LMLikedTracks trackIDsFromReferences:fresh]containsObject:@"2"],"relaunch fresh membership excludes a previously unliked historical track");
    LMPlaybackQueue *newQueue=Queue(fresh,0);
    CHECK([[LMPlaybackQueue canonicalTrackID:[fresh objectAtIndex:(NSUInteger)newQueue.currentIndex]]isEqual:@"1"],"starting fresh likes begins at the fresh first row");
    CHECK([LMLikedTracks nextIndexInQueue:newQueue tracks:fresh allowedIDs:[NSSet setWithArray:freshIDs] automatically:NO]==1,"new liked queue advances through refreshed membership");
    CHECK([[LMPlaybackQueue canonicalTrackID:[fresh objectAtIndex:1]]isEqual:@"3"],"removed historical second track is absent from the new playback queue");
    CHECK(history.currentIndex==1,"fresh liked fetch does not reposition the old current playback cursor");
    [[NSFileManager defaultManager]removeItemAtPath:directory error:NULL];
}
static void Traversal(void){
    NSArray *tracks=Tracks();NSSet *allowed=[NSSet setWithObjects:@"1",@"3",nil];LMPlaybackQueue *queue=Queue(tracks,1);
    NSDictionary *before=[queue sessionState];
    CHECK([LMLikedTracks peekNextIndexInQueue:queue tracks:tracks allowedIDs:allowed automatically:YES]==2,"prefetch lookahead skips removed current/history entries");
    CHECK([[queue sessionState]isEqual:before],"prefetch never changes the active queue cursor or options");
    queue.repeatMode=LMRepeatOne;
    CHECK([LMLikedTracks nextIndexInQueue:queue tracks:tracks allowedIDs:allowed automatically:YES]==2,"automatic RepeatOne cannot repeat the unliked current track");
    CHECK(queue.repeatMode==LMRepeatOne,"skipping an unlike preserves the repeat setting");
    CHECK([LMLikedTracks nextIndexInQueue:queue tracks:tracks allowedIDs:allowed automatically:YES]==2,"liked current still honors RepeatOne");
    CHECK([LMLikedTracks previousIndexInQueue:queue tracks:tracks allowedIDs:allowed elapsed:1]==0,"Previous skips removed historical rows");
    CHECK([LMLikedTracks previousIndexInQueue:queue tracks:tracks allowedIDs:allowed elapsed:10]==0,"Previous restarts an eligible current track after three seconds");
    [queue selectIndex:1];before=[queue sessionState];
    CHECK([LMLikedTracks nextIndexInQueue:queue tracks:tracks allowedIDs:[NSSet set] automatically:YES]==-1,"all unliked queue terminates instead of looping");
    CHECK([[queue sessionState]isEqual:before],"no eligible next leaves current selection untouched");
    CHECK([LMLikedTracks previousIndexInQueue:queue tracks:tracks allowedIDs:[NSSet set] elapsed:10]==1,"Previous restarts current after three seconds even when it was unliked");
    CHECK([LMLikedTracks previousIndexInQueue:queue tracks:tracks allowedIDs:[NSSet set] elapsed:1]==-1,"actual navigation through all unliked previous entries terminates");
    [queue selectIndex:0];queue.repeatMode=LMRepeatOff;
    CHECK([LMLikedTracks nextIndexInQueue:queue tracks:tracks allowedIDs:nil automatically:NO]==1,"ordinary album/Wave traversal is not filtered by likes");
    NSSet *unknown=[LMLikedTracks queueMembershipForOrigin:@"Liked Tracks" knownIDs:nil];
    CHECK(unknown && !unknown.count,"unknown restored liked membership is not unrestricted traversal");
    CHECK([LMLikedTracks nextIndexInQueue:queue tracks:tracks allowedIDs:unknown automatically:NO]==-1,"restored liked Next waits for authoritative membership");
    CHECK([LMLikedTracks peekNextIndexInQueue:queue tracks:tracks allowedIDs:unknown automatically:YES]==-1,"unknown liked membership never prefetches historical rows");
    CHECK(![LMLikedTracks queueMembershipForOrigin:@"My Wave" knownIDs:allowed],"ordinary My Wave ignores liked membership");
}
static void LargeQueue(void){
    NSMutableArray *tracks=[NSMutableArray array];for(NSUInteger i=1;i<=2000;i++)[tracks addObject:Track([NSString stringWithFormat:@"%lu",(unsigned long)i])];
    LMPlaybackQueue *queue=Queue(tracks,0);queue.repeatMode=LMRepeatAll;
    NSSet *allowed=[NSSet setWithObjects:@"1",@"2000",nil];
    CHECK([LMLikedTracks peekNextIndexInQueue:queue tracks:tracks allowedIDs:allowed automatically:YES]==1999,"filtered peek supports paged liked queues larger than session persistence limit");
    CHECK(queue.currentIndex==0,"large filtered peek leaves original current untouched");
    CHECK([LMLikedTracks nextIndexInQueue:queue tracks:tracks allowedIDs:allowed automatically:YES]==1999,"large filtered next reaches final eligible track");
    CHECK([LMLikedTracks nextIndexInQueue:queue tracks:tracks allowedIDs:allowed automatically:YES]==0,"large filtered RepeatAll wraps to next eligible track");
    [queue selectIndex:0];queue.repeatMode=LMRepeatOff;CHECK([LMLikedTracks previousIndexInQueue:queue tracks:tracks allowedIDs:[NSSet set] elapsed:1]==0,"first-track Previous restarts current when there is no eligible prior entry");
}
static void Shuffle(void){
    NSArray *tracks=Tracks();LMPlaybackQueue *queue=Queue(tracks,0);queue.shuffled=YES;queue.repeatMode=LMRepeatAll;
    NSArray *order=[[queue sessionState]objectForKey:@"order"];NSSet *allowed=[NSSet setWithObjects:@"1",@"3",nil];
    for(NSUInteger i=0;i<80;i++){
        NSDictionary *before=[queue sessionState];NSInteger peek=[LMLikedTracks peekNextIndexInQueue:queue tracks:tracks allowedIDs:allowed automatically:NO];
        CHECK([[queue sessionState]isEqual:before],"shuffled filtered peek is nonmutating across repeat wraps");
        NSInteger next=[LMLikedTracks nextIndexInQueue:queue tracks:tracks allowedIDs:allowed automatically:NO];
        CHECK(peek==next && next>=0,"shuffled filtered peek agrees with actual next across repeat wraps");
        CHECK([allowed containsObject:[LMPlaybackQueue canonicalTrackID:[tracks objectAtIndex:(NSUInteger)next]]],"shuffled repeated traversal never selects unliked ID");
        CHECK([[[queue sessionState]objectForKey:@"order"]isEqual:order],"filter commits cursor without inventing a new shuffle permutation");
        NSInteger prior=[[before objectForKey:@"index"]integerValue];
        CHECK([LMLikedTracks previousIndexInQueue:queue tracks:tracks allowedIDs:allowed elapsed:1]==prior,"shuffled Previous retraces eligible history after a filtered Next");
        [queue selectIndex:next];
    }
}
int main(void){NSAutoreleasePool *pool=[NSAutoreleasePool new];Membership();Relaunch();Traversal();LargeQueue();Shuffle();printf("Liked tracks contracts: %u checks, %u failures\n",checks,failures);[pool drain];return failures?1:0;}
