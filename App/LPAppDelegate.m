#import "LPAppDelegate.h"
#if LM_ENABLE_LOCAL_LIBRARY
#import "LPLibraryController.h"
#endif
#import "LMOnlineController.h"
#import "LMAudioCoordinator.h"
#import "LMVisualAssets.h"
#import "LMDiagnosticReport.h"
#import "LMContentClient.h"
#import "LMTrackPrefetcher.h"

@interface LMNavigationController : UINavigationController
@end
@implementation LMNavigationController
- (BOOL)shouldAutorotate { return [self.topViewController shouldAutorotate]; }
- (NSUInteger)supportedInterfaceOrientations { return [self.topViewController supportedInterfaceOrientations]; }
@end

@implementation LPAppDelegate
@synthesize window = _window;

- (BOOL)application:(UIApplication *)application didFinishLaunchingWithOptions:(NSDictionary *)options {
    [LMDiagnosticReport install];
    [LMAudioCoordinator sharedCoordinator];
    [application beginReceivingRemoteControlEvents];
    self.window = [[[UIWindow alloc] initWithFrame:[[UIScreen mainScreen] bounds]] autorelease];
    LMOnlineController *online = [[[LMOnlineController alloc] initWithStyle:UITableViewStylePlain] autorelease];
    UINavigationController *onlineNavigation = [[[LMNavigationController alloc] initWithRootViewController:online] autorelease];
#if LM_ENABLE_LOCAL_LIBRARY
    LPLibraryController *library = [[[LPLibraryController alloc] initWithStyle:UITableViewStylePlain] autorelease];
    UINavigationController *navigation = [[[LMNavigationController alloc] initWithRootViewController:library] autorelease];
    navigation.tabBarItem = [[[UITabBarItem alloc] initWithTitle:@"On Device" image:[LMVisualAssets image:@"main_page_icon"] tag:0] autorelease];
    [navigation.tabBarItem setFinishedSelectedImage:[LMVisualAssets image:@"main_page_icon_active"] withFinishedUnselectedImage:[LMVisualAssets image:@"main_page_icon"]];
    onlineNavigation.tabBarItem = [[[UITabBarItem alloc] initWithTitle:@"Yandex" image:[LMVisualAssets image:@"find_icon"] tag:1] autorelease];
    [onlineNavigation.tabBarItem setFinishedSelectedImage:[LMVisualAssets image:@"find_icon_activ"] withFinishedUnselectedImage:[LMVisualAssets image:@"find_icon"]];
    UITabBarController *tabs = [[[UITabBarController alloc] init] autorelease];
    tabs.viewControllers = [NSArray arrayWithObjects:navigation, onlineNavigation, nil];
    self.window.rootViewController = tabs;
#else
    self.window.rootViewController = onlineNavigation;
#endif
    [self.window makeKeyAndVisible];
    return YES;
}

- (void)applicationDidReceiveMemoryWarning:(UIApplication *)application {
    (void)application;
    [[LMTrackPrefetcher sharedPrefetcher] cancel];
    [[LMContentClient sharedClient] purgePlayerCache];
}

- (void)dealloc {
    [_window release];
    [super dealloc];
}
@end
