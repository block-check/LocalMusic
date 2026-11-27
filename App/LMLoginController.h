#import <UIKit/UIKit.h>

@interface LMLoginController : UIViewController {
    UILabel *_code;
    UILabel *_address;
    UILabel *_status;
    UIButton *_retry;
    BOOL _started;
    BOOL _finished;
    BOOL _restoreToolbar;
    NSUInteger _authGeneration;
}
@end
