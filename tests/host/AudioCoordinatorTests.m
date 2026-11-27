#import <Foundation/Foundation.h>
#import "LMAudioCoordinator.h"
#include <stdio.h>

static int checks, failures, classCalls;
#define CHECK(condition, message) do { ++checks; if (!(condition)) { ++failures; fprintf(stderr, "FAIL: %s\n", message); } } while (0)

@interface LMRemoteOwner : NSObject <LMAudioRemoteOwner> {
@public
    NSInteger lastSubtype;
    NSUInteger calls;
    int *deallocations;
    LMAudioCoordinator *coordinator; /* deliberately non-owning */
    BOOL deactivateWhileHandling;
    BOOL completedHandler;
}
+ (void)handleRemoteSubtype:(NSInteger)subtype;
@end
@interface LMWrongSignatureOwner : NSObject
- (void)handleRemoteSubtype:(id)subtype;
@end
@implementation LMWrongSignatureOwner
- (void)handleRemoteSubtype:(id)subtype { (void)subtype; }
@end
@implementation LMRemoteOwner
+ (void)handleRemoteSubtype:(NSInteger)subtype { (void)subtype; ++classCalls; }
- (void)handleRemoteSubtype:(NSInteger)subtype {
    ++calls; lastSubtype = subtype;
    if (deactivateWhileHandling) [coordinator deactivateOwner:self];
    completedHandler = YES;
}
- (void)dealloc { if (deallocations) ++*deallocations; [super dealloc]; }
@end

static void DirectRouting(void) {
    LMAudioCoordinator *audio = [[LMAudioCoordinator alloc] init];
    [audio handleRemoteSubtype:101];
    [audio activateOwner:nil]; [audio deactivateOwner:nil];
    LMRemoteOwner *local = [[LMRemoteOwner alloc] init], *online = [[LMRemoteOwner alloc] init];
    [audio activateOwner:local]; [audio handleRemoteSubtype:101];
    CHECK(local->calls == 1 && local->lastSubtype == 101 && online->calls == 0, "direct activation routes exact subtype only to active player");
    [audio activateOwner:local]; [audio handleRemoteSubtype:102];
    CHECK(local->calls == 2 && local->lastSubtype == 102, "re-activating same owner is idempotent");
    [audio deactivateOwner:online]; [audio handleRemoteSubtype:103];
    CHECK(local->calls == 3 && online->calls == 0, "inactive owner cannot deactivate active player");
    [audio activateOwner:online]; [audio handleRemoteSubtype:104];
    CHECK(local->calls == 3 && online->calls == 1 && online->lastSubtype == 104, "last explicit activation wins");
    [audio deactivateOwner:online]; [audio handleRemoteSubtype:105];
    CHECK(online->calls == 1 && local->calls == 3, "deactivation stops routing without reverting to old owner");
    [audio release]; [local release]; [online release];
}

static void Notifications(void) {
    LMAudioCoordinator *audio = [[LMAudioCoordinator alloc] init];
    LMRemoteOwner *local = [[LMRemoteOwner alloc] init], *online = [[LMRemoteOwner alloc] init];
    NSNotificationCenter *notifications = [NSNotificationCenter defaultCenter];
    [notifications postNotificationName:@"LMLocalWillPlay" object:local];
    [audio handleRemoteSubtype:1];
    CHECK(local->calls == 1 && online->calls == 0, "local play notification activates its object owner");
    [notifications postNotificationName:@"UnrelatedWillPlay" object:online];
    [audio handleRemoteSubtype:2];
    CHECK(local->calls == 2 && online->calls == 0, "unrelated notifications do not change routing");
    [notifications postNotificationName:@"LMOnlineWillPlay" object:online];
    [audio handleRemoteSubtype:3];
    CHECK(local->calls == 2 && online->calls == 1, "online notification replaces local routing");
    [notifications postNotificationName:@"LMLocalWillPlay" object:local];
    [audio handleRemoteSubtype:4];
    CHECK(local->calls == 3 && online->calls == 1, "local can reclaim routing after online");
    [notifications postNotificationName:@"LMOnlineWillPlay" object:nil];
    [notifications postNotificationName:@"LMOnlineWillPlay" object:[NSNull null]];
    [audio handleRemoteSubtype:-20];
    CHECK(local->calls == 4 && local->lastSubtype == -20 && online->calls == 1, "invalid notification objects cannot steal routing or alter subtype");
    [audio release]; [local release]; [online release];
}

static void InvalidOwners(void) {
    LMAudioCoordinator *audio = [[LMAudioCoordinator alloc] init];
    LMRemoteOwner *valid = [[LMRemoteOwner alloc] init];
    [audio activateOwner:valid];
    NSArray *invalid = [NSArray arrayWithObjects:[NSNull null], @"text", [NSNumber numberWithInt:1], [NSObject class], [LMRemoteOwner class], [[[LMWrongSignatureOwner alloc] init] autorelease], nil];
    for (id owner in invalid) {
        NSUInteger before = valid->calls;
        [audio activateOwner:owner]; [audio handleRemoteSubtype:7];
        CHECK(valid->calls == before + 1, "non-player objects and class objects are ignored");
    }
    CHECK(classCalls == 0, "class object with matching class selector never receives remote event");
    [audio release]; [valid release];
}

static void LifetimesAndReentry(void) {
    int oldFreed = 0, newFreed = 0;
    LMAudioCoordinator *audio = [[LMAudioCoordinator alloc] init];
    LMRemoteOwner *old = [[LMRemoteOwner alloc] init]; old->deallocations = &oldFreed;
    [audio activateOwner:old]; [old release];
    CHECK(oldFreed == 0, "active owner retained after caller releases it");
    [audio handleRemoteSubtype:8];
    CHECK(oldFreed == 0, "remote handling preserves retained owner lifetime");
    LMRemoteOwner *new = [[LMRemoteOwner alloc] init]; new->deallocations = &newFreed;
    [audio activateOwner:new]; [new release];
    CHECK(oldFreed == 1 && newFreed == 0, "replacement releases previous owner and retains new owner");
    [audio release];
    CHECK(newFreed == 1, "coordinator destruction releases active owner");

    int reentrantFreed = 0;
    audio = [[LMAudioCoordinator alloc] init];
    LMRemoteOwner *reentrant = [[LMRemoteOwner alloc] init];
    reentrant->deallocations = &reentrantFreed; reentrant->coordinator = audio; reentrant->deactivateWhileHandling = YES;
    [audio activateOwner:reentrant]; [reentrant release];
    [audio handleRemoteSubtype:9];
    CHECK(reentrantFreed == 1, "owner may deactivate itself and safely finish handler before release");
    [audio handleRemoteSubtype:10];
    CHECK(reentrantFreed == 1, "reentrant deactivation leaves no stale routing target");
    [audio release];

    int orphanFreed = 0;
    audio = [[LMAudioCoordinator alloc] init]; [audio release];
    LMRemoteOwner *orphan = [[LMRemoteOwner alloc] init]; orphan->deallocations = &orphanFreed;
    NSAutoreleasePool *notificationPool = [[NSAutoreleasePool alloc] init];
    [[NSNotificationCenter defaultCenter] postNotificationName:@"LMLocalWillPlay" object:orphan];
    [notificationPool drain];
    [orphan release];
    CHECK(orphanFreed == 1, "deallocated coordinator removes notification observers");
}

int main(void) {
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    DirectRouting(); Notifications(); InvalidOwners(); LifetimesAndReentry();
    printf("Audio coordinator checks: %d, failures: %d\n", checks, failures);
    [pool drain]; return failures ? 1 : 0;
}
