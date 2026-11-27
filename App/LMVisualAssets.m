#import "LMVisualAssets.h"

@interface LMAssetButton : UIButton
@end
@implementation LMAssetButton
- (void)layoutSubviews {
    [super layoutSubviews];
    self.imageView.frame = CGRectInset(self.bounds, 5, 5);
    self.imageView.contentMode = UIViewContentModeScaleAspectFit;
}
@end

@interface LMAssetBarItem : UIBarButtonItem {
    BOOL _playPause;
}
@property(nonatomic, assign) BOOL playPause;
@end
@implementation LMAssetBarItem
@synthesize playPause = _playPause;
- (void)setTitle:(NSString *)title {
    [super setTitle:title];
    if (_playPause && [self.customView isKindOfClass:[UIButton class]]) {
        UIButton *button = (UIButton *)self.customView;
        NSString *name = [title isEqualToString:@"Пауза"] ? @"player_pause" : @"player_play";
        UIImage *image = [LMVisualAssets image:name];
        [button setImage:image forState:UIControlStateNormal];
        [button setImage:[LMVisualAssets image:[name stringByAppendingString:@"_pressed"]] forState:UIControlStateHighlighted];
        [button setTitle:image ? nil : title forState:UIControlStateNormal];
        button.accessibilityLabel = title;
    }
}
@end

@implementation LMVisualAssets
+ (UIImage *)image:(NSString *)name { return [UIImage imageNamed:[@"Assets/" stringByAppendingString:name]]; }
+ (UIBarButtonItem *)buttonWithAsset:(NSString *)name label:(NSString *)label target:(id)target action:(SEL)action {
    LMAssetButton *button = [[[LMAssetButton alloc] initWithFrame:CGRectMake(0, 0, 40, 40)] autorelease];
    UIImage *image = [self image:name];
    [button setImage:image forState:UIControlStateNormal];
    [button setImage:[self image:[name stringByAppendingString:@"_pressed"]] forState:UIControlStateHighlighted];
    if (!image) [button setTitle:label forState:UIControlStateNormal];
    button.accessibilityLabel = label;
    [button addTarget:target action:action forControlEvents:UIControlEventTouchUpInside];
    return [[[LMAssetBarItem alloc] initWithCustomView:button] autorelease];
}
+ (UIBarButtonItem *)playPauseButtonWithTarget:(id)target action:(SEL)action {
    LMAssetBarItem *item = (LMAssetBarItem *)[self buttonWithAsset:@"player_play" label:@"Играть" target:target action:action];
    item.playPause = YES; item.title = @"Играть";
    return item;
}
@end
