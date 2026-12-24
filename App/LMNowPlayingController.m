#import "LMNowPlayingController.h"
#import "LMContentClient.h"
#import "LMArtworkLoader.h"
#import "LMPlaybackQueue.h"
#import "LMAudioCoordinator.h"
#import "LMVisualAssets.h"
#import "LMPlayerLayout.h"
#import <CoreMedia/CoreMedia.h>
#import <MediaPlayer/MediaPlayer.h>
#import <ImageIO/ImageIO.h>
#import <dispatch/dispatch.h>
#include <math.h>

static CGRect LMNowRect(LMPlayerRect r) { return CGRectMake(r.x, r.y, r.width, r.height); }
static NSString *LMNowTime(double seconds) {
    if (!isfinite(seconds) || seconds < 0) return @"–:––";
    NSInteger whole = (NSInteger)MIN(seconds, 86400000.0);
    return [NSString stringWithFormat:@"%ld:%02ld", (long)(whole / 60), (long)(whole % 60)];
}
static NSString *LMNowText(id value) { return [value isKindOfClass:[NSString class]] ? value : @""; }

@implementation LMNowPlayingController
@synthesize initialPlaybackPosition = _initialPlaybackPosition;
- (id<LMNowPlayingActions>)actions { return _actions; }
- (void)setActions:(id<LMNowPlayingActions>)actions {
    if (_actions == actions) return;
    if (_visible && _actions) [[NSNotificationCenter defaultCenter] removeObserver:self name:@"LMLikeStateChanged" object:_actions];
    _actions = actions;
    if (_visible && _actions) {
        [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(likeStateChanged:) name:@"LMLikeStateChanged" object:_actions];
        [_actions refreshLikeState];
    }
    if ([self isViewLoaded]) [self updateLikeButton];
}
- (void)updateLikeButton {
    BOOL liked = [_actions isCurrentTrackLiked];
    _likeButton.title = liked ? @"Liked" : @"Like";
    _likeButton.tintColor = liked ? [UIColor colorWithRed:0 green:0.4 blue:0.9 alpha:1] : nil;
    _likeButton.enabled = _actions && [_actions canToggleLike];
}
- (void)likeStateChanged:(NSNotification *)notification {
    if (![NSThread isMainThread]) {
        [self performSelectorOnMainThread:@selector(likeStateChanged:) withObject:notification waitUntilDone:NO];
        return;
    }
    if (!_visible || notification.object != _actions) return;
    [self updateLikeButton];
}
- (void)toggleLike {
    if (!_visible || ![_actions canToggleLike]) return;
    [_actions toggleLike];
    [self updateLikeButton];
}
- (NSUInteger)supportedInterfaceOrientations { return UIInterfaceOrientationMaskPortrait; }
- (BOOL)canBecomeFirstResponder { return YES; }
- (void)remoteControlReceivedWithEvent:(UIEvent *)event { [[LMAudioCoordinator sharedCoordinator] handleRemoteSubtype:(NSInteger)event.subtype]; }
- (id)initWithPlayer:(AVPlayer *)player track:(NSDictionary *)track {
    if ((self = [super init])) {
        _player = [player retain]; _track = [track copy];
        _highlightedLine = -1; _following = NO;
    }
    return self;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    [_displayedArtworkURI release]; _displayedArtworkURI = nil;
    [_displayedArtworkTrackID release]; _displayedArtworkTrackID = nil;
    _contentLoaded = NO;
    self.title = @"";
    self.view.backgroundColor = [UIColor whiteColor];
    UIView *metadata = [[[UIView alloc] initWithFrame:CGRectZero] autorelease];
    _artwork = [[UIImageView alloc] initWithFrame:CGRectZero];
    _artwork.contentMode = UIViewContentModeScaleAspectFit;
    _artwork.image = [UIImage imageNamed:@"Assets/cover_placeholder"];
    _artwork.backgroundColor = [UIColor colorWithWhite:0.92 alpha:1];
    [metadata addSubview:_artwork];
    _caption = [[UILabel alloc] initWithFrame:CGRectZero];
    _caption.font = [UIFont boldSystemFontOfSize:16]; _caption.numberOfLines = 2;
    _caption.textAlignment = NSTextAlignmentCenter;
    [metadata addSubview:_caption];
    _artistLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    _artistLabel.font = [UIFont systemFontOfSize:14]; _artistLabel.numberOfLines = 2;
    _artistLabel.textAlignment = NSTextAlignmentCenter;
    _artistLabel.userInteractionEnabled = YES;
    [_artistLabel addGestureRecognizer:[[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(openArtist)] autorelease]];
    _artistLabel.isAccessibilityElement = YES;
    [metadata addSubview:_artistLabel];
    _status = [[UILabel alloc] initWithFrame:CGRectZero];
    _status.font = [UIFont systemFontOfSize:12]; _status.numberOfLines = 2;
    _status.textAlignment = NSTextAlignmentCenter;
    [metadata addSubview:_status];
    _position = [[UISlider alloc] initWithFrame:CGRectZero];
    _position.enabled = NO;
    [_position addTarget:self action:@selector(scrubBegin) forControlEvents:UIControlEventTouchDown];
    [_position addTarget:self action:@selector(scrubEnd) forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside];
    [_position addTarget:self action:@selector(scrubCancel) forControlEvents:UIControlEventTouchCancel];
    [metadata addSubview:_position];
    _positionLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    _positionLabel.font = [UIFont systemFontOfSize:12]; _positionLabel.text = @"0:00 / –:––";
    _positionLabel.textAlignment = NSTextAlignmentCenter;
    _positionLabel.textColor = [UIColor darkGrayColor];
    _positionLabel.adjustsFontSizeToFitWidth = YES;
    [metadata addSubview:_positionLabel];
    _audioIndicator = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleGray];
    _audioIndicator.hidesWhenStopped = YES;
    _audioIndicator.accessibilityLabel = @"Loading audio";
    _audioIndicator.isAccessibilityElement = YES;
    [metadata addSubview:_audioIndicator];
    _repeatButton = [[LMVisualAssets nativeSizeButtonWithAsset:@"player_repeat_off" label:@"Repeat" target:self action:@selector(toggleRepeat)] retain];
    [metadata addSubview:_repeatButton];
    [self updateRepeatButton];
    _waveButton = [[UIButton buttonWithType:UIButtonTypeRoundedRect] retain];
    [_waveButton setTitle:@"My Wave" forState:UIControlStateNormal];
    _waveButton.titleLabel.font = [UIFont systemFontOfSize:12];
    [_waveButton addTarget:self action:@selector(startWave) forControlEvents:UIControlEventTouchUpInside];
    [metadata addSubview:_waveButton];
    _lyricsTable = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStylePlain];
    _lyricsTable.tableHeaderView = metadata;
    _lyricsTable.delegate = self; _lyricsTable.dataSource = self;
    [self.view addSubview:_lyricsTable];
    UIBarButtonItem *follow = [[[UIBarButtonItem alloc] initWithTitle:@"Follow" style:UIBarButtonItemStyleBordered target:self action:@selector(follow)] autorelease];
    _likeButton = [[UIBarButtonItem alloc] initWithTitle:@"Like" style:UIBarButtonItemStyleBordered target:self action:@selector(toggleLike)];
    self.navigationItem.rightBarButtonItems = [NSArray arrayWithObjects:_likeButton, follow, nil];
    [self updateLikeButton];
}
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGFloat width = self.view.bounds.size.width, height = self.view.bounds.size.height;
    LMPlayerLayout layout = LMPlayerLayoutMake(width, height);
    _lyricsTable.frame = self.view.bounds;
    _artwork.frame = LMNowRect(layout.cover);
    _caption.frame = LMNowRect(layout.title);
    _artistLabel.frame = LMNowRect(layout.artist);
    _position.frame = LMNowRect(layout.progress);
    _positionLabel.frame = LMNowRect(layout.time);
    _audioIndicator.frame = LMNowRect(layout.loading);
    _positionLabel.textAlignment = NSTextAlignmentCenter;
    _repeatButton.frame = LMNowRect(layout.repeat);
    [LMVisualAssets alignNativeSizeButton:_repeatButton centerX:22];
    _waveButton.frame = LMNowRect(layout.wave);
    _status.frame = LMNowRect(layout.status);
    CGFloat lyricsY = layout.contentHeight;
    UIView *metadata = _lyricsTable.tableHeaderView;
    if (metadata.frame.size.width != width || metadata.frame.size.height != lyricsY) {
        metadata.frame = CGRectMake(0, 0, width, lyricsY);
        _lyricsTable.tableHeaderView = metadata;
    }
}
- (void)updateRepeatButton {
    NSInteger mode = [[NSUserDefaults standardUserDefaults] integerForKey:@"repeatMode"];
    if (mode < 0 || mode > 2) mode = 0;
    NSString *asset = [[NSArray arrayWithObjects:@"player_repeat_off", @"player_repeat_track", @"player_repeat_on", nil] objectAtIndex:mode];
    [_repeatButton setImage:[LMVisualAssets image:asset] forState:UIControlStateNormal];
    _repeatButton.accessibilityLabel = @"Repeat";
    _repeatButton.accessibilityValue = [[NSArray arrayWithObjects:@"Off", @"One", @"All", nil] objectAtIndex:mode];
}
- (void)toggleRepeat {
    NSUserDefaults *settings = [NSUserDefaults standardUserDefaults];
    NSInteger mode = [settings integerForKey:@"repeatMode"];
    if (mode < 0 || mode > 2) mode = 0;
    [settings setInteger:(mode + 1) % 3 forKey:@"repeatMode"];
    [[NSNotificationCenter defaultCenter] postNotificationName:@"LMQueueOptionsChanged" object:self];
}
- (void)repeatChanged:(NSNotification *)notification {
    if (![NSThread isMainThread]) { [self performSelectorOnMainThread:@selector(repeatChanged:) withObject:notification waitUntilDone:NO]; return; }
    [self updateRepeatButton];
}
- (void)startWave { [_actions startWaveFromTrack:_track]; }
- (void)openArtist { [_actions showArtistsForTrack:_track]; }
- (void)trackChanged:(NSNotification *)notification {
    id track = notification.object;
    if (![track isKindOfClass:[NSDictionary class]]) { _audioLoading = NO; [_audioIndicator stopAnimating]; return; }
    _artworkFlipRight = [[notification.userInfo objectForKey:@"artworkFlipRight"] boolValue];
    NSString *state = [notification.userInfo objectForKey:@"playbackState"];
    _audioLoading = [state isEqual:@"preparing"] || [state isEqual:@"buffering"];
    id position = [notification.userInfo objectForKey:@"position"];
    if ([position isKindOfClass:[NSNumber class]] && isfinite([position doubleValue]) && [position doubleValue] >= 0) _initialPlaybackPosition = [position doubleValue];
    if (_audioLoading) [_audioIndicator startAnimating]; else [_audioIndicator stopAnimating];
    if (_contentLoaded && [_track isEqual:track]) { if (![_artworkLoader isLoading]) [self loadArtwork]; [self updateLikeButton]; [self updatePosition:CMTimeGetSeconds(_player.currentTime)]; return; }
    [_track release]; _track = [track copy];
    _seeking = NO;
    if ([self isViewLoaded]) [self loadContent];
    [self updatePosition:CMTimeGetSeconds(_player.currentTime)];
    if (_visible) { [_actions refreshLikeState]; [self updateLikeButton]; }
}
- (void)loadContent {
    _contentLoaded = YES;
    NSUInteger generation = ++_generation;
    [_lyricsRequest cancel]; [_lyricsRequest release]; _lyricsRequest = nil;
    _highlightedLine = -1; _following = NO;
    [_lines release]; _lines = nil;
    [_lyricsTable setContentOffset:CGPointZero animated:NO];
    [_lyricsTable reloadData];
    _caption.text = LMNowText([_track objectForKey:@"title"]);
    NSMutableArray *names = [NSMutableArray array];
    BOOL canOpen = NO;
    id artists = [_track objectForKey:@"artists"];
    if ([artists isKindOfClass:[NSArray class]]) for (id artist in artists) {
        if (![artist isKindOfClass:[NSDictionary class]]) continue;
        NSString *name = LMNowText([artist objectForKey:@"name"]);
        if ([name length]) [names addObject:name];
        id artistID = [artist objectForKey:@"id"];
        if (([artistID isKindOfClass:[NSString class]] && [artistID length]) || [artistID isKindOfClass:[NSNumber class]]) canOpen = YES;
    }
    _artistLabel.text = [names count] ? [names componentsJoinedByString:@", "] : LMNowText([_track objectForKey:@"artist"]);
    _artistLabel.userInteractionEnabled = canOpen && _actions;
    _artistLabel.textColor = _artistLabel.userInteractionEnabled ? [UIColor colorWithRed:0 green:0.4 blue:0.9 alpha:1] : [UIColor darkGrayColor];
    _artistLabel.accessibilityTraits = _artistLabel.userInteractionEnabled ? UIAccessibilityTraitButton : UIAccessibilityTraitStaticText;
    _status.text = @"Loading lyrics…";
    id rawID = [_track objectForKey:@"id"];
    NSString *trackID = [rawID isKindOfClass:[NSString class]] ? rawID : ([rawID isKindOfClass:[NSNumber class]] ? [rawID stringValue] : nil);
    if ([trackID length]) {
    __block BOOL completed = NO;
    LMContentRequest *request = [[LMContentClient sharedClient] lyricsForTrack:_track completion:^(id result, NSError *error) {
        completed = YES;
        if (generation != _generation) return;
        [_lyricsRequest release]; _lyricsRequest = nil;
        if (error) { _status.text = [error localizedDescription]; return; }
        id lines = [result isKindOfClass:[NSDictionary class]] ? [result objectForKey:@"lines"] : nil;
        [_lines release]; _lines = [lines isKindOfClass:[NSArray class]] ? [lines copy] : nil;
        NSString *plain = [result isKindOfClass:[NSDictionary class]] ? LMNowText([result objectForKey:@"text"]) : @"";
        if (![_lines count] && [plain length]) {
            NSMutableArray *rows = [NSMutableArray array];
            for (NSString *line in [plain componentsSeparatedByString:@"\n"]) [rows addObject:[NSDictionary dictionaryWithObjectsAndKeys:line, @"text", [NSNumber numberWithInt:-1], @"time", nil]];
            [_lines release]; _lines = [rows copy];
            _status.text = @"Plain lyrics without timestamps.";
        } else _status.text = [_lines count] ? @"Tap a timed line to seek." : @"Lyrics not found.";
        [_lyricsTable reloadData];
    }];
    if (!completed && generation == _generation) _lyricsRequest = [request retain];
    }
    [self loadArtwork];
}
- (void)displayArtwork:(UIImage *)image URI:(NSString *)uri trackID:(NSString *)trackID flipRight:(BOOL)flipRight {
    BOOL animate = _displayedArtworkURI && uri && (![_displayedArtworkURI isEqual:uri] || ![_displayedArtworkTrackID isEqual:trackID]) && _visible &&
        [UIApplication sharedApplication].applicationState == UIApplicationStateActive;
    [_displayedArtworkURI release]; _displayedArtworkURI = [uri copy];
    [_displayedArtworkTrackID release]; _displayedArtworkTrackID = [trackID copy];
    if (animate) [UIView transitionWithView:_artwork duration:0.35
        options:(flipRight ? UIViewAnimationOptionTransitionFlipFromLeft : UIViewAnimationOptionTransitionFlipFromRight) | UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowAnimatedContent
        animations:^{ _artwork.image = image; } completion:nil];
    else _artwork.image = image;
}
- (void)loadArtwork {
    NSUInteger generation = _generation;
    NSString *uri = LMNowText([_track objectForKey:@"coverUri"]);
    id albums = [_track objectForKey:@"albums"];
    if (![uri length] && [albums isKindOfClass:[NSArray class]] && [albums count] && [[albums objectAtIndex:0] isKindOfClass:[NSDictionary class]]) uri = LMNowText([[albums objectAtIndex:0] objectForKey:@"coverUri"]);
    if (!_artworkLoader) _artworkLoader = [[LMArtworkLoader alloc] initWithClient:[LMContentClient sharedClient]];
    NSString *key = [[LMContentParser coverURLForURI:uri error:NULL] absoluteString];
    NSString *trackID = [LMPlaybackQueue canonicalTrackID:_track];
    if (key && [_displayedArtworkURI isEqual:key] && [_displayedArtworkTrackID isEqual:trackID] && _artwork.image) return;
    BOOL flipRight = _artworkFlipRight;
    [_artworkLoader loadURI:uri completion:^(id data, NSError *error) {
        if (generation != _generation) return;
        if (error || ![data isKindOfClass:[NSData class]]) { [self displayArtwork:[UIImage imageNamed:@"Assets/cover_placeholder"] URI:nil trackID:nil flipRight:NO]; return; }
        CGImageSourceRef source = CGImageSourceCreateWithData((CFDataRef)data, NULL);
        if (source) {
            NSDictionary *options = [NSDictionary dictionaryWithObjectsAndKeys:
                (id)kCFBooleanTrue, (id)kCGImageSourceCreateThumbnailFromImageAlways,
                (id)kCFBooleanTrue, (id)kCGImageSourceCreateThumbnailWithTransform,
                [NSNumber numberWithInt:288], (id)kCGImageSourceThumbnailMaxPixelSize, nil];
            CGImageRef image = CGImageSourceCreateThumbnailAtIndex(source, 0, (CFDictionaryRef)options);
            if (image) { [self displayArtwork:[UIImage imageWithCGImage:image] URI:key trackID:trackID flipRight:flipRight]; CGImageRelease(image); }
            CFRelease(source);
        }
        if (_artwork.image) {
            MPMediaItemArtwork *artwork = [[[MPMediaItemArtwork alloc] initWithImage:_artwork.image] autorelease];
            NSMutableDictionary *info = [NSMutableDictionary dictionaryWithDictionary:[MPNowPlayingInfoCenter defaultCenter].nowPlayingInfo ?: [NSDictionary dictionary]];
            [info setObject:artwork forKey:MPMediaItemPropertyArtwork];
            [MPNowPlayingInfoCenter defaultCenter].nowPlayingInfo = info;
        }
    }];
}
- (void)artworkWillResignActive:(NSNotification *)notification { [_artworkLoader cancel]; }
- (void)artworkDidBecomeActive:(NSNotification *)notification { if (_visible) [self loadArtwork]; }
- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    [self becomeFirstResponder];
    _visible = YES;
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(artworkWillResignActive:) name:UIApplicationWillResignActiveNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(artworkDidBecomeActive:) name:UIApplicationDidBecomeActiveNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(repeatChanged:) name:@"LMQueueOptionsChanged" object:nil];
    [self updateRepeatButton];
    if (_actions) [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(likeStateChanged:) name:@"LMLikeStateChanged" object:_actions];
    [_actions refreshLikeState];
    [self updateLikeButton];
    [self updatePosition:CMTimeGetSeconds(_player.currentTime)];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(trackChanged:) name:@"LMNowPlayingChanged" object:nil];
    [[NSNotificationCenter defaultCenter] postNotificationName:@"LMRequestNowPlaying" object:self];
    if (!_timeObserver) {
        _timeObserver = [[_player addPeriodicTimeObserverForInterval:CMTimeMake(1, 4) queue:dispatch_get_main_queue() usingBlock:^(CMTime time) { [self updatePosition:CMTimeGetSeconds(time)]; }] retain];
    }
}
- (void)viewWillDisappear:(BOOL)animated {
    _visible = NO;
    [_audioIndicator stopAnimating];
    if (_lyricsRequest) _contentLoaded = NO;
    [_lyricsRequest cancel]; [_lyricsRequest release]; _lyricsRequest = nil;
    [_artworkLoader cancel];
    [[NSNotificationCenter defaultCenter] removeObserver:self name:UIApplicationWillResignActiveNotification object:nil];
    [[NSNotificationCenter defaultCenter] removeObserver:self name:UIApplicationDidBecomeActiveNotification object:nil];
    [[NSNotificationCenter defaultCenter] removeObserver:self name:@"LMQueueOptionsChanged" object:nil];
    if (_actions) [[NSNotificationCenter defaultCenter] removeObserver:self name:@"LMLikeStateChanged" object:_actions];
    ++_generation;
    [[NSNotificationCenter defaultCenter] removeObserver:self name:@"LMNowPlayingChanged" object:nil];
    [self removeTimer];
    [super viewWillDisappear:animated];
}
- (void)removeTimer {
    if (_timeObserver) { [_player removeTimeObserver:_timeObserver]; [_timeObserver release]; _timeObserver = nil; }
}
- (void)follow { _following = YES; _highlightedLine = -2; [self updatePosition:CMTimeGetSeconds(_player.currentTime)]; }
- (void)scrubBegin { _seeking = YES; }
- (void)scrubCancel { _seeking = NO; }
- (void)scrubEnd { _seeking = NO; if (!_audioLoading && _player.currentItem.status == AVPlayerItemStatusReadyToPlay) [_player seekToTime:CMTimeMakeWithSeconds(_position.value, 600)]; }
- (void)updatePosition:(double)seconds {
    AVPlayerItem *item = _player.currentItem;
    if (!item || _audioLoading) seconds = _initialPlaybackPosition;
    if (!isfinite(seconds)) return;
    double duration = item ? CMTimeGetSeconds(item.duration) : NAN;
    _position.enabled = !_audioLoading && item.status == AVPlayerItemStatusReadyToPlay && isfinite(duration) && duration > 0;
    if (_position.enabled) _position.maximumValue = (float)duration;
    if (!_seeking) _position.value = (float)seconds;
    double total = duration;
    id metadataDuration = [_track objectForKey:@"durationMs"];
    if ((!isfinite(total) || total <= 0) && [metadataDuration isKindOfClass:[NSNumber class]] && [metadataDuration doubleValue] > 0) total = [metadataDuration doubleValue] / 1000.0;
    _positionLabel.text = [NSString stringWithFormat:@"%@ / %@", LMNowTime(MAX(0, seconds)), isfinite(total) && total > 0 ? LMNowTime(total) : @"–:––"];
    NSInteger current = -1;
    for (NSUInteger i = 0; i < [_lines count]; i++) {
        id time = [[_lines objectAtIndex:i] objectForKey:@"time"];
        if ([time isKindOfClass:[NSNumber class]] && [time doubleValue] >= 0 && [time doubleValue] <= seconds) current = (NSInteger)i;
    }
    if (current == _highlightedLine) return;
    _highlightedLine = current;
    [_lyricsTable reloadData];
    if (_following && current >= 0) [_lyricsTable scrollToRowAtIndexPath:[NSIndexPath indexPathForRow:current inSection:0] atScrollPosition:UITableViewScrollPositionMiddle animated:YES];
}
- (void)scrollViewWillBeginDragging:(UIScrollView *)scrollView { _following = NO; }
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section { return [_lines count]; }
- (CGFloat)tableView:(UITableView *)tableView heightForRowAtIndexPath:(NSIndexPath *)indexPath {
    NSString *text = LMNowText([[_lines objectAtIndex:indexPath.row] objectForKey:@"text"]);
    CGSize size = [text sizeWithFont:[UIFont systemFontOfSize:16] constrainedToSize:CGSizeMake(MAX(80, tableView.bounds.size.width - 32), 1000) lineBreakMode:NSLineBreakByWordWrapping];
    return MAX(44, size.height + 16);
}
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"Lyric"];
    if (!cell) cell = [[[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"Lyric"] autorelease];
    cell.textLabel.numberOfLines = 0; cell.textLabel.font = [UIFont systemFontOfSize:16];
    cell.textLabel.text = LMNowText([[_lines objectAtIndex:indexPath.row] objectForKey:@"text"]);
    cell.textLabel.textColor = indexPath.row == _highlightedLine ? [UIColor colorWithRed:0 green:0.45 blue:0.5 alpha:1] : [UIColor blackColor];
    return cell;
}
- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.row < 0 || (NSUInteger)indexPath.row >= _lines.count) { [tableView deselectRowAtIndexPath:indexPath animated:NO]; return; }
    id time = [[_lines objectAtIndex:indexPath.row] objectForKey:@"time"];
    if (!_audioLoading && _player.currentItem && _player.currentItem.status == AVPlayerItemStatusReadyToPlay && [time isKindOfClass:[NSNumber class]] && [time doubleValue] >= 0) [_player seekToTime:CMTimeMakeWithSeconds([time doubleValue], 600)];
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
}
- (void)dealloc {
    [_lyricsRequest cancel]; [_lyricsRequest release]; [_audioIndicator release];
    [_artworkLoader cancel]; [_artworkLoader release];
    [_displayedArtworkURI release]; [_displayedArtworkTrackID release]; [_waveButton release];
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [self removeTimer];
    _lyricsTable.delegate = nil; _lyricsTable.dataSource = nil;
    [_player release]; [_track release]; [_artwork release]; [_caption release]; [_artistLabel release];
    [_status release]; [_lyricsTable release]; [_lines release];
    [_position release]; [_positionLabel release]; [_repeatButton release]; [_likeButton release];
    [super dealloc];
}
@end
