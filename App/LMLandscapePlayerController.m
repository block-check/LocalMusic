#import "LMLandscapePlayerController.h"
#import "LMContentClient.h"
#import "LMArtworkLoader.h"
#import "LMPlaybackQueue.h"
#import "LMVisualAssets.h"
#import "LMPlayerLayout.h"
#import <CoreMedia/CoreMedia.h>
#import <ImageIO/ImageIO.h>
#import <dispatch/dispatch.h>
#include <math.h>

static CGRect LMLandscapeRect(LMPlayerRect r) { return CGRectMake(r.x, r.y, r.width, r.height); }
static NSString *LMLandscapeText(id value) {
    return [value isKindOfClass:[NSString class]] ? value : @"";
}
static NSString *LMLandscapeTime(double seconds) {
    if (!isfinite(seconds) || seconds < 0) return @"0:00";
    NSInteger value = (NSInteger)MIN(seconds, 86400000.0);
    return [NSString stringWithFormat:@"%ld:%02ld", (long)(value / 60), (long)(value % 60)];
}

@implementation LMLandscapePlayerController
@synthesize controls = _controls;
- (id)initWithPlayer:(AVPlayer *)player track:(NSDictionary *)track controls:(id<LMLandscapePlayerControls>)controls {
    if ((self = [super init])) {
        _player = [player retain];
        _track = [track isKindOfClass:[NSDictionary class]] ? [track copy] : nil;
        _controls = controls;
        self.modalPresentationStyle = UIModalPresentationFullScreen;
        self.wantsFullScreenLayout = YES;
    }
    return self;
}
- (UIButton *)button:(NSString *)title action:(SEL)action {
    UIButton *button = [UIButton buttonWithType:UIButtonTypeCustom];
    [button setTitle:title forState:UIControlStateNormal];
    [button setTitleColor:[UIColor colorWithRed:0.05 green:0.36 blue:0.72 alpha:1] forState:UIControlStateNormal];
    [button setTitleColor:[UIColor grayColor] forState:UIControlStateDisabled];
    button.titleLabel.font = [UIFont boldSystemFontOfSize:15];
    button.accessibilityLabel = title;
    [button addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:button];
    return button;
}
- (UIButton *)iconButton:(NSString *)asset title:(NSString *)title action:(SEL)action {
    UIButton *button = (UIButton *)[LMVisualAssets buttonWithAsset:asset label:title target:self action:action].customView;
    [self.view addSubview:button];
    return button;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    [_displayedArtworkURI release]; _displayedArtworkURI = nil;
    [_displayedArtworkTrackID release]; _displayedArtworkTrackID = nil;
    self.view.backgroundColor = [UIColor whiteColor];
    _artwork = [[UIImageView alloc] initWithFrame:CGRectZero];
    _artwork.contentMode = UIViewContentModeScaleAspectFit;
    _artwork.backgroundColor = [UIColor colorWithWhite:0.94 alpha:1];
    [self.view addSubview:_artwork];
    _titleLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    _titleLabel.font = [UIFont boldSystemFontOfSize:20];
    _titleLabel.numberOfLines = 3;
    _titleLabel.backgroundColor = [UIColor clearColor];
    [self.view addSubview:_titleLabel];
    _artistLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    _artistLabel.font = [UIFont systemFontOfSize:15];
    _artistLabel.textColor = [UIColor darkGrayColor];
    _artistLabel.numberOfLines = 2;
    _artistLabel.backgroundColor = [UIColor clearColor];
    _artistLabel.userInteractionEnabled = YES;
    [_artistLabel addGestureRecognizer:[[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(openArtist)] autorelease]];
    _artistLabel.textColor = [UIColor colorWithRed:0 green:0.4 blue:0.9 alpha:1];
    _artistLabel.isAccessibilityElement = YES;
    _artistLabel.accessibilityTraits = UIAccessibilityTraitButton;
    [self.view addSubview:_artistLabel];
    _position = [[UISlider alloc] initWithFrame:CGRectZero];
    _position.enabled = NO;
    [_position addTarget:self action:@selector(scrubBegin) forControlEvents:UIControlEventTouchDown];
    [_position addTarget:self action:@selector(scrubEnd) forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside];
    [_position addTarget:self action:@selector(scrubCancel) forControlEvents:UIControlEventTouchCancel];
    [self.view addSubview:_position];
    _timeLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    _timeLabel.font = [UIFont systemFontOfSize:12];
    _timeLabel.textColor = [UIColor darkGrayColor];
    _timeLabel.textAlignment = NSTextAlignmentRight;
    _timeLabel.backgroundColor = [UIColor clearColor];
    [self.view addSubview:_timeLabel];
    _previousButton = [[self iconButton:@"player_prev" title:@"Previous" action:@selector(previous)] retain];
    _playButton = [[self iconButton:@"player_play" title:@"Play" action:@selector(togglePlay)] retain];
    _nextButton = [[self iconButton:@"player_next" title:@"Next" action:@selector(next)] retain];
    _shuffleButton = [(UIButton *)[LMVisualAssets shuffleButtonWithTarget:self action:@selector(toggleShuffle)].customView retain];
    _shuffleButton.titleLabel.font = [UIFont boldSystemFontOfSize:15];
    [self.view addSubview:_shuffleButton];
    _likeButton = [[self button:@"Like" action:@selector(toggleLike)] retain];
    _doneButton = [[self button:@"Done" action:@selector(done)] retain];
    _waveButton = [[UIButton buttonWithType:UIButtonTypeRoundedRect] retain];
    [_waveButton setTitle:@"My Wave" forState:UIControlStateNormal];
    [_waveButton addTarget:self action:@selector(startWave) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:_waveButton];
}
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGFloat width = self.view.bounds.size.width, height = self.view.bounds.size.height;
    CGFloat gap = 16, cover = MAX(0, MIN(height - 64, width * 0.47 - 2 * gap));
    CGFloat x = cover + 2 * gap, right = MAX(0, width - x - gap);
    LMPlayerLayout layout = LMPlayerLayoutMakeLandscape(width, height);
    _artwork.frame = LMLandscapeRect(layout.cover);
    _waveButton.frame = LMLandscapeRect(layout.wave);
    _doneButton.frame = CGRectMake(width - 76, 0, 68, 44);
    CGFloat top = MIN(MAX(48, (height - 256) / 2), MAX(0, height - 256));
    _titleLabel.frame = LMLandscapeRect(layout.title);
    _artistLabel.frame = LMLandscapeRect(layout.artist);
    _position.frame = LMLandscapeRect(layout.progress);
    _timeLabel.frame = LMLandscapeRect(layout.time);
    CGFloat center = x + right / 2, step = MIN(54.0, (right - 44) / 2);
    _previousButton.frame = CGRectMake(center - step - 22, top + 168, 44, 44);
    _playButton.frame = CGRectMake(center - 22, top + 168, 44, 44);
    _nextButton.frame = CGRectMake(center + step - 22, top + 168, 44, 44);
    _shuffleButton.frame = CGRectMake(x, top + 212, right / 2, 44);
    _likeButton.frame = CGRectMake(x + right / 2, top + 212, right / 2, 44);
}
- (BOOL)shouldAutorotate { return YES; }
- (NSUInteger)supportedInterfaceOrientations { return UIInterfaceOrientationMaskAllButUpsideDown; }
- (BOOL)shouldAutorotateToInterfaceOrientation:(UIInterfaceOrientation)orientation {
    return orientation != UIInterfaceOrientationPortraitUpsideDown;
}
- (UIInterfaceOrientation)preferredInterfaceOrientationForPresentation {
    UIDeviceOrientation orientation = [UIDevice currentDevice].orientation;
    if (orientation == UIDeviceOrientationLandscapeLeft) return UIInterfaceOrientationLandscapeRight;
    if (orientation == UIDeviceOrientationLandscapeRight) return UIInterfaceOrientationLandscapeLeft;
    UIInterfaceOrientation current = [UIApplication sharedApplication].statusBarOrientation;
    return UIInterfaceOrientationIsLandscape(current) ? current : UIInterfaceOrientationLandscapeRight;
}
- (void)artworkWillResignActive:(NSNotification *)notification { [_artworkLoader cancel]; }
- (void)artworkDidBecomeActive:(NSNotification *)notification { if (_visible && !_closing) [self loadArtwork]; }
- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    _visible = YES;
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(artworkWillResignActive:) name:UIApplicationWillResignActiveNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(artworkDidBecomeActive:) name:UIApplicationDidBecomeActiveNotification object:nil];
    _transition.ready = false;
    _savedStatusBarHidden = [UIApplication sharedApplication].statusBarHidden;
    [[UIApplication sharedApplication] setStatusBarHidden:YES withAnimation:UIStatusBarAnimationNone];
    [[UIDevice currentDevice] beginGeneratingDeviceOrientationNotifications];
    _ownsOrientationNotifications = YES;
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(orientationChanged:) name:UIDeviceOrientationDidChangeNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(orientationChanged:) name:UIApplicationDidBecomeActiveNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(trackChanged:) name:@"LMNowPlayingChanged" object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(likeStateChanged:) name:@"LMLikeStateChanged" object:nil];
    [_controls refreshLikeState];
    [self loadTrack];
    if (!_timeObserver) {
        _timeObserver = [[_player addPeriodicTimeObserverForInterval:CMTimeMake(1, 4) queue:dispatch_get_main_queue() usingBlock:^(CMTime time) {
            if (_visible) [self updatePosition:CMTimeGetSeconds(time)];
        }] retain];
    }
    [self updatePosition:CMTimeGetSeconds(_player.currentTime)];
}
- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    _transition.ready = true;
    if (!_orientationTimer) {
        _orientationTimer = [[NSTimer timerWithTimeInterval:0.5 target:self selector:@selector(pollOrientation) userInfo:nil repeats:YES] retain];
        [[NSRunLoop mainRunLoop] addTimer:_orientationTimer forMode:NSRunLoopCommonModes];
    }
    [self pollOrientation];
}
- (void)pollOrientation {
    if (!_visible) return;
    UIDeviceOrientation orientation = [UIDevice currentDevice].orientation;
    if (orientation == UIDeviceOrientationPortrait || orientation == UIDeviceOrientationPortraitUpsideDown) [self closeManually:NO];
    else if (_transition.requested) [self tryDismiss];
}
- (void)didRotateFromInterfaceOrientation:(UIInterfaceOrientation)orientation {
    [super didRotateFromInterfaceOrientation:orientation];
    if (UIInterfaceOrientationIsPortrait(self.interfaceOrientation)) [self closeManually:NO];
}
- (void)viewWillDisappear:(BOOL)animated {
    _visible = NO;
    [_artworkLoader cancel];
    _transition.ready = false;
    [_orientationTimer invalidate]; [_orientationTimer release]; _orientationTimer = nil;
    ++_generation;
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [self removeTimeObserver];
    if (_ownsOrientationNotifications) {
        [[UIDevice currentDevice] endGeneratingDeviceOrientationNotifications];
        _ownsOrientationNotifications = NO;
    }
    [[UIApplication sharedApplication] setStatusBarHidden:_savedStatusBarHidden withAnimation:UIStatusBarAnimationNone];
    [super viewWillDisappear:animated];
}
- (void)removeTimeObserver {
    if (_timeObserver) {
        [_player removeTimeObserver:_timeObserver];
        [_timeObserver release]; _timeObserver = nil;
    }
}
- (void)orientationChanged:(NSNotification *)notification {
    UIDeviceOrientation orientation = [UIDevice currentDevice].orientation;
    if (_visible && (orientation == UIDeviceOrientationPortrait || orientation == UIDeviceOrientationPortraitUpsideDown)) [self closeManually:NO];
}
- (void)trackChanged:(NSNotification *)notification {
    if (!_visible || [notification.userInfo objectForKey:@"player"] != _player) return;
    if (!notification.object) { [self closeManually:NO]; return; }
    if (![notification.object isKindOfClass:[NSDictionary class]]) return;
    _artworkFlipRight = [[notification.userInfo objectForKey:@"artworkFlipRight"] boolValue];
    if ([_track isEqual:notification.object]) { [self loadArtwork]; [self updateLikeState]; return; }
    [_track release]; _track = [notification.object copy];
    _seeking = NO;
    [self loadTrack];
    [self updatePosition:CMTimeGetSeconds(_player.currentTime)];
}
- (void)startWave { [_controls startWaveFromTrack:_track]; }
- (void)loadTrack {
    ++_generation;
    [self updateLikeState];
    _titleLabel.text = LMLandscapeText([_track objectForKey:@"title"]);
    NSMutableArray *names = [NSMutableArray array];
    BOOL canOpen = NO;
    id artists = [_track objectForKey:@"artists"];
    if ([artists isKindOfClass:[NSArray class]]) for (id artist in artists) {
        if ([artist isKindOfClass:[NSDictionary class]]) {
            NSString *name = LMLandscapeText([artist objectForKey:@"name"]);
            if ([name length]) [names addObject:name];
            id artistID = [artist objectForKey:@"id"];
            if (([artistID isKindOfClass:[NSString class]] && [artistID length]) || [artistID isKindOfClass:[NSNumber class]]) canOpen = YES;
        }
    }
    NSString *fallback = LMLandscapeText([_track objectForKey:@"artist"]);
    _artistLabel.text = [names count] ? [names componentsJoinedByString:@", "] : fallback;
    _artistLabel.userInteractionEnabled = canOpen && _controls;
    _artistLabel.textColor = canOpen ? [UIColor colorWithRed:0 green:0.4 blue:0.9 alpha:1] : [UIColor darkGrayColor];
    _artistLabel.accessibilityTraits = canOpen ? UIAccessibilityTraitButton : UIAccessibilityTraitStaticText;
    [self loadArtwork];
}
- (void)displayArtwork:(UIImage *)image URI:(NSString *)uri trackID:(NSString *)trackID flipRight:(BOOL)flipRight {
    BOOL animate = _displayedArtworkURI && uri && (![_displayedArtworkURI isEqual:uri] || ![_displayedArtworkTrackID isEqual:trackID]) && _visible &&
        [UIApplication sharedApplication].applicationState == UIApplicationStateActive;
    [_displayedArtworkURI release]; _displayedArtworkURI = [uri copy];
    [_displayedArtworkTrackID release]; _displayedArtworkTrackID = [trackID copy];
    if (animate) [UIView transitionWithView:_artwork duration:0.35
        options:(flipRight ? UIViewAnimationOptionTransitionFlipFromRight : UIViewAnimationOptionTransitionFlipFromLeft) | UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowAnimatedContent
        animations:^{ _artwork.image = image; } completion:nil];
    else _artwork.image = image;
}
- (void)loadArtwork {
    NSUInteger generation = _generation;
    NSString *uri = LMLandscapeText([_track objectForKey:@"coverUri"]);
    id albums = [_track objectForKey:@"albums"];
    if (![uri length] && [albums isKindOfClass:[NSArray class]] && [albums count] && [[albums objectAtIndex:0] isKindOfClass:[NSDictionary class]]) uri = LMLandscapeText([[albums objectAtIndex:0] objectForKey:@"coverUri"]);
    if (!_artworkLoader) _artworkLoader = [[LMArtworkLoader alloc] initWithClient:[LMContentClient sharedClient]];
    NSString *key = [[LMContentParser coverURLForURI:uri error:NULL] absoluteString];
    NSString *trackID = [LMPlaybackQueue canonicalTrackID:_track];
    if (key && [_displayedArtworkURI isEqual:key] && [_displayedArtworkTrackID isEqual:trackID] && _artwork.image) return;
    BOOL flipRight = _artworkFlipRight;
    [_artworkLoader loadURI:uri completion:^(id data, NSError *error) {
        if (!_visible || _closing || generation != _generation) return;
        if (error || ![data isKindOfClass:[NSData class]]) { [self displayArtwork:[UIImage imageNamed:@"Assets/cover_placeholder"] URI:nil trackID:nil flipRight:NO]; return; }
        CGImageSourceRef source = CGImageSourceCreateWithData((CFDataRef)data, NULL);
        if (!source) return;
        NSDictionary *options = [NSDictionary dictionaryWithObjectsAndKeys:
            (id)kCFBooleanTrue, (id)kCGImageSourceCreateThumbnailFromImageAlways,
            (id)kCFBooleanTrue, (id)kCGImageSourceCreateThumbnailWithTransform,
            [NSNumber numberWithInt:256], (id)kCGImageSourceThumbnailMaxPixelSize, nil];
        CGImageRef image = CGImageSourceCreateThumbnailAtIndex(source, 0, (CFDictionaryRef)options);
        if (image) { [self displayArtwork:[UIImage imageWithCGImage:image] URI:key trackID:trackID flipRight:flipRight]; CGImageRelease(image); }
        CFRelease(source);
    }];
}
- (void)updatePosition:(double)seconds {
    AVPlayerItem *item = _player.currentItem;
    double duration = item ? CMTimeGetSeconds(item.duration) : NAN;
    BOOL validDuration = isfinite(duration) && duration > 0;
    _position.enabled = validDuration;
    if (validDuration) _position.maximumValue = (float)duration;
    if (!_seeking && isfinite(seconds)) _position.value = (float)MAX(0, seconds);
    double total = duration;
    id metadataDuration = [_track objectForKey:@"durationMs"];
    if ((!isfinite(total) || total <= 0) && [metadataDuration isKindOfClass:[NSNumber class]] && [metadataDuration doubleValue] > 0) total = [metadataDuration doubleValue] / 1000.0;
    _timeLabel.text = [NSString stringWithFormat:@"%@ / %@", LMLandscapeTime(seconds), isfinite(total) && total > 0 ? LMLandscapeTime(total) : @"–:––"];
    BOOL playing = _player.rate > 0;
    NSString *asset = playing ? @"player_pause" : @"player_play";
    UIImage *image = [LMVisualAssets image:asset];
    [_playButton setImage:image forState:UIControlStateNormal];
    [_playButton setImage:[LMVisualAssets image:[asset stringByAppendingString:@"_pressed"]] forState:UIControlStateHighlighted];
    [_playButton setTitle:image ? nil : (playing ? @"Pause" : @"Play") forState:UIControlStateNormal];
    _playButton.accessibilityLabel = playing ? @"Pause" : @"Play";
    BOOL shuffled = [_controls isShuffleEnabled];
    _shuffleButton.selected = shuffled;
    _shuffleButton.accessibilityValue = shuffled ? @"On" : @"Off";
}
- (void)updateLikeState {
    BOOL liked = [_controls isCurrentTrackLiked];
    _likeButton.enabled = [_controls canToggleLike];
    [_likeButton setTitle:liked ? @"Liked" : @"Like" forState:UIControlStateNormal];
    [_likeButton setTitleColor:liked ? [UIColor colorWithRed:0.05 green:0.36 blue:0.72 alpha:1] : [UIColor grayColor] forState:UIControlStateNormal];
    _likeButton.accessibilityLabel = liked ? @"Unlike track" : @"Like track";
    _likeButton.accessibilityValue = liked ? @"On" : @"Off";
}
- (void)likeStateChanged:(NSNotification *)notification {
    if (_visible && notification.object == _controls) [self updateLikeState];
}
- (void)scrubBegin { _seeking = YES; }
- (void)scrubCancel { _seeking = NO; }
- (void)scrubEnd {
    _seeking = NO;
    AVPlayerItem *item = _player.currentItem;
    double duration = item ? CMTimeGetSeconds(item.duration) : NAN;
    if (isfinite(duration) && duration > 0) [_player seekToTime:CMTimeMakeWithSeconds(MIN(duration, MAX(0, _position.value)), 600)];
}
- (void)previous { if (!_closing) [_controls landscapePlayerPrevious:self]; }
- (void)togglePlay { if (!_closing) [_controls landscapePlayerTogglePlay:self]; [self updatePosition:CMTimeGetSeconds(_player.currentTime)]; }
- (void)next { if (!_closing) [_controls landscapePlayerNext:self]; }
- (void)toggleShuffle { if (!_closing) [_controls landscapePlayerToggleShuffle:self]; [self updatePosition:CMTimeGetSeconds(_player.currentTime)]; }
- (void)toggleLike {
    if (!_closing && [_controls canToggleLike]) [_controls landscapePlayerToggleLike:self];
    [self updateLikeState];
}
- (void)openArtist {
    if (_closing || !_artistLabel.userInteractionEnabled) return;
    [_artistTrack release]; _artistTrack = [_track copy];
    [self closeManually:YES];
}
- (void)done { [self closeManually:YES]; }
- (void)closeManually:(BOOL)manual {
    LMLandscapeRequestClose(&_transition, manual);
    [self tryDismiss];
}
- (void)tryDismiss {
    UIViewController *presenter = self.presentingViewController;
    BOOL stable = presenter && !self.isBeingPresented && !self.isBeingDismissed;
    if (!LMLandscapeBeginDismissal(&_transition, stable)) return;
    _closing = YES;
    ++_generation;
    [presenter dismissViewControllerAnimated:YES completion:^{ [self finishClosing]; }];
}
- (void)finishClosing {
    if (_transition.finished) return;
    LMLandscapeFinishDismissal(&_transition);
    id<LMLandscapePlayerControls> controls = _controls;
    NSDictionary *artistTrack = [[_artistTrack retain] autorelease];
    [controls landscapePlayerDidClose:self manually:_transition.manual];
    if (artistTrack) [controls showArtistsForTrack:artistTrack];
}
- (void)viewDidDisappear:(BOOL)animated {
    [super viewDidDisappear:animated];
    if (!self.presentingViewController && !_transition.dismissing && !_transition.finished) [self finishClosing];
}
- (void)dealloc {
    [_artworkLoader cancel]; [_artworkLoader release];
    [_displayedArtworkURI release]; [_displayedArtworkTrackID release]; [_waveButton release];
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [_orientationTimer invalidate]; [_orientationTimer release];
    if (_ownsOrientationNotifications) [[UIDevice currentDevice] endGeneratingDeviceOrientationNotifications];
    [self removeTimeObserver];
    [_player release]; [_track release]; [_artistTrack release]; [_artwork release];
    [_titleLabel release]; [_artistLabel release]; [_timeLabel release]; [_position release];
    [_previousButton release]; [_playButton release]; [_nextButton release]; [_shuffleButton release]; [_likeButton release]; [_doneButton release];
    [super dealloc];
}
@end
