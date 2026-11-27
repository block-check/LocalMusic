#import "LMNowPlayingController.h"
#import "LMContentClient.h"
#import "LMAudioCoordinator.h"
#import <CoreMedia/CoreMedia.h>
#import <MediaPlayer/MediaPlayer.h>
#import <ImageIO/ImageIO.h>
#import <dispatch/dispatch.h>
#include <math.h>

static NSString *LMNowText(id value) { return [value isKindOfClass:[NSString class]] ? value : @""; }

@implementation LMNowPlayingController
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
        _highlightedLine = -1; _following = YES;
    }
    return self;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"Now Playing";
    self.view.backgroundColor = [UIColor whiteColor];
    _artwork = [[UIImageView alloc] initWithFrame:CGRectMake(8, 8, 112, 112)];
    _artwork.contentMode = UIViewContentModeScaleAspectFit;
    _artwork.image = [UIImage imageNamed:@"Assets/cover_placeholder"];
    _artwork.backgroundColor = [UIColor colorWithWhite:0.92 alpha:1];
    [self.view addSubview:_artwork];
    _caption = [[UILabel alloc] initWithFrame:CGRectMake(128, 8, 184, 72)];
    _caption.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    _caption.font = [UIFont boldSystemFontOfSize:16]; _caption.numberOfLines = 3;
    [self.view addSubview:_caption];
    _status = [[UILabel alloc] initWithFrame:CGRectMake(128, 80, 184, 40)];
    _status.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    _status.font = [UIFont systemFontOfSize:12]; _status.numberOfLines = 3;
    [self.view addSubview:_status];
    _position = [[UISlider alloc] initWithFrame:CGRectMake(8, 128, 232, 24)];
    _position.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    _position.enabled = NO;
    [_position addTarget:self action:@selector(scrubBegin) forControlEvents:UIControlEventTouchDown];
    [_position addTarget:self action:@selector(scrubEnd) forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside];
    [_position addTarget:self action:@selector(scrubCancel) forControlEvents:UIControlEventTouchCancel];
    [self.view addSubview:_position];
    _positionLabel = [[UILabel alloc] initWithFrame:CGRectMake(248, 128, 64, 24)];
    _positionLabel.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin;
    _positionLabel.font = [UIFont systemFontOfSize:12]; _positionLabel.text = @"0:00";
    [self.view addSubview:_positionLabel];
    _lyricsTable = [[UITableView alloc] initWithFrame:CGRectMake(0, 160, self.view.bounds.size.width, MAX(0, self.view.bounds.size.height - 160)) style:UITableViewStylePlain];
    _lyricsTable.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    _lyricsTable.delegate = self; _lyricsTable.dataSource = self;
    [self.view addSubview:_lyricsTable];
    UIBarButtonItem *follow = [[[UIBarButtonItem alloc] initWithTitle:@"Follow" style:UIBarButtonItemStyleBordered target:self action:@selector(follow)] autorelease];
    _likeButton = [[UIBarButtonItem alloc] initWithTitle:@"Like" style:UIBarButtonItemStyleBordered target:self action:@selector(toggleLike)];
    self.navigationItem.rightBarButtonItems = [NSArray arrayWithObjects:_likeButton, follow, nil];
    [self updateLikeButton];
}
- (void)trackChanged:(NSNotification *)notification {
    id track = notification.object;
    if (![track isKindOfClass:[NSDictionary class]]) return;
    [_track release]; _track = [track copy];
    if ([self isViewLoaded]) [self loadContent];
    if (_visible) { [_actions refreshLikeState]; [self updateLikeButton]; }
}
- (void)loadContent {
    NSUInteger generation = ++_generation;
    _highlightedLine = -1; _following = YES;
    [_lines release]; _lines = nil;
    [_lyricsTable reloadData]; _artwork.image = [UIImage imageNamed:@"Assets/cover_placeholder"];
    _caption.text = LMNowText([_track objectForKey:@"title"]);
    _status.text = @"Loading lyrics…";
    id rawID = [_track objectForKey:@"id"];
    NSString *trackID = [rawID isKindOfClass:[NSString class]] ? rawID : ([rawID isKindOfClass:[NSNumber class]] ? [rawID stringValue] : nil);
    if ([trackID length]) [[LMContentClient sharedClient] lyricsForTrackID:trackID completion:^(id result, NSError *error) {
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
    NSString *uri = LMNowText([_track objectForKey:@"coverUri"]);
    id albums = [_track objectForKey:@"albums"];
    if (![uri length] && [albums isKindOfClass:[NSArray class]] && [albums count] && [[albums objectAtIndex:0] isKindOfClass:[NSDictionary class]]) uri = LMNowText([[albums objectAtIndex:0] objectForKey:@"coverUri"]);
    if ([uri length]) [[LMContentClient sharedClient] coverForURI:uri completion:^(id data, NSError *error) {
        if (generation != _generation || error || ![data isKindOfClass:[NSData class]]) return;
        CGImageSourceRef source = CGImageSourceCreateWithData((CFDataRef)data, NULL);
        if (source) {
            NSDictionary *options = [NSDictionary dictionaryWithObjectsAndKeys:
                (id)kCFBooleanTrue, (id)kCGImageSourceCreateThumbnailFromImageAlways,
                (id)kCFBooleanTrue, (id)kCGImageSourceCreateThumbnailWithTransform,
                [NSNumber numberWithInt:200], (id)kCGImageSourceThumbnailMaxPixelSize, nil];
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
- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    [self becomeFirstResponder];
    _visible = YES;
    if (_actions) [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(likeStateChanged:) name:@"LMLikeStateChanged" object:_actions];
    [_actions refreshLikeState];
    [self updateLikeButton];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(trackChanged:) name:@"LMNowPlayingChanged" object:nil];
    [[NSNotificationCenter defaultCenter] postNotificationName:@"LMRequestNowPlaying" object:self];
    if (!_timeObserver) {
        _timeObserver = [[_player addPeriodicTimeObserverForInterval:CMTimeMake(1, 4) queue:dispatch_get_main_queue() usingBlock:^(CMTime time) { [self updatePosition:CMTimeGetSeconds(time)]; }] retain];
    }
}
- (void)viewWillDisappear:(BOOL)animated {
    _visible = NO;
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
    if (!isfinite(seconds)) return;
    AVPlayerItem *item = _player.currentItem;
    double duration = item ? CMTimeGetSeconds(item.duration) : NAN;
    _position.enabled = isfinite(duration) && duration > 0;
    if (_position.enabled) _position.maximumValue = (float)duration;
    if (!_seeking) _position.value = (float)seconds;
    NSInteger whole = MAX(0, (NSInteger)seconds);
    _positionLabel.text = [NSString stringWithFormat:@"%ld:%02ld", (long)(whole / 60), (long)(whole % 60)];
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
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [self removeTimer];
    _lyricsTable.delegate = nil; _lyricsTable.dataSource = nil;
    [_player release]; [_track release]; [_artwork release]; [_caption release];
    [_status release]; [_lyricsTable release]; [_lines release];
    [_position release]; [_positionLabel release]; [_likeButton release];
    [super dealloc];
}
@end
