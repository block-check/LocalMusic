#import <UIKit/UIKit.h>

@interface LMVisualAssets : NSObject
+ (UIImage *)image:(NSString *)name;
+ (UIBarButtonItem *)buttonWithAsset:(NSString *)name label:(NSString *)label target:(id)target action:(SEL)action;
+ (UIBarButtonItem *)playPauseButtonWithTarget:(id)target action:(SEL)action;
@end
