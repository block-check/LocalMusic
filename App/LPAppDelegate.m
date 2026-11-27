#import "LPAppDelegate.h"
#import "LPLibraryController.h"
#import "LMOnlineController.h"
#import "LMAudioCoordinator.h"

@implementation LPAppDelegate
@synthesize window = _window;

- (BOOL)application:(UIApplication *)application didFinishLaunchingWithOptions:(NSDictionary *)options {
    [LMAudioCoordinator sharedCoordinator];
    [application beginReceivingRemoteControlEvents];
    self.window = [[[UIWindow alloc] initWithFrame:[[UIScreen mainScreen] bounds]] autorelease];
    LPLibraryController *library = [[[LPLibraryController alloc] initWithStyle:UITableViewStylePlain] autorelease];
    UINavigationController *navigation = [[[UINavigationController alloc] initWithRootViewController:library] autorelease];
    navigation.tabBarItem = [[[UITabBarItem alloc] initWithTitle:@"На устройстве" image:nil tag:0] autorelease];
    LMOnlineController *online = [[[LMOnlineController alloc] initWithStyle:UITableViewStylePlain] autorelease];
    UINavigationController *onlineNavigation = [[[UINavigationController alloc] initWithRootViewController:online] autorelease];
    onlineNavigation.tabBarItem = [[[UITabBarItem alloc] initWithTitle:@"Яндекс" image:nil tag:1] autorelease];
    UITabBarController *tabs = [[[UITabBarController alloc] init] autorelease];
    tabs.viewControllers = [NSArray arrayWithObjects:navigation, onlineNavigation, nil];
    self.window.rootViewController = tabs;
    [self.window makeKeyAndVisible];
    return YES;
}

- (void)dealloc {
    [_window release];
    [super dealloc];
}
@end
