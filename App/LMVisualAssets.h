#import <UIKit/UIKit.h>

@interface LMVisualAssets : NSObject
+ (UIImage *)image:(NSString *)name;
+ (UIBarButtonItem *)buttonWithAsset:(NSString *)name label:(NSString *)label target:(id)target action:(SEL)action;
+ (UIBarButtonItem *)playPauseButtonWithTarget:(id)target action:(SEL)action;
+ (UIBarButtonItem *)shuffleButtonWithTarget:(id)target action:(SEL)action;
+ (UIBarButtonItem *)transportGroupWithPrevious:(UIBarButtonItem *)previous playPause:(UIBarButtonItem *)playPause next:(UIBarButtonItem *)next playerTarget:(id)target action:(SEL)action leadingItem:(UIBarButtonItem *)leading;
@end
