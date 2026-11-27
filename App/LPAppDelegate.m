#import "LPAppDelegate.h"
#import "LPLibraryController.h"

@implementation LPAppDelegate
@synthesize window = _window;

- (BOOL)application:(UIApplication *)application didFinishLaunchingWithOptions:(NSDictionary *)options {
    self.window = [[[UIWindow alloc] initWithFrame:[[UIScreen mainScreen] bounds]] autorelease];
    LPLibraryController *library = [[[LPLibraryController alloc] initWithStyle:UITableViewStylePlain] autorelease];
    UINavigationController *navigation = [[[UINavigationController alloc] initWithRootViewController:library] autorelease];
    self.window.rootViewController = navigation;
    [self.window makeKeyAndVisible];
    return YES;
}

- (void)dealloc {
    [_window release];
    [super dealloc];
}
@end
