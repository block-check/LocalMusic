#import "LMAudioCoordinator.h"
#import <objc/runtime.h>
#include <string.h>

@implementation LMAudioCoordinator
+ (LMAudioCoordinator *)sharedCoordinator {
    static LMAudioCoordinator *coordinator = nil;
    @synchronized(self) { if (!coordinator) coordinator = [[self alloc] init]; }
    return coordinator;
}
- (id)init {
    if ((self = [super init])) {
        NSNotificationCenter *notifications = [NSNotificationCenter defaultCenter];
        [notifications addObserver:self selector:@selector(willPlay:) name:@"LMLocalWillPlay" object:nil];
        [notifications addObserver:self selector:@selector(willPlay:) name:@"LMOnlineWillPlay" object:nil];
    }
    return self;
}
- (void)willPlay:(NSNotification *)notification { [self activateOwner:[notification object]]; }
- (void)activateOwner:(id)owner {
    /* A notification without a playable instance must not steal routing from
     * the current player. In particular, reject class objects and NSNull. */
    if (!owner || class_isMetaClass(object_getClass(owner)) || ![owner respondsToSelector:@selector(handleRemoteSubtype:)]) return;
    NSMethodSignature *signature = [owner methodSignatureForSelector:@selector(handleRemoteSubtype:)];
    if (!signature || [signature numberOfArguments] != 3 ||
        strcmp([signature methodReturnType], @encode(void)) ||
        strcmp([signature getArgumentTypeAtIndex:2], @encode(NSInteger))) return;
    @synchronized(self) {
        if (_owner == owner) return;
        id previous = _owner;
        _owner = [owner retain];
        [previous release];
    }
}
- (void)deactivateOwner:(id)owner {
    @synchronized(self) {
        if (_owner != owner) return;
        id previous = _owner; _owner = nil; [previous release];
    }
}
- (void)handleRemoteSubtype:(NSInteger)subtype {
    id<LMAudioRemoteOwner> target;
    @synchronized(self) { target = [_owner retain]; }
    /* Owners may re-enter activation/deactivation from the handler. Preserve
     * their lifetime for the call without holding the coordinator lock. */
    @try { [target handleRemoteSubtype:subtype]; }
    @finally { [target release]; }
}
- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [_owner release];
    [super dealloc];
}
@end
