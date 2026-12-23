#import "LMNowPlayingController.h"
#import "LMContentClient.h"
#import "LMArtworkLoader.h"
#import "LMAudioCoordinator.h"
#import "LMVisualAssets.h"
#import <CoreMedia/CoreMedia.h>
#import <MediaPlayer/MediaPlayer.h>
#import <ImageIO/ImageIO.h>
#import <dispatch/dispatch.h>
#include <math.h>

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
    _positionLabel.font = [UIFont systemFontOfSize:12]; _positionLabel.text = @"0:00";
    _positionLabel.textAlignment = NSTextAlignmentCenter;
    _positionLabel.adjustsFontSizeToFitWidth = YES;
    [metadata addSubview:_positionLabel];
    _repeatButton = [[LMVisualAssets nativeSizeButtonWithAsset:@"player_repeat_off" label:@"Repeat" target:self action:@selector(toggleRepeat)] retain];
    [metadata addSubview:_repeatButton];
    [self updateRepeatButton];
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
    CGFloat cover = MIN(width - 32, MAX(160, height - 170));
    _lyricsTable.frame = self.view.bounds;
    _artwork.frame = CGRectMake((width - cover) / 2, 8, cover, cover);
    CGFloat y = cover + 12;
    _caption.frame = CGRectMake(8, y, width - 16, 40);
    _artistLabel.frame = CGRectMake(8, y + 40, width - 16, 44);
    _position.frame = CGRectMake(8, y + 88, width - 68, 24);
    _positionLabel.frame = CGRectMake(width - 52, y + 88, 44, 24);
    _positionLabel.textAlignment = NSTextAlignmentRight;
    _repeatButton.frame = CGRectMake(width - 52, y + 116, 44, 44);
    [self alignRepeatWithTime];
    _status.frame = CGRectMake(8, y + 164, width - 16, 32);
    CGFloat lyricsY = y + 200;
    UIView *metadata = _lyricsTable.tableHeaderView;
    if (metadata.frame.size.width != width || metadata.frame.size.height != lyricsY) {
        metadata.frame = CGRectMake(0, 0, width, lyricsY);
        _lyricsTable.tableHeaderView = metadata;
    }
}
- (void)alignRepeatWithTime {
    CGFloat textWidth = MIN(CGRectGetWidth(_positionLabel.bounds), ceil([_positionLabel.text sizeWithFont:_positionLabel.font].width));
    CGFloat textCenter = CGRectGetMaxX(_positionLabel.frame) - textWidth / 2;
    [LMVisualAssets alignNativeSizeButton:_repeatButton centerX:textCenter - CGRectGetMinX(_repeatButton.frame)];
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
- (void)openArtist { [_actions showArtistsForTrack:_track]; }
- (void)trackChanged:(NSNotification *)notification {
    id track = notification.object;
    if (![track isKindOfClass:[NSDictionary class]]) return;
    [_track release]; _track = [track copy];
    if ([self isViewLoaded]) [self loadContent];
    if (_visible) { [_actions refreshLikeState]; [self updateLikeButton]; }
}
- (void)loadContent {
    NSUInteger generation = ++_generation;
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
    if ([trackID length]) [[LMContentClient sharedClient] lyricsForTrack:_track completion:^(id result, NSError *error) {
        if (generation != _generation) return;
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
    [self loadArtwork];
}
- (void)loadArtwork {
    NSUInteger generation = _generation;
    NSString *uri = LMNowText([_track objectForKey:@"coverUri"]);
    id albums = [_track objectForKey:@"albums"];
    if (![uri length] && [albums isKindOfClass:[NSArray class]] && [albums count] && [[albums objectAtIndex:0] isKindOfClass:[NSDictionary class]]) uri = LMNowText([[albums objectAtIndex:0] objectForKey:@"coverUri"]);
    if (!_artworkLoader) _artworkLoader = [[LMArtworkLoader alloc] initWithClient:[LMContentClient sharedClient]];
    NSString *key = [[LMContentParser coverURLForURI:uri error:NULL] absoluteString];
    if (!key || ![_artworkLoader.URI isEqual:key]) _artwork.image = [UIImage imageNamed:@"Assets/cover_placeholder"];
    [_artworkLoader loadURI:uri completion:^(id data, NSError *error) {
        if (generation != _generation || error || ![data isKindOfClass:[NSData class]]) return;
        CGImageSourceRef source = CGImageSourceCreateWithData((CFDataRef)data, NULL);
        if (source) {
            NSDictionary *options = [NSDictionary dictionaryWithObjectsAndKeys:
                (id)kCFBooleanTrue, (id)kCGImageSourceCreateThumbnailFromImageAlways,
                (id)kCFBooleanTrue, (id)kCGImageSourceCreateThumbnailWithTransform,
                [NSNumber numberWithInt:288], (id)kCGImageSourceThumbnailMaxPixelSize, nil];
            CGImageRef image = CGImageSourceCreateThumbnailAtIndex(source, 0, (CFDictionaryRef)options);
            if (image) { _artwork.image = [UIImage imageWithCGImage:image]; CGImageRelease(image); }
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
- (void)scrubEnd { _seeking = NO; [_player seekToTime:CMTimeMakeWithSeconds(_position.value, 600)]; }
- (void)updatePosition:(double)seconds {
    AVPlayerItem *item = _player.currentItem;
    if (!item) seconds = _initialPlaybackPosition;
    if (!isfinite(seconds)) return;
    double duration = item ? CMTimeGetSeconds(item.duration) : NAN;
    _position.enabled = isfinite(duration) && duration > 0;
    if (_position.enabled) _position.maximumValue = (float)duration;
    if (!_seeking) _position.value = (float)seconds;
    NSInteger whole = MAX(0, (NSInteger)seconds);
    _positionLabel.text = [NSString stringWithFormat:@"%ld:%02ld", (long)(whole / 60), (long)(whole % 60)];
    [self alignRepeatWithTime];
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
    id time = [[_lines objectAtIndex:indexPath.row] objectForKey:@"time"];
    if ([time isKindOfClass:[NSNumber class]] && [time doubleValue] >= 0) [_player seekToTime:CMTimeMakeWithSeconds([time doubleValue], 600)];
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
}
- (void)dealloc {
    [_artworkLoader cancel]; [_artworkLoader release];
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [self removeTimer];
    _lyricsTable.delegate = nil; _lyricsTable.dataSource = nil;
    [_player release]; [_track release]; [_artwork release]; [_caption release]; [_artistLabel release];
    [_status release]; [_lyricsTable release]; [_lines release];
    [_position release]; [_positionLabel release]; [_repeatButton release]; [_likeButton release];
    [super dealloc];
}
@end
