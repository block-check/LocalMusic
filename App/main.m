#import <UIKit/UIKit.h>
#import "LPAppDelegate.h"

int main(int argc, char *argv[]) {
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    int result = UIApplicationMain(argc, argv, nil, NSStringFromClass([LPAppDelegate class]));
    [pool drain];
    return result;
}
