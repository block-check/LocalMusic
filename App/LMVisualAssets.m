#import "LMVisualAssets.h"
#import "LMIconLayout.h"
#include <math.h>

static UIImage *LMShuffleBackground(BOOL selected) {
    UIGraphicsBeginImageContextWithOptions(CGSizeMake(16, 32), NO, 0);
    UIBezierPath *shape = [UIBezierPath bezierPathWithRoundedRect:CGRectMake(0.5, 0.5, 15, 31) cornerRadius:5];
    [(selected ? [UIColor colorWithRed:0.11 green:0.45 blue:0.64 alpha:1] : [UIColor colorWithWhite:0.94 alpha:1]) setFill];
    [shape fill];
    [[UIColor colorWithWhite:0 alpha:0.25] setStroke]; [shape stroke];
    UIImage *image = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    return [image stretchableImageWithLeftCapWidth:7 topCapHeight:15];
}

@interface LMAssetButton : UIButton
@end
@implementation LMAssetButton
- (void)layoutSubviews {
    [super layoutSubviews];
    self.imageView.frame = CGRectInset(self.bounds, 5, 5);
    self.imageView.contentMode = UIViewContentModeScaleAspectFit;
}
@end

@interface LMNativeSizeButton : UIButton {
    CGFloat _iconCenterX;
}
@property(nonatomic, assign) CGFloat iconCenterX;
@end
@implementation LMNativeSizeButton
- (id)initWithFrame:(CGRect)frame { if ((self = [super initWithFrame:frame])) _iconCenterX = NAN; return self; }
- (CGFloat)iconCenterX { return _iconCenterX; }
- (void)setIconCenterX:(CGFloat)value { _iconCenterX = value; [self setNeedsLayout]; }
- (void)layoutSubviews {
    [super layoutSubviews];
    CGSize size = self.currentImage.size;
    LMIconFrame frame = LMNativeIconFrame(self.bounds.size.width, self.bounds.size.height,
                                         size.width, size.height, _iconCenterX, [UIScreen mainScreen].scale);
    self.imageView.frame = CGRectMake(frame.x, frame.y, frame.width, frame.height);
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
        NSString *name = [title isEqualToString:@"Pause"] ? @"player_pause" : @"player_play";
        UIImage *image = [LMVisualAssets image:name];
        [button setImage:image forState:UIControlStateNormal];
        [button setImage:[LMVisualAssets image:[name stringByAppendingString:@"_pressed"]] forState:UIControlStateHighlighted];
        [button setTitle:image ? nil : title forState:UIControlStateNormal];
        button.accessibilityLabel = title;
    }
}
@end

@interface LMTransportBarView : UIView {
    UIView *_previousControl, *_playControl, *_nextControl;
}
- (id)initWithPrevious:(UIView *)previous play:(UIView *)play next:(UIView *)next;
@end
@implementation LMTransportBarView
- (id)initWithPrevious:(UIView *)previous play:(UIView *)play next:(UIView *)next {
    if ((self = [super initWithFrame:CGRectMake(0, 0, 152, 44)])) {
        self.backgroundColor = [UIColor clearColor];
        _previousControl = previous; _playControl = play; _nextControl = next;
        [self addSubview:previous]; [self addSubview:play]; [self addSubview:next];
    }
    return self;
}
- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat center = CGRectGetMidX(self.bounds), y = CGRectGetMidY(self.bounds) - 22;
    _previousControl.frame = CGRectMake(center - 76, y, 44, 44);
    _playControl.frame = CGRectMake(center - 22, y, 44, 44);
    _nextControl.frame = CGRectMake(center + 32, y, 44, 44);
}
@end

@implementation LMVisualAssets
+ (UIImage *)image:(NSString *)name { return [UIImage imageNamed:[@"Assets/" stringByAppendingString:name]]; }
+ (UIButton *)nativeSizeButtonWithAsset:(NSString *)name label:(NSString *)label target:(id)target action:(SEL)action {
    LMNativeSizeButton *button = [[[LMNativeSizeButton alloc] initWithFrame:CGRectMake(0, 0, 44, 44)] autorelease];
    [button setImage:[self image:name] forState:UIControlStateNormal];
    button.accessibilityLabel = label;
    [button addTarget:target action:action forControlEvents:UIControlEventTouchUpInside];
    return button;
}
+ (void)alignNativeSizeButton:(UIButton *)button centerX:(CGFloat)centerX {
    if ([button isKindOfClass:[LMNativeSizeButton class]]) ((LMNativeSizeButton *)button).iconCenterX = centerX;
}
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
    LMAssetBarItem *item = (LMAssetBarItem *)[self buttonWithAsset:@"player_play" label:@"Play" target:target action:action];
    item.playPause = YES; item.title = @"Play";
    return item;
}
+ (UIBarButtonItem *)shuffleButtonWithTarget:(id)target action:(SEL)action {
    UIButton *button = [UIButton buttonWithType:UIButtonTypeCustom];
    button.frame = CGRectMake(0, 0, 54, 32);
    button.titleLabel.font = [UIFont boldSystemFontOfSize:12];
    [button setTitle:@"Shuffle" forState:UIControlStateNormal];
    [button setTitleColor:[UIColor darkGrayColor] forState:UIControlStateNormal];
    [button setTitleColor:[UIColor whiteColor] forState:UIControlStateSelected];
    [button setBackgroundImage:LMShuffleBackground(NO) forState:UIControlStateNormal];
    UIImage *active = LMShuffleBackground(YES);
    [button setBackgroundImage:active forState:UIControlStateSelected];
    [button setBackgroundImage:active forState:UIControlStateSelected | UIControlStateHighlighted];
    button.accessibilityLabel = @"Shuffle";
    button.accessibilityValue = @"Off";
    [button addTarget:target action:action forControlEvents:UIControlEventTouchUpInside];
    return [[[UIBarButtonItem alloc] initWithCustomView:button] autorelease];
}
+ (NSArray *)transportItemsWithPrevious:(UIBarButtonItem *)previous playPause:(UIBarButtonItem *)playPause next:(UIBarButtonItem *)next playerTarget:(id)target action:(SEL)action leadingItem:(UIBarButtonItem *)leading {
    UIView *view = [[[LMTransportBarView alloc] initWithPrevious:previous.customView play:playPause.customView next:next.customView] autorelease];
    UIBarButtonItem *group = [[[UIBarButtonItem alloc] initWithCustomView:view] autorelease];
    UIBarButtonItem *player = [[[UIBarButtonItem alloc] initWithTitle:@"Player" style:UIBarButtonItemStyleBordered target:target action:action] autorelease];
    player.width = 54;
    if (!leading) leading = [[[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemFixedSpace target:nil action:NULL] autorelease];
    leading.width = 54;
    UIBarButtonItem *leftSpace = [[[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemFlexibleSpace target:nil action:NULL] autorelease];
    UIBarButtonItem *rightSpace = [[[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemFlexibleSpace target:nil action:NULL] autorelease];
    return [NSArray arrayWithObjects:leading, leftSpace, group, rightSpace, player, nil];
}
@end
