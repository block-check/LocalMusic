#import <Foundation/Foundation.h>
#import "LMPlaybackSelection.h"
#include <math.h>

static unsigned checks, failures;
#define CHECK(value, message) do { ++checks; if (!(value)) { ++failures; fprintf(stderr,"FAIL: %s\n",message); } } while(0)
@interface SelectionObserver : NSObject <LMPlaybackSelectionObserver> {
@public NSMutableArray *events; id player; BOOL reenter;
}
@end
@implementation SelectionObserver
- (id)init { if((self=[super init])){events=[NSMutableArray new];player=[NSObject new];}return self; }
- (void)playbackSelectionChanged:(LMPlaybackSelection *)selection {
    NSDictionary *snapshot=[selection userInfoForPlayer:player];
    [events addObject:@{@"track":selection.track,@"info":snapshot}];
    if(reenter){reenter=NO;[selection selectTrack:@{@"id":@"2",@"title":@"B"} position:0 generation:selection.generation+1 flipRight:NO];}
}
- (void)dealloc {[events release];[player release];[super dealloc];}
@end

int main(void) {
    NSAutoreleasePool *pool=[NSAutoreleasePool new];
    LMPlaybackSelection *selection=[LMPlaybackSelection new];SelectionObserver *observer=[SelectionObserver new];selection.observer=observer;
    CHECK((selection.track==nil && [selection.state isEqual:@"paused"]),"empty presentation is paused without audio");
    CHECK(([selection selectTrack:@{@"id":@"1",@"title":@"A"} position:0 generation:1 flipRight:NO]),"select first track");
    CHECK((observer->events.count==1),"metadata is published synchronously before audio can complete");
    CHECK(([selection.state isEqual:@"preparing"] && [[selection.track objectForKey:@"title"] isEqual:@"A"]),"selected page exists while audio is pending");
    NSDictionary *first=[observer->events objectAtIndex:0];NSDictionary *info=[first objectForKey:@"info"];
    CHECK(([info objectForKey:@"player"]==observer->player && [[info objectForKey:@"position"] doubleValue]==0),"stable player and zero selected progress are published without an item");
    CHECK(([[info objectForKey:@"playbackState"] isEqual:@"preparing"]),"pending phase is explicit to the actual UI observer");
    CHECK(([selection selectTrack:@{@"id":@"2",@"title":@"B",@"coverUri":@"avatars.yandex.net/B/%%"} position:0 generation:2 flipRight:YES]),"switch immediately while A remains unresolved");
    CHECK((observer->events.count==2 && [[selection.track objectForKey:@"title"] isEqual:@"B"]),"B metadata is immediate independently of its cached-audio availability");
    CHECK((![selection transitionTo:@"ready" position:100 generation:1]),"late A audio completion is rejected");
    CHECK((![selection transitionTo:@"failed" position:10 generation:1] && observer->events.count==2),"late A failure cannot overwrite B or emit a presentation event");
    NSDictionary *b=selection.track;
    CHECK(([selection transitionTo:@"buffering" position:0 generation:2] && selection.track==b),"audio attachment changes phase without replacing metadata");
    CHECK(([selection transitionTo:@"ready" position:0 generation:2] && selection.track==b),"ready state preserves the selected page and loaded content identity");
    CHECK(([[[selection userInfoForPlayer:observer->player] objectForKey:@"artworkFlipRight"] boolValue]),"asynchronous readiness retains Previous direction");
    CHECK(([selection advanceTo:@"paused" position:12 generation:3]),"pause advances the cancellation generation");
    CHECK((![selection transitionTo:@"ready" position:13 generation:2] && [selection.state isEqual:@"paused"]),"an old ready callback cannot undo Pause");
    CHECK(([selection selectTrack:b position:12 generation:4 flipRight:NO]),"retry same selected track keeps its checkpoint");
    CHECK((selection.position==12 && [selection.state isEqual:@"preparing"]),"retry can show cached metadata while preserving seek checkpoint");
    CHECK(([selection transitionTo:@"failed" position:12 generation:4] && selection.track==b),"failed audio keeps selected metadata available");
    CHECK(([selection advanceTo:@"paused" position:12 generation:5]),"cancel pending selected audio leaves a paused page");
    CHECK((![selection selectTrack:@{@"id":@"1"} position:0 generation:4 flipRight:NO]),"stale selection cannot replace a newer user action");
    [selection reset];
    CHECK((selection.track==nil && selection.position==0),"account reset clears metadata and progress");
    CHECK(([selection selectTrack:@{@"id":@"3",@"title":@"Restored"} position:73 generation:10 flipRight:NO]),"restore the saved page");
    CHECK(([selection transitionTo:@"paused" position:73 generation:10] && selection.position==73),"restore stays paused without any audio item");
    CHECK(([selection selectTrack:@{@"id":@"4",@"title":@"New"} position:0 generation:11 flipRight:NO] && selection.position==0),"new selected track cannot inherit restored-track progress");
    CHECK((![selection transitionTo:@"ready" position:73 generation:10]),"late restored-audio callback cannot resume the wrong page");
    CHECK(([[selection userInfoForPlayer:nil] objectForKey:@"player"]==nil),"nil player snapshot remains valid during teardown");
    CHECK((![selection transitionTo:@"invalid-state" position:0 generation:11]),"unsupported states are not published");
    CHECK((![selection selectTrack:nil position:0 generation:12 flipRight:NO]),"missing track does not clear a valid selected page");
    CHECK(([selection transitionTo:@"paused" position:NAN generation:11] && selection.position==0),"invalid audio time cannot leak NaN into selected progress");
    observer->reenter=YES;
    CHECK(([selection selectTrack:@{@"id":@"1"} position:0 generation:12 flipRight:NO]),"observer may synchronously select another page");
    CHECK((selection.generation==13 && [[selection.track objectForKey:@"id"] isEqual:@"2"]),"latest selection wins during a reentrant notification");
    CHECK((![selection transitionTo:@"buffering" position:0 generation:12]),"reentrant supersession rejects prior audio installation phase");
    selection.observer=nil;[selection release];[observer release];
    printf("Playback selection contracts: %u checks, %u failures\n",checks,failures);
    [pool drain];return failures?1:0;
}
