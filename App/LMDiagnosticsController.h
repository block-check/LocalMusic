#import <UIKit/UIKit.h>

/* Native own-report viewer; no network or OS crash-log access. */
@interface LMDiagnosticsController : UIViewController {
    UITextView *_reportView;
    NSString *_reportText;
    UIBarButtonItem *_copyButton;
    UIBarButtonItem *_deleteButton;
    BOOL _restoreToolbarHidden;
}
@end
