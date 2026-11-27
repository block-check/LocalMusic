#import "LMVisualAssets.h"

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
    UIView *_previousControl, *_playControl, *_nextControl, *_leadingControl;
    UIButton *_playerControl;
}
- (id)initWithPrevious:(UIView *)previous play:(UIView *)play next:(UIView *)next leading:(UIView *)leading target:(id)target action:(SEL)action;
@end
@implementation LMTransportBarView
- (id)initWithPrevious:(UIView *)previous play:(UIView *)play next:(UIView *)next leading:(UIView *)leading target:(id)target action:(SEL)action {
    CGFloat width = MIN(300.0, CGRectGetWidth([[UIScreen mainScreen] bounds]) - 20.0);
    if ((self = [super initWithFrame:CGRectMake(0, 0, width, 44)])) {
        self.autoresizingMask = UIViewAutoresizingFlexibleWidth;
        self.backgroundColor = [UIColor clearColor];
        _previousControl = previous; _playControl = play; _nextControl = next; _leadingControl = leading;
        [self addSubview:previous]; [self addSubview:play]; [self addSubview:next];
        if (leading) [self addSubview:leading];
        _playerControl = [UIButton buttonWithType:UIButtonTypeCustom];
        [_playerControl setBackgroundImage:LMShuffleBackground(NO) forState:UIControlStateNormal];
        [_playerControl setTitleColor:[UIColor darkGrayColor] forState:UIControlStateNormal];
        [_playerControl setTitle:@"Player" forState:UIControlStateNormal];
        _playerControl.titleLabel.font = [UIFont boldSystemFontOfSize:13];
        [_playerControl addTarget:target action:action forControlEvents:UIControlEventTouchUpInside];
        [self addSubview:_playerControl];
    }
    return self;
}
- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat center = CGRectGetMidX(self.bounds), y = CGRectGetMidY(self.bounds) - 22;
    CGFloat step = MIN(54.0, (CGRectGetWidth(self.bounds) - 164.0) / 2.0);
    _previousControl.frame = CGRectMake(center - step - 22, y, 44, 44);
    _playControl.frame = CGRectMake(center - 22, y, 44, 44);
    _nextControl.frame = CGRectMake(center + step - 22, y, 44, 44);
    _leadingControl.frame = CGRectMake(0, CGRectGetMidY(self.bounds) - 16, 54, 32);
    _playerControl.frame = CGRectMake(CGRectGetWidth(self.bounds) - 54, CGRectGetMidY(self.bounds) - 16, 54, 32);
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
+ (UIBarButtonItem *)transportGroupWithPrevious:(UIBarButtonItem *)previous playPause:(UIBarButtonItem *)playPause next:(UIBarButtonItem *)next playerTarget:(id)target action:(SEL)action leadingItem:(UIBarButtonItem *)leading {
    UIView *group = [[[LMTransportBarView alloc] initWithPrevious:previous.customView play:playPause.customView next:next.customView leading:leading.customView target:target action:action] autorelease];
    return [[[UIBarButtonItem alloc] initWithCustomView:group] autorelease];
}
@end
