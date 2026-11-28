#import <UIKit/UIKit.h>

@interface LMVisualAssets : NSObject
+ (UIImage *)image:(NSString *)name;
+ (UIButton *)nativeSizeButtonWithAsset:(NSString *)name label:(NSString *)label target:(id)target action:(SEL)action;
+ (void)alignNativeSizeButton:(UIButton *)button centerX:(CGFloat)centerX;
+ (UIBarButtonItem *)buttonWithAsset:(NSString *)name label:(NSString *)label target:(id)target action:(SEL)action;
+ (UIBarButtonItem *)playPauseButtonWithTarget:(id)target action:(SEL)action;
+ (UIBarButtonItem *)shuffleButtonWithTarget:(id)target action:(SEL)action;
+ (NSArray *)transportItemsWithPrevious:(UIBarButtonItem *)previous playPause:(UIBarButtonItem *)playPause next:(UIBarButtonItem *)next playerTarget:(id)target action:(SEL)action leadingItem:(UIBarButtonItem *)leading;
@end
