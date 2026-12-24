#import "LMOnlineController.h"
#import "LMAPIClient.h"
#import "LMCredentials.h"
#import "LMFileDownload.h"
#import "LMStreamProxy.h"
#import "LMNowPlayingController.h"
#import "LMCatalogClient.h"
#import "LMPlaybackQueue.h"
#import "LMAudioCoordinator.h"
#import "LMVisualAssets.h"
#import "LMLoginController.h"
#import "LMOAuthClient.h"
#import "LMDiagnosticsController.h"
#import "LMDiagnosticReport.h"
#import "LMContentClient.h"
#import "LMPlaybackSession.h"
#import "LMDiskCache.h"
#import "LMTrackPrefetcher.h"
#import "LMLikedTracks.h"
#include <math.h>
#import <MediaPlayer/MediaPlayer.h>
#import <dispatch/dispatch.h>

static NSString *LMText(id value) {
    return [value isKindOfClass:[NSString class]] ? value : ([value isKindOfClass:[NSNumber class]] ? [value stringValue] : @"");
}

static NSString *LMAccountCaptionText(id value) {
    if (![value isKindOfClass:[NSString class]]) return nil;
    NSString *text = [value stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    return [text length] && [text length] <= 128 ? text : nil;
}

@implementation LMOnlineController
- (void)viewDidLoad {
    [super viewDidLoad];
    [[NSUserDefaults standardUserDefaults] registerDefaults:[NSDictionary dictionaryWithObjectsAndKeys:
        @128, @"LMCacheLimitMB", [NSNumber numberWithBool:YES], @"LMPrefetchNext", [NSNumber numberWithBool:NO], @"LMClearCache", nil]];
    [self applyCacheSettings:nil];
    self.title = @"Yandex Music";
    _queueIndex = -1;
    _results = [[NSArray alloc] init];
    _search = [[UISearchBar alloc] initWithFrame:CGRectMake(0, 0, 320, 44)];
    _search.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    _search.placeholder = @"Search tracks";
    _search.delegate = self;
    UIView *header = [[[UIView alloc] initWithFrame:CGRectMake(0, 0, 320, 80)] autorelease];
    header.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    [header addSubview:_search];
    _scope = [[UISegmentedControl alloc] initWithItems:[NSArray arrayWithObjects:@"Tracks", @"Artists", @"Albums", @"Playlists", nil]];
    _scope.frame = CGRectMake(4, 46, 312, 30);
    _scope.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    _scope.selectedSegmentIndex = 0;
    _scope.segmentedControlStyle = UISegmentedControlStyleBar;
    _scope.enabled = NO;
    _scope.accessibilityLabel = @"Search Type";
    [_scope addTarget:self action:@selector(scopeChanged) forControlEvents:UIControlEventValueChanged];
    [header addSubview:_scope];
    self.tableView.tableHeaderView = header;
    [self setSearchTypesVisible:NO];
    _message = [[UILabel alloc] initWithFrame:CGRectMake(8, 0, 304, 110)];
    _message.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    _message.numberOfLines = 5;
    _message.font = [UIFont systemFontOfSize:14];
    _message.textAlignment = NSTextAlignmentCenter;
    _message.text = @"Tap Account, then Sign In with Yandex.\nConfirm the code on a Mac or another device.";
    UIView *footer = [[[UIView alloc] initWithFrame:CGRectMake(0, 0, 320, 150)] autorelease];
    footer.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    [footer addSubview:_message];
    _moreLikedButton = [[UIButton buttonWithType:UIButtonTypeRoundedRect] retain];
    _moreLikedButton.frame = CGRectMake(8, 114, 304, 32);
    _moreLikedButton.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    [_moreLikedButton setTitle:@"Load More Liked Tracks" forState:UIControlStateNormal];
    [_moreLikedButton addTarget:self action:@selector(moreLiked) forControlEvents:UIControlEventTouchUpInside];
    _moreLikedButton.hidden = YES;
    [footer addSubview:_moreLikedButton];
    self.tableView.tableFooterView = footer;
    UITapGestureRecognizer *dismissKeyboard = [[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(dismissKeyboard)] autorelease];
    dismissKeyboard.cancelsTouchesInView = NO;
    dismissKeyboard.delaysTouchesBegan = NO;
    dismissKeyboard.delaysTouchesEnded = NO;
    dismissKeyboard.delegate = self;
    [self.view addGestureRecognizer:dismissKeyboard];
    self.navigationItem.rightBarButtonItem = [[[UIBarButtonItem alloc] initWithTitle:@"Account" style:UIBarButtonItemStyleBordered target:self action:@selector(account)] autorelease];
    self.navigationItem.leftBarButtonItem = [[[UIBarButtonItem alloc] initWithTitle:@"Collection" style:UIBarButtonItemStyleBordered target:self action:@selector(libraryActions)] autorelease];
    _playButton = [[LMVisualAssets playPauseButtonWithTarget:self action:@selector(togglePlay)] retain];
    _shuffleButton = [[UIBarButtonItem alloc] initWithTitle:@"Shuffle" style:UIBarButtonItemStyleBordered target:self action:@selector(toggleShuffle)];
    UIBarButtonItem *previous = [LMVisualAssets buttonWithAsset:@"player_prev" label:@"Previous Track" target:self action:@selector(previous)];
    UIBarButtonItem *next = [LMVisualAssets buttonWithAsset:@"player_next" label:@"Next Track" target:self action:@selector(next)];
    self.toolbarItems = [LMVisualAssets transportItemsWithPrevious:previous playPause:_playButton next:next playerTarget:self action:@selector(showNowPlaying) leadingItem:_shuffleButton];
    [self queueOptionsChanged:nil];
    [self.navigationController setToolbarHidden:NO];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(ended:) name:AVPlayerItemDidPlayToEndTimeNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(playbackStalled:) name:AVPlayerItemPlaybackStalledNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(otherPlayback:) name:@"LMLocalWillPlay" object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(interrupted:) name:AVAudioSessionInterruptionNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(routeChanged:) name:AVAudioSessionRouteChangeNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(publishCurrentTrack:) name:@"LMRequestNowPlaying" object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(queueOptionsChanged:) name:@"LMQueueOptionsChanged" object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(accountAuthorized:) name:@"LMAccountAuthorized" object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(deviceOrientationChanged:) name:UIDeviceOrientationDidChangeNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(deviceOrientationChanged:) name:UIApplicationDidBecomeActiveNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(applyCacheSettings:) name:UIApplicationDidBecomeActiveNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(playbackBecameActive:) name:UIApplicationDidBecomeActiveNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(playbackWillResignActive:) name:UIApplicationWillResignActiveNotification object:nil];
    _ownsOrientationNotifications = ![[UIDevice currentDevice] isGeneratingDeviceOrientationNotifications];
    if (_ownsOrientationNotifications) [[UIDevice currentDevice] beginGeneratingDeviceOrientationNotifications];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(persistSessionNotification:) name:UIApplicationDidEnterBackgroundNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(persistSessionNotification:) name:UIApplicationWillTerminateNotification object:nil];
    [self restorePlaybackSession];
    if ([[LMCredentials token] length]) [self loadAccountAndLikes:YES];
}
- (BOOL)canBecomeFirstResponder { return YES; }
- (NSUInteger)supportedInterfaceOrientations { return UIInterfaceOrientationMaskPortrait; }
- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    [self becomeFirstResponder];
    [self maybePresentLandscapePlayer];
}
- (void)deviceOrientationChanged:(NSNotification *)notification {
    UIDeviceOrientation orientation = [UIDevice currentDevice].orientation;
    if (orientation == UIDeviceOrientationPortrait) _landscapeSuppressed = NO;
    [self maybePresentLandscapePlayer];
}
- (void)maybePresentLandscapePlayer {
    UIDeviceOrientation orientation = [UIDevice currentDevice].orientation;
    if (!UIDeviceOrientationIsLandscape(orientation) || _landscapeSuppressed || _landscapeController ||
        !_currentTrack || !_player ||
        (!_player.currentItem && ![_selection.state isEqual:@"preparing"] && ![_selection.state isEqual:@"buffering"] &&
         ![self.navigationController.visibleViewController isKindOfClass:[LMNowPlayingController class]]) || _activeMenu ||
        [UIApplication sharedApplication].applicationState != UIApplicationStateActive) return;
    UINavigationController *navigation = self.navigationController;
    if (self.tabBarController && self.tabBarController.selectedViewController != navigation) return;
    UIViewController *visible = navigation.visibleViewController;
    if (!navigation.view.window || navigation.presentedViewController ||
        (visible != self && ![visible isKindOfClass:[LMNowPlayingController class]])) return;
    _landscapeController = [[LMLandscapePlayerController alloc] initWithPlayer:_player track:_currentTrack controls:self];
    _landscapeController.modalPresentationStyle = UIModalPresentationFullScreen;
    [navigation presentViewController:_landscapeController animated:YES completion:nil];
}
- (void)landscapePlayerPrevious:(LMLandscapePlayerController *)controller { [self previous]; }
- (void)landscapePlayerTogglePlay:(LMLandscapePlayerController *)controller { [self togglePlay]; }
- (void)landscapePlayerNext:(LMLandscapePlayerController *)controller { [self next]; }
- (void)landscapePlayerToggleShuffle:(LMLandscapePlayerController *)controller { [self toggleShuffle]; }
- (void)landscapePlayerToggleLike:(LMLandscapePlayerController *)controller { [self toggleLike]; }
- (BOOL)isShuffleEnabled { return [[NSUserDefaults standardUserDefaults] boolForKey:@"shuffle"]; }
- (void)landscapePlayerDidClose:(LMLandscapePlayerController *)controller manually:(BOOL)manual {
    if (controller != _landscapeController) return;
    _landscapeSuppressed = manual && UIDeviceOrientationIsLandscape([UIDevice currentDevice].orientation);
    _landscapeController.controls = nil;
    [_landscapeController release]; _landscapeController = nil;
}
- (void)viewWillDisappear:(BOOL)animated {
    [_search resignFirstResponder];
    [super viewWillDisappear:animated];
}
- (void)remoteControlReceivedWithEvent:(UIEvent *)event {
    [[LMAudioCoordinator sharedCoordinator] handleRemoteSubtype:(NSInteger)event.subtype];
}
- (void)handleRemoteSubtype:(NSInteger)subtype {
    if (subtype == UIEventSubtypeRemoteControlNextTrack) [self next];
    else if (subtype == UIEventSubtypeRemoteControlPreviousTrack) [self previous];
    else if (subtype == UIEventSubtypeRemoteControlPause) [self pauseOnline];
    else if (subtype == UIEventSubtypeRemoteControlPlay) [self resumeOnline];
    else if (subtype == UIEventSubtypeRemoteControlTogglePlayPause) [self togglePlay];
}
- (void)error:(NSError *)error {
    _message.text = error ? [error localizedDescription] : @"The request could not be completed.";
}
- (void)playbackError:(NSError *)error {
    [_selection transitionTo:@"failed" position:[self selectedPlaybackPosition] generation:_playGeneration];
    _playButton.title = @"Play";
    self.navigationItem.prompt = nil;
    [self error:error];
    NSString *message = error ? [NSString stringWithFormat:@"%@\n(%@: %ld)",
        [error localizedDescription], error.domain, (long)error.code] : @"The audio stream could not be started.";
    UIAlertView *alert = [[[UIAlertView alloc] initWithTitle:@"Playback Error" message:message
        delegate:nil cancelButtonTitle:@"OK" otherButtonTitles:nil] autorelease];
    [alert show];
}
- (void)applyCacheSettings:(NSNotification *)notification {
    (void)notification;
    NSUserDefaults *settings = [NSUserDefaults standardUserDefaults]; [settings synchronize];
    NSInteger megabytes = [settings integerForKey:@"LMCacheLimitMB"];
    if (megabytes != 0 && megabytes != 32 && megabytes != 64 && megabytes != 128 && megabytes != 256) megabytes = 128;
    BOOL clear = [settings boolForKey:@"LMClearCache"];
    [self cancelPendingPrefetch];
    NSUInteger configurationSerial = _prefetchScheduleSerial;
    if (clear) {
        [settings setBool:NO forKey:@"LMClearCache"]; [settings synchronize];
        [[LMContentClient sharedClient] purgePlayerCache];
    }
    static dispatch_queue_t maintenance;
    @synchronized([LMOnlineController class]) { if (!maintenance) maintenance = dispatch_queue_create("org.localmusic.cache-maintenance", NULL); }
    dispatch_async(maintenance, ^{
        NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
        LMDiskCache *cache = [LMDiskCache sharedCache];
        cache.byteLimit = (unsigned long long)megabytes * 1024 * 1024;
        if (clear) [cache clear];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (configurationSerial != _prefetchScheduleSerial) return;
            if (clear) _message.text = @"Cache cleared. The current playing file is released after playback.";
            else [self prefetchNextTrack];
        });
        [pool drain];
    });
}
- (void)clearMediaCache {
    [[NSUserDefaults standardUserDefaults] setBool:YES forKey:@"LMClearCache"];
    [self applyCacheSettings:nil];
}
- (void)cancelPendingPrefetch {
    ++_prefetchScheduleSerial;
    [[LMTrackPrefetcher sharedPrefetcher] cancel];
}
- (void)didReceiveMemoryWarning {
    [super didReceiveMemoryWarning];
    [self cancelPendingPrefetch];
}
- (void)prefetchNextTrack {
    if (_streamRequest || _player.currentItem.status != AVPlayerItemStatusReadyToPlay ||
        ![[NSUserDefaults standardUserDefaults] boolForKey:@"LMPrefetchNext"]) return;
    NSUInteger generation = _playGeneration, schedule = ++_prefetchScheduleSerial;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        if (generation != _playGeneration || schedule != _prefetchScheduleSerial || _streamRequest || _player.rate <= 0 ||
            _player.currentItem.status != AVPlayerItemStatusReadyToPlay ||
            ![[NSUserDefaults standardUserDefaults] boolForKey:@"LMPrefetchNext"]) return;
        NSInteger next = [LMLikedTracks peekNextIndexInQueue:_playbackQueue tracks:_queue allowedIDs:[self likedQueueMembership] automatically:YES];
        if (next >= 0 && next != _queueIndex && (NSUInteger)next < _queue.count)
            [[LMTrackPrefetcher sharedPrefetcher] prefetchTrack:[_queue objectAtIndex:(NSUInteger)next]];
        else [self cancelPendingPrefetch];
    });
}
- (void)releaseCachedAudio {
    if (_pinnedAudioKey) { [[LMDiskCache sharedCache] unpinKey:_pinnedAudioKey]; [_pinnedAudioKey release]; _pinnedAudioKey = nil; }
}
- (void)showTracks:(id)tracks {
    [self showItems:tracks kind:@"tracks"];
}
- (void)showItems:(id)tracks kind:(NSString *)kind {
    _showingWaveResults = NO;
    NSMutableArray *valid = [NSMutableArray array];
    if ([tracks isKindOfClass:[NSArray class]]) {
        for (id track in tracks) {
            if ([track isKindOfClass:[NSDictionary class]] && ([LMText([track objectForKey:@"id"]) length] || ([kind isEqualToString:@"playlists"] && [LMText([track objectForKey:@"kind"]) length]))) [valid addObject:track];
        }
    }
    [_results release]; _results = [valid copy];
    [_resultKind release]; _resultKind = [kind copy];
    _message.text = [_results count] ? [NSString stringWithFormat:@"Found: %lu", (unsigned long)[_results count]] : @"No results.";
    [self.tableView reloadData];
}
- (void)setSearchTypesVisible:(BOOL)visible {
    if (!visible) { _search.text = @""; _scope.enabled = NO; }
    _scope.hidden = !visible;
    UIView *header = self.tableView.tableHeaderView;
    CGFloat height = visible ? 80 : 44;
    if (header.frame.size.height != height) {
        CGRect frame = header.frame; frame.size.height = height; header.frame = frame;
        self.tableView.tableHeaderView = header;
    }
}
- (void)showArtistsForTrack:(NSDictionary *)track {
    NSMutableArray *artists = [NSMutableArray array];
    id raw = [track objectForKey:@"artists"];
    if ([raw isKindOfClass:[NSArray class]]) for (id artist in raw) {
        if ([artist isKindOfClass:[NSDictionary class]] && [LMText([artist objectForKey:@"id"]) length]) [artists addObject:artist];
    }
    if (![artists count]) return;
    _landscapeSuppressed = YES;
    if (_landscapeController) {
        LMLandscapePlayerController *controller = _landscapeController;
        [self.navigationController dismissViewControllerAnimated:YES completion:^{
            [self landscapePlayerDidClose:controller manually:YES];
            [self openArtists:artists];
        }];
    } else [self openArtists:artists];
}
- (void)openArtists:(NSArray *)artists {
    [self.navigationController popToViewController:self animated:YES];
    [self setSearchTypesVisible:NO];
    [self clearLikedPages];
    NSUInteger generation = ++_generation;
    if ([artists count] > 1) { [self showItems:artists kind:@"artists"]; return; }
    _message.text = @"Loading artist tracks…";
    [[LMCatalogClient sharedClient] artistTracksForID:LMText([[artists objectAtIndex:0] objectForKey:@"id"]) completion:^(id tracks, NSError *error) {
        if (generation != _generation) return;
        if (error) [self error:error]; else [self showTracks:tracks];
    }];
}
- (void)scopeChanged { [self dismissKeyboard]; if ([_search.text length]) [self searchBarSearchButtonClicked:_search]; }
- (void)searchBar:(UISearchBar *)searchBar textDidChange:(NSString *)searchText {
    _scope.enabled = [[searchText stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] length] > 0;
    [self setSearchTypesVisible:_scope.enabled];
}
- (void)clearLikedPages { ++_likedPageSerial; [_likedIDs release]; _likedIDs = nil; _likedCursor = 0; _loadingLikedPage = NO; _moreLikedButton.hidden = YES; _moreLikedButton.enabled = YES; }
- (void)dismissKeyboard { [self.view endEditing:YES]; }
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer shouldReceiveTouch:(UITouch *)touch {
    if (gestureRecognizer == _menuDismissTap) return ![touch.view isDescendantOfView:_activeMenu];
    return ![touch.view isDescendantOfView:_search];
}
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)otherGestureRecognizer {
    return YES;
}
- (void)scrollViewWillBeginDragging:(UIScrollView *)scrollView {
    [_search resignFirstResponder];
}
- (void)searchBarSearchButtonClicked:(UISearchBar *)searchBar {
    [searchBar resignFirstResponder];
    NSString *text = [searchBar.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (![text length]) return;
    [LMDiagnosticReport recordSearchPhase:@"ui-submit" bytes:0 items:0];
    [self setSearchTypesVisible:YES];
    [self clearLikedPages];
    NSUInteger generation = ++_generation;
    NSInteger scope = _scope.selectedSegmentIndex;
    if (scope < 0 || scope > 3) { scope = 0; _scope.selectedSegmentIndex = 0; }
    NSString *kind = [[NSArray arrayWithObjects:@"tracks", @"artists", @"albums", @"playlists", nil] objectAtIndex:scope];
    [LMDiagnosticReport recordSearchPhase:@"render-start" bytes:0 items:0];
    [self showItems:nil kind:kind];
    [LMDiagnosticReport recordSearchPhase:@"render-complete" bytes:0 items:0];
    _message.text = @"Searching…";
    [self.tableView setContentOffset:CGPointZero animated:NO];
    [[LMAPIClient sharedClient] searchText:text type:kind completion:^(id result, NSError *error) {
        if (generation != _generation) return;
        [LMDiagnosticReport recordSearchPhase:@"search-completion" bytes:0 items:0];
        if (error) { [LMDiagnosticReport recordSearchPhase:@"request-error" bytes:0 items:0]; [self error:error]; return; }
        id tracks = [result isKindOfClass:[NSDictionary class]] ? [result objectForKey:kind] : nil;
        id items = [tracks isKindOfClass:[NSDictionary class]] ? [tracks objectForKey:@"results"] : nil;
        NSUInteger count = [items isKindOfClass:[NSArray class]] ? [items count] : 0;
        [LMDiagnosticReport recordSearchPhase:@"render-start" bytes:0 items:count];
        [self showItems:items kind:kind];
        [LMDiagnosticReport recordSearchPhase:@"render-complete" bytes:0 items:[_results count]];
    }];
}
- (void)account {
    NSString *signIn = [[LMCredentials token] length] ? @"Switch Account" : @"Sign In with Yandex";
    UIActionSheet *menu = [[[UIActionSheet alloc] initWithTitle:(_accountCaption ?: @"Account") delegate:self cancelButtonTitle:nil destructiveButtonTitle:nil otherButtonTitles:signIn, @"Enter OAuth Token", @"Sign Out", @"Diagnostics", @"Clear Cache", nil] autorelease];
    menu.tag = 100; [self presentMenu:menu];
}
- (void)presentMenu:(UIActionSheet *)menu {
    if (_activeMenu) return;
    [self.view endEditing:YES];
    _activeMenu = [menu retain];
    UITabBar *tabBar = self.tabBarController.tabBar;
    if (tabBar.window && !tabBar.hidden) [menu showFromTabBar:tabBar];
    else [menu showInView:self.view.window ?: self.view];
}
- (void)didPresentActionSheet:(UIActionSheet *)actionSheet {
    if (actionSheet != _activeMenu) return;
    _menuDismissTap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(dismissMenu)];
    _menuDismissTap.cancelsTouchesInView = NO;
    _menuDismissTap.delaysTouchesBegan = NO;
    _menuDismissTap.delaysTouchesEnded = NO;
    _menuDismissTap.delegate = self;
    [actionSheet.window addGestureRecognizer:_menuDismissTap];
}
- (void)dismissMenu { [_activeMenu dismissWithClickedButtonIndex:-1 animated:YES]; }
- (void)manualToken {
    UIAlertView *alert = [[[UIAlertView alloc] initWithTitle:@"Yandex OAuth Token" message:@"Your token is stored in Keychain. Save an empty field to sign out and stop playback." delegate:self cancelButtonTitle:@"Cancel" otherButtonTitles:@"Save", nil] autorelease];
    alert.alertViewStyle = UIAlertViewStyleSecureTextInput;
    UITextField *field = [alert textFieldAtIndex:0];
    field.autocapitalizationType = UITextAutocapitalizationTypeNone;
    field.autocorrectionType = UITextAutocorrectionTypeNo;
    field.placeholder = @"Paste your token";
    [alert show];
}
- (void)alertView:(UIAlertView *)alertView clickedButtonAtIndex:(NSInteger)buttonIndex {
    if (buttonIndex == alertView.cancelButtonIndex) return;
    [self resetAccountState];
    NSString *token = [[[alertView textFieldAtIndex:0] text] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (![token length]) { [LMCredentials deleteToken]; _message.text = @"Signed out."; return; }
    NSError *storageError = nil;
    if (![LMCredentials setToken:token error:&storageError]) { [self error:storageError]; return; }
    [alertView textFieldAtIndex:0].text = @"";
    [self loadAccountAndLikes:YES];
}
- (void)resetAccountState {
    ++_foregroundRecoverySerial;
    _recovery = (LMPlaybackRecovery){0};
    [self cancelPendingPrefetch];
    [self invalidateWaveRequest];
    [LMPlaybackSession deleteFromDirectory:[LMPlaybackSession defaultDirectory] error:NULL];
    _resumePending = NO; _resumeSeekInFlight = NO; _resumePosition = 0;
    [_accountCaption release]; _accountCaption = nil;
    [[LMContentClient sharedClient] purgePlayerCache];
    ++_accountGeneration; ++_likeMutationGeneration;
    [_likeRequest cancel]; [_likeRequest release]; _likeRequest = nil;
    [_likedTrackIDs release]; _likedTrackIDs = nil; _loadingLikeState = NO;
    self.navigationItem.prompt = nil;
    ++_generation;
    [self clearLikedPages];
    ++_playGeneration;
    [_selection reset];
    [self cancelStreamRequest];
    _waveMode = NO;
    [_waveSeedTrackID release]; _waveSeedTrackID = nil;
    [_download cancel];
    [_player pause];
    [self stopObservingItem];
    [_player replaceCurrentItemWithPlayerItem:nil];
    [self releaseCachedAudio];
    [[LMDiskCache sharedCache] clear];
    if (_player) [[NSNotificationCenter defaultCenter] postNotificationName:@"LMNowPlayingChanged" object:nil userInfo:[NSDictionary dictionaryWithObjectsAndKeys:_player, @"player", [NSNumber numberWithBool:_artworkFlipRight], @"artworkFlipRight", nil]];
    [_proxy stop]; [_proxy release]; _proxy = nil;
    [_queue release]; _queue = nil; _queueIndex = -1;
    [_queueOrigin release]; _queueOrigin = nil;
    [_playbackQueue release]; _playbackQueue = nil;
    [_currentTrack release]; _currentTrack = nil;
    [_userID release]; _userID = nil;
    [MPNowPlayingInfoCenter defaultCenter].nowPlayingInfo = nil;
    [self showTracks:nil];
}
- (void)accountAuthorized:(NSNotification *)notification {
    [self resetAccountState];
    [self loadAccountAndLikes:YES];
}
- (void)loadAccountAndLikes:(BOOL)loadLikes {
    [self setSearchTypesVisible:NO];
    if (loadLikes) { [self clearLikedPages]; [self showTracks:nil]; }
    NSUInteger generation = ++_generation;
    _message.text = @"Checking account…";
    [[LMAPIClient sharedClient] accountStatusWithCompletion:^(id result, NSError *error) {
        if (generation != _generation) return;
        if (error) { [self error:error]; return; }
        id account = [result isKindOfClass:[NSDictionary class]] ? [result objectForKey:@"account"] : nil;
        [_userID release]; _userID = [LMText([account isKindOfClass:[NSDictionary class]] ? [account objectForKey:@"uid"] : nil) copy];
        [_accountCaption release]; _accountCaption = nil;
        if ([account isKindOfClass:[NSDictionary class]]) {
            NSString *name = LMAccountCaptionText([account objectForKey:@"displayName"]) ?: LMAccountCaptionText([account objectForKey:@"fullName"]);
            NSString *email = LMAccountCaptionText([account objectForKey:@"email"]);
            NSString *login = LMAccountCaptionText([account objectForKey:@"login"]);
            _accountCaption = [(name && email ? [NSString stringWithFormat:@"%@\n%@",name,email] : (name ?: email ?: login)) copy];
        }
        _message.text = [_userID length] ? @"Signed in. Search for music to get started." : @"Could not load your account.";
        if (loadLikes && [_userID length]) [self requestLikes:generation];
    }];
}
- (void)requestLikes:(NSUInteger)generation {
    NSUInteger likesVersion = _likeMutationGeneration;
    _message.text = @"Loading liked tracks…";
    [[LMAPIClient sharedClient] likedTracksForUserID:_userID completion:^(id result, NSError *error) {
        if (generation != _generation) return;
        if (error) { [self error:error]; return; }
        if (likesVersion != _likeMutationGeneration) { [self requestLikes:generation]; return; }
        id library = [result isKindOfClass:[NSDictionary class]] ? [result objectForKey:@"library"] : nil;
        id refs = [library isKindOfClass:[NSDictionary class]] ? [library objectForKey:@"tracks"] : nil;
        NSArray *ids = [LMLikedTracks trackIDsFromReferences:refs];
        if (!ids) { [self error:nil]; return; }
        [self applyLikedIDs:ids reloadList:YES];
    }];
}
- (void)liked { [self clearLikedPages]; [self loadAccountAndLikes:YES]; }
- (void)moreLiked {
    if (_loadingLikedPage || _likedCursor >= [_likedIDs count]) return;
    NSUInteger generation = _generation;
    NSUInteger ticket = ++_likedPageSerial, revision = _likeMutationGeneration;
    NSUInteger count = MIN((NSUInteger)100, [_likedIDs count] - _likedCursor);
    NSArray *ids = [_likedIDs subarrayWithRange:NSMakeRange(_likedCursor, count)];
    _loadingLikedPage = YES; _moreLikedButton.enabled = NO;
    _message.text = @"Loading more tracks…";
    [[LMAPIClient sharedClient] tracksForIDs:ids completion:^(id tracks, NSError *error) {
        if (generation != _generation || ticket != _likedPageSerial) return;
        _loadingLikedPage = NO; _moreLikedButton.enabled = YES;
        if (revision != _likeMutationGeneration) { [self moreLiked]; return; }
        if (error) { [self error:error]; _moreLikedButton.hidden = NO; return; }
        _likedCursor += count;
        NSArray *combined = [tracks isKindOfClass:[NSArray class]] ? [_results arrayByAddingObjectsFromArray:tracks] : _results;
        [self showTracks:[LMLikedTracks tracks:combined matchingIDs:_likedIDs]];
        _moreLikedButton.hidden = _likedCursor >= [_likedIDs count];
        _message.text = [NSString stringWithFormat:@"Loaded: %lu of %lu", (unsigned long)_likedCursor, (unsigned long)[_likedIDs count]];
    }];
}
- (void)libraryActions {
    UIActionSheet *menu = [[[UIActionSheet alloc] initWithTitle:@"Collection" delegate:self cancelButtonTitle:nil destructiveButtonTitle:nil otherButtonTitles:@"Liked Tracks", @"Liked Albums", @"Playlists", @"My Wave", nil] autorelease];
#if LM_ENABLE_LOCAL_LIBRARY
    [menu addButtonWithTitle:@"Save for Offline"];
#endif
    [self presentMenu:menu];
}
- (void)actionSheet:(UIActionSheet *)actionSheet didDismissWithButtonIndex:(NSInteger)buttonIndex {
    NSInteger menuTag = actionSheet.tag;
    NSInteger cancelIndex = actionSheet.cancelButtonIndex;
    if (actionSheet == _activeMenu) {
        [_menuDismissTap.view removeGestureRecognizer:_menuDismissTap];
        _menuDismissTap.delegate = nil;
        [_menuDismissTap release]; _menuDismissTap = nil;
        [_activeMenu release]; _activeMenu = nil;
    }
    if (buttonIndex < 0 || buttonIndex == cancelIndex) return;
    if (menuTag == 100) {
        if (buttonIndex == 0) {
            LMLoginController *login = [[[LMLoginController alloc] init] autorelease];
            [self.navigationController pushViewController:login animated:YES];
        } else if (buttonIndex == 1) [self manualToken];
        else if (buttonIndex == 2) { [[LMOAuthClient sharedClient] cancel]; [self resetAccountState]; [LMCredentials deleteToken]; _message.text = @"Signed out."; }
        else if (buttonIndex == 3) {
            LMDiagnosticsController *controller = [[[LMDiagnosticsController alloc] init] autorelease];
            [self.navigationController pushViewController:controller animated:YES];
        }
        else if (buttonIndex == 4) [self clearMediaCache];
        return;
    }
    if (buttonIndex == 0) [self liked];
    else if (buttonIndex == 1) [self likedAlbums];
    else if (buttonIndex == 2) [self personalPlaylists];
    else if (buttonIndex == 3) [self loadWave];
#if LM_ENABLE_LOCAL_LIBRARY
    else if (buttonIndex == 4) [self downloadCurrent];
#endif
}

- (void)toggleShuffle {
    NSUserDefaults *settings = [NSUserDefaults standardUserDefaults];
    [settings setBool:![settings boolForKey:@"shuffle"] forKey:@"shuffle"];
    [[NSNotificationCenter defaultCenter] postNotificationName:@"LMQueueOptionsChanged" object:self];
}
- (void)queueOptionsChanged:(NSNotification *)notification {
    NSUserDefaults *settings = [NSUserDefaults standardUserDefaults];
    _playbackQueue.shuffled = [settings boolForKey:@"shuffle"];
    _playbackQueue.repeatMode = (LMRepeatMode)[settings integerForKey:@"repeatMode"];
    BOOL shuffled = [settings boolForKey:@"shuffle"];
    _shuffleButton.tintColor = shuffled ? [UIColor colorWithRed:0.11 green:0.45 blue:0.75 alpha:1] : [UIColor lightGrayColor];
    _shuffleButton.accessibilityValue = shuffled ? @"On" : @"Off";
    if (!_streamRequest && _player.currentItem.status == AVPlayerItemStatusReadyToPlay) [self showQueueStatus];
    [self prefetchNextTrack];
}
- (void)showQueueStatus {
    self.navigationItem.prompt = [_queue count] && _queueIndex >= 0 ?
        [NSString stringWithFormat:@"%@ · %ld/%lu%@", _queueOrigin ?: @"Tracks", (long)_queueIndex + 1,
         (unsigned long)[_queue count], _playbackQueue.shuffled ? @" · Shuffle On" : @""] : nil;
}
- (void)replaceQueue:(NSArray *)tracks startIndex:(NSInteger)index {
    [self invalidateWaveRequest];
    _waveMode = NO;
    [_waveSeedTrackID release]; _waveSeedTrackID = nil;
    [_queueOrigin release]; _queueOrigin = [([_likedIDs count] ? @"Liked Tracks" : @"Tracks") copy];
    [_queue release]; _queue = [tracks copy];
    [_playbackQueue release]; _playbackQueue = [[LMPlaybackQueue alloc] initWithTracks:tracks startIndex:index];
    [self queueOptionsChanged:nil];
}
- (void)personalPlaylists {
    [self setSearchTypesVisible:NO];
    [self clearLikedPages];
    NSUInteger generation = ++_generation;
    _message.text = @"Loading playlists…";
    [[LMAPIClient sharedClient] accountStatusWithCompletion:^(id result, NSError *error) {
        if (generation != _generation) return;
        if (error) { [self error:error]; return; }
        id account = [result isKindOfClass:[NSDictionary class]] ? [result objectForKey:@"account"] : nil;
        NSString *uid = LMText([account isKindOfClass:[NSDictionary class]] ? [account objectForKey:@"uid"] : nil);
        if (![uid length]) { [self error:nil]; return; }
        [[LMCatalogClient sharedClient] playlistsForUserID:uid completion:^(id playlists, NSError *playlistError) {
            if (generation != _generation) return;
            if (playlistError) [self error:playlistError]; else [self showItems:playlists kind:@"playlists"];
        }];
    }];
}
- (void)likedAlbums {
    [self setSearchTypesVisible:NO];
    [self clearLikedPages];
    NSUInteger generation = ++_generation;
    _message.text = @"Loading liked albums…";
    [[LMAPIClient sharedClient] accountStatusWithCompletion:^(id result, NSError *error) {
        if (generation != _generation) return;
        if (error) { [self error:error]; return; }
        id account = [result isKindOfClass:[NSDictionary class]] ? [result objectForKey:@"account"] : nil;
        NSString *uid = LMText([account isKindOfClass:[NSDictionary class]] ? [account objectForKey:@"uid"] : nil);
        if (![uid length]) { [self error:nil]; return; }
        [[LMAPIClient sharedClient] likedAlbumsForUserID:uid completion:^(id albums, NSError *albumError) {
            if (generation != _generation) return;
            if (albumError) [self error:albumError]; else [self showItems:albums kind:@"albums"];
        }];
    }];
}
- (void)invalidateWaveRequest { ++_waveRequestSerial; _waveLoading = NO; }
- (void)loadWave { [self loadWaveFromTrackID:nil]; }
- (void)startWaveFromTrack:(NSDictionary *)track {
    NSString *seed = [LMPlaybackQueue canonicalTrackID:track];
    if (!seed.length) return;
    [self loadWaveFromTrackID:seed];
}
- (void)loadWaveFromTrackID:(NSString *)seed {
    /* An explicit Collection > My Wave selection starts a fresh station. */
    if (_streamRequest) [self pauseOnline];
    [self invalidateWaveRequest];
    [self setSearchTypesVisible:NO];
    [self clearLikedPages];
    NSUInteger generation = ++_generation, playback = ++_playGeneration;
    [_selection advanceTo:_selection.state position:[self selectedPlaybackPosition] generation:_playGeneration];
    [self cancelStreamRequest]; [self cancelPendingPrefetch];
    NSUInteger ticket = ++_waveRequestSerial; _waveLoading = YES;
    _message.text = @"Loading My Wave…";
    LMAPICompletion completion = ^(id tracks, NSError *error) {
        if (ticket != _waveRequestSerial) return;
        _waveLoading = NO;
        if (generation != _generation || playback != _playGeneration) return;
        if (error) { [self error:error]; return; }
        NSArray *fresh = [LMPlaybackQueue tracksFromBatch:tracks excludingTracks:nil];
        [self showTracks:fresh];
        if (![_results count]) return;
        [self replaceQueue:_results startIndex:0]; _waveMode = YES;
        [_waveSeedTrackID release]; _waveSeedTrackID = [seed copy];
        [_queueOrigin release]; _queueOrigin = [@"My Wave" copy];
        _showingWaveResults = YES;
        [self playIndex:0];
    };
    if (seed) [[LMCatalogClient sharedClient] stationTracksForTrackID:seed afterID:nil completion:completion];
    else [[LMCatalogClient sharedClient] waveTracksAfterID:nil completion:completion];
}
- (void)extendWave {
    if (!_waveMode || !_playbackQueue.isAtEnd || _waveLoading || _queueIndex < 0 || (NSUInteger)_queueIndex >= _queue.count) return;
    _waveLoading = YES; NSUInteger ticket = ++_waveRequestSerial;
    NSUInteger playback = _playGeneration;
    LMPlaybackQueue *queue = _playbackQueue; NSArray *history = _queue;
    NSString *afterID = [LMPlaybackQueue canonicalTrackID:[history objectAtIndex:(NSUInteger)queue.currentIndex]];
    _message.text = @"Loading more My Wave tracks…";
    LMAPICompletion completion = ^(id tracks, NSError *error) {
        if (ticket != _waveRequestSerial) return;
        _waveLoading = NO;
        if (playback != _playGeneration || !_waveMode || queue != _playbackQueue || history != _queue || !queue.isAtEnd) return;
        if (error) { [self playbackError:error]; return; }
        NSArray *fresh = [LMPlaybackQueue tracksFromBatch:tracks excludingTracks:history];
        if (!fresh.count) { _message.text = @"No new My Wave tracks are available. Try Next again."; return; }
        if (![queue appendTracks:fresh]) { _message.text = @"The My Wave queue could not be extended."; return; }
        NSArray *combined = [history arrayByAddingObjectsFromArray:fresh];
        [_queue release]; _queue = [combined copy];
        if (_showingWaveResults) { [self showTracks:_queue]; _showingWaveResults = YES; }
        [self savePlaybackSession];
        /* The previous cursor was at its tail. Append does not move it; this
         * single manual step enters the new tail without applying Repeat One. */
        NSInteger next = [queue nextIndexAutomatically:NO];
        if (next >= 0) [self playIndex:next];
    };
    if (_waveSeedTrackID) [[LMCatalogClient sharedClient] stationTracksForTrackID:_waveSeedTrackID afterID:afterID completion:completion];
    else [[LMCatalogClient sharedClient] waveTracksAfterID:afterID completion:completion];
}
- (NSTimeInterval)selectedPlaybackPosition {
    NSTimeInterval position = _resumePending ? _resumePosition :
        (_player.currentItem ? CMTimeGetSeconds(_player.currentTime) : _selection.position);
    return isfinite(position) && position >= 0 ? position : _selection.position;
}
- (void)ensurePlaybackSelection {
    if (!_selection) { _selection = [[LMPlaybackSelection alloc] init]; _selection.observer = self; }
    if (!_player) _player = [[AVPlayer alloc] init];
}
- (void)playbackSelectionChanged:(LMPlaybackSelection *)selection {
    BOOL metadataChanged = ![_currentTrack isEqual:selection.track];
    if (metadataChanged) {
        [_currentTrack release]; _currentTrack = [selection.track copy];
        [self.tableView reloadData];
    }
    NSMutableDictionary *info = metadataChanged ? [NSMutableDictionary dictionary] :
        [NSMutableDictionary dictionaryWithDictionary:[MPNowPlayingInfoCenter defaultCenter].nowPlayingInfo ?: @{}];
    if (_currentTrack) {
        [info setObject:LMText([_currentTrack objectForKey:@"title"]) forKey:MPMediaItemPropertyTitle];
        [info setObject:[NSNumber numberWithDouble:selection.position] forKey:MPNowPlayingInfoPropertyElapsedPlaybackTime];
        [info setObject:[NSNumber numberWithDouble:[selection.state isEqual:@"ready"] && _recovery.wantsPlayback ? 1 : 0] forKey:MPNowPlayingInfoPropertyPlaybackRate];
        id duration = [_currentTrack objectForKey:@"durationMs"];
        if ([duration isKindOfClass:[NSNumber class]] && isfinite([duration doubleValue]) && [duration doubleValue] > 0)
            [info setObject:[NSNumber numberWithDouble:[duration doubleValue]/1000.0] forKey:MPMediaItemPropertyPlaybackDuration];
        [MPNowPlayingInfoCenter defaultCenter].nowPlayingInfo = info;
    }
    /* Cached artwork may arrive synchronously from this notification. Install
     * its metadata baseline first so the cover callback is not overwritten. */
    [self publishCurrentTrack:nil];
}
- (void)playIndex:(NSInteger)index { [self playIndex:index flipRight:NO]; }
- (void)playIndex:(NSInteger)index flipRight:(BOOL)flipRight {
    if (index < 0 || (NSUInteger)index >= [_queue count]) return;
    _artworkFlipRight = flipRight;
    LMPlaybackRecoveryPlay(&_recovery);
    [self cancelPendingPrefetch];
    [self invalidateWaveRequest];
    NSDictionary *selectedTrack = [_queue objectAtIndex:index];
    BOOL restoring = _resumePending && !_player.currentItem && index == _queueIndex &&
        [LMText([_currentTrack objectForKey:@"id"]) isEqualToString:LMText([selectedTrack objectForKey:@"id"])];
    if (!restoring) { _resumePending = NO; _resumePosition = 0; }
    _resumeSeekInFlight = NO;
    _queueIndex = index;
    [_playbackQueue selectIndex:index];
    NSDictionary *track = [_queue objectAtIndex:index];
    NSUInteger generation = ++_playGeneration;
    if (_resumePending) _resumeGeneration = generation;
    [self cancelStreamRequest];
    [self ensurePlaybackSelection];
    [_player pause]; [self stopObservingItem]; [_player replaceCurrentItemWithPlayerItem:nil];
    [self releaseCachedAudio]; [_proxy stop]; [_proxy release]; _proxy = nil;
    [[NSNotificationCenter defaultCenter] postNotificationName:@"LMOnlineWillPlay" object:self];
    [_selection selectTrack:track position:_resumePending ? _resumePosition : 0 generation:generation flipRight:flipRight];
    if (generation != _playGeneration || !_recovery.wantsPlayback) return;
    _message.text = @"Preparing stream…"; self.navigationItem.prompt = @"Preparing stream…";
    _playButton.title = @"Pause";
    [self performSelector:@selector(savePlaybackSession) withObject:nil afterDelay:0];
    [self maybePresentLandscapePlayer];
    if (generation != _playGeneration || !_recovery.wantsPlayback) return;
    /* Return from the button action before cache checks and API setup, so
     * the selected page and loading indicator can update independently. */
    dispatch_async(dispatch_get_main_queue(), ^{
        if (generation == _playGeneration && _recovery.wantsPlayback)
            [self prepareSelectedTrack:track generation:generation];
    });
}
- (void)prepareSelectedTrack:(NSDictionary *)track generation:(NSUInteger)generation {
    if (generation != _playGeneration || !_recovery.wantsPlayback) return;
    NSString *account = [LMCredentials token];
    NSString *cacheKey = account.length && [[NSUserDefaults standardUserDefaults] integerForKey:@"LMCacheLimitMB"] > 0 ?
        [LMDiskCache keyForKind:@"audio" identifier:[LMPlaybackQueue canonicalTrackID:track] accountToken:account] : nil;
    LMDiskCache *cache = [LMDiskCache sharedCache];
    NSURL *cachedFile = nil;
    @synchronized(cache) {
        [cache pinKey:cacheKey];
        cachedFile = [[[cache fileURLForKey:cacheKey] retain] autorelease];
    }
    if (cachedFile) {
        [_player pause]; [self stopObservingItem]; [_player replaceCurrentItemWithPlayerItem:nil];
        [self releaseCachedAudio]; _pinnedAudioKey = [cacheKey copy];
        [_proxy stop]; [_proxy release]; _proxy = nil;
        [self playLocalFile:cachedFile track:track]; return;
    }
    [cache unpinKey:cacheKey];
    _message.text = @"Preparing stream…";
    self.navigationItem.prompt = @"Preparing stream…";
    __block BOOL completed = NO;
    LMAPIRequest *request = [[LMAPIClient sharedClient] streamURLForTrackID:[LMPlaybackQueue canonicalTrackID:track] completion:^(id result, NSError *error) {
        completed = YES;
        if (generation != _playGeneration) return;
        [_streamRequest release]; _streamRequest = nil;
        if (error) { [self playbackError:error]; return; }
        if (![result isKindOfClass:[NSURL class]]) { [self playbackError:nil]; return; }
        NSError *proxyError = nil;
        LMStreamProxy *nextProxy = [[LMStreamProxy alloc] initWithTrackID:[LMPlaybackQueue canonicalTrackID:track] initialURL:result error:&proxyError];
        if (!nextProxy) { [self playbackError:proxyError]; return; }
        [_player pause];
        [self stopObservingItem]; [_player replaceCurrentItemWithPlayerItem:nil]; [self releaseCachedAudio];
        [_proxy stop]; [_proxy release]; _proxy = nextProxy;
        [self playLocalFile:_proxy.localURL track:track];
    }];
    if (!completed && generation == _playGeneration && _recovery.wantsPlayback) _streamRequest = [request retain];
    else if (!completed) [request cancel];
}
- (void)cancelStreamRequest {
    LMAPIRequest *request = _streamRequest; _streamRequest = nil;
    [request cancel]; [request release];
}
- (void)downloadCurrent {
    [self dismissKeyboard];
    if (_download) { _message.text = @"An offline download is already in progress."; return; }
    if (!_currentTrack) { _message.text = @"Choose a track first."; return; }
    NSDictionary *track = [[_currentTrack copy] autorelease];
    NSUInteger generation = _generation;
    _message.text = @"Preparing download…";
    [[LMAPIClient sharedClient] streamURLForTrackID:LMText([track objectForKey:@"id"]) completion:^(id result, NSError *error) {
        if (generation != _generation || _download) return;
        if (error) { [self error:error]; return; }
        if (![result isKindOfClass:[NSURL class]]) { [self error:nil]; return; }
        NSString *directory = [[NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES) objectAtIndex:0] stringByAppendingPathComponent:@"Downloads"];
        NSError *fileError = nil;
        if (![[NSFileManager defaultManager] createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:nil error:&fileError]) { [self error:fileError]; return; }
        NSString *raw = [NSString stringWithFormat:@"%@-%@", LMText([track objectForKey:@"id"]), LMText([track objectForKey:@"title"])];
        if ([raw length] > 60) raw = [raw substringToIndex:60];
        NSString *name = [[raw componentsSeparatedByCharactersInSet:[[NSCharacterSet alphanumericCharacterSet] invertedSet]] componentsJoinedByString:@"_"];
        NSString *path = [directory stringByAppendingPathComponent:[name stringByAppendingPathExtension:@"mp3"]];
        if ([[NSFileManager defaultManager] fileExistsAtPath:path]) { _message.text = @"This track is already saved."; return; }
        _message.text = @"Downloading MP3…\nFind it under On Device.";
        _download = [[LMFileDownload alloc] initWithURL:result destination:path completion:^(NSURL *file, NSError *downloadError) {
            (void)file;
            [_download release]; _download = nil;
            if (generation != _generation) return;
            if (downloadError) [self error:downloadError]; else _message.text = @"Saved under On Device.";
        }];
        [_download start];
    }];
}
- (void)playLocalFile:(NSURL *)file track:(NSDictionary *)track {
    NSError *audioError = nil;
    AVAudioSession *session = [AVAudioSession sharedInstance];
    if (![session setCategory:AVAudioSessionCategoryPlayback error:&audioError] || ![session setActive:YES error:&audioError]) { [self playbackError:audioError]; return; }
    [[NSNotificationCenter defaultCenter] postNotificationName:@"LMOnlineWillPlay" object:self];
    if (!_player) _player = [[AVPlayer alloc] init];
    [self stopObservingItem];
    AVPlayerItem *item = [AVPlayerItem playerItemWithURL:file];
    [_player replaceCurrentItemWithPlayerItem:item];
    self.navigationItem.prompt = @"Buffering…";
    [_selection transitionTo:@"buffering" position:_selection.position generation:_playGeneration];
    [item addObserver:self forKeyPath:@"status" options:NSKeyValueObservingOptionNew | NSKeyValueObservingOptionInitial context:self];
    (void)track; /* The selected page was already published before preparation. */
    if (_recovery.wantsPlayback && !_resumePending && !_resumeSeekInFlight) [_player play];
    _playButton.title = _recovery.wantsPlayback ? @"Pause" : @"Play";
    _message.text = LMText([track objectForKey:@"title"]);
    [self savePlaybackSession];
    [self maybePresentLandscapePlayer];
    [self prefetchNextTrack];
}
- (void)restorePlaybackSession {
    NSDictionary *snapshot = [LMPlaybackSession loadFromDirectory:[LMPlaybackSession defaultDirectory] error:NULL];
    if (!snapshot) return;
    NSArray *tracks = [snapshot objectForKey:@"tracks"];
    LMPlaybackQueue *queue = [[LMPlaybackQueue alloc] initWithTracks:tracks sessionState:[snapshot objectForKey:@"queue"]];
    if (!queue) return;
    [_queue release]; _queue = [tracks copy];
    [_playbackQueue release]; _playbackQueue = queue;
    _queueIndex = queue.currentIndex;
    [_queueOrigin release]; _queueOrigin = [[snapshot objectForKey:@"origin"] copy];
    _waveMode = [[snapshot objectForKey:@"wave"] boolValue];
    [_waveSeedTrackID release]; _waveSeedTrackID = [[snapshot objectForKey:@"waveSeedTrackID"] copy];
    [_currentTrack release]; _currentTrack = [[tracks objectAtIndex:(NSUInteger)_queueIndex] copy];
    if (!_player) _player = [[AVPlayer alloc] init];
    _resumePosition = [[snapshot objectForKey:@"time"] doubleValue];
    _resumePending = YES;
    [self ensurePlaybackSelection];
    [_selection selectTrack:_currentTrack position:_resumePosition generation:_playGeneration flipRight:NO];
    [_selection transitionTo:@"paused" position:_resumePosition generation:_playGeneration];
    _playButton.title = @"Play";
    NSUserDefaults *settings = [NSUserDefaults standardUserDefaults];
    [settings setBool:queue.shuffled forKey:@"shuffle"];
    [settings setInteger:queue.repeatMode forKey:@"repeatMode"];
    [self queueOptionsChanged:nil];
    /* Playback history is restored only in Player. Startup Liked Tracks must
     * wait for fresh server membership, never expose this snapshot as likes. */
    [self showQueueStatus];
}
- (void)savePlaybackSession {
    if (!_currentTrack || !_playbackQueue || _queueIndex < 0 || (NSUInteger)_queueIndex >= [_queue count] ||
        ![LMText([_currentTrack objectForKey:@"id"]) isEqualToString:LMText([[_queue objectAtIndex:(NSUInteger)_queueIndex] objectForKey:@"id"])]) return;
    NSTimeInterval time = [self selectedPlaybackPosition];
    if (!isfinite(time) || time < 0) return;
    if (!_resumePending) _resumePosition = time;
    [LMPlaybackSession saveTracks:_queue queue:_playbackQueue time:time origin:_queueOrigin ?: @"Tracks" wave:_waveMode waveSeedTrackID:_waveSeedTrackID directory:[LMPlaybackSession defaultDirectory] error:NULL];
}
- (void)persistSessionNotification:(NSNotification *)notification { [self savePlaybackSession]; }
- (void)beginRestoredSeek:(AVPlayerItem *)item {
    if (!_resumePending || _resumeSeekInFlight || item != _player.currentItem || item.status != AVPlayerItemStatusReadyToPlay || _resumeGeneration != _playGeneration) return;
    _resumeSeekInFlight = YES;
    NSUInteger generation = _playGeneration;
    NSTimeInterval duration = CMTimeGetSeconds(item.duration), target = _resumePosition;
    if (isfinite(duration) && duration > 0) target = MIN(target, MAX(0, duration - 0.1));
    [_player seekToTime:CMTimeMakeWithSeconds(target,600) completionHandler:^(BOOL finished) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (generation != _playGeneration || item != _player.currentItem || !_resumeSeekInFlight) return;
            _resumeSeekInFlight = NO;
            if (finished) { _resumePending = NO; if (_recovery.wantsPlayback) [_player play]; _playButton.title = _recovery.wantsPlayback ? @"Pause" : @"Play"; }
            else { _resumePending = NO; _playButton.title = @"Play"; }
            [_selection transitionTo:finished && _recovery.wantsPlayback ? @"ready" : @"paused" position:[self selectedPlaybackPosition] generation:generation];
            [self savePlaybackSession];
        });
    }];
}
- (void)stopObservingItem {
    if (_player.currentItem) { [_player.currentItem cancelPendingSeeks]; [_player.currentItem removeObserver:self forKeyPath:@"status" context:self]; }
}
- (void)showNowPlaying {
    [self dismissKeyboard];
    if (!_currentTrack) { _message.text = @"Choose a track first."; return; }
    if ([self.navigationController.topViewController isKindOfClass:[LMNowPlayingController class]]) return;
    LMNowPlayingController *controller = [[[LMNowPlayingController alloc] initWithPlayer:_player track:_currentTrack] autorelease];
    controller.actions = self;
    controller.initialPlaybackPosition = _resumePending ? _resumePosition : 0;
    controller.toolbarItems = self.toolbarItems;
    [self.navigationController pushViewController:controller animated:YES];
}
- (BOOL)isCurrentTrackLiked {
    NSString *identifier = [LMPlaybackQueue canonicalTrackID:_currentTrack];
    return identifier && [_likedTrackIDs containsObject:identifier];
}
- (BOOL)canToggleLike { return _currentTrack && !_likeRequest && !_loadingLikeState; }
- (void)notifyLikeState { [[NSNotificationCenter defaultCenter] postNotificationName:@"LMLikeStateChanged" object:self]; }
- (void)likeError:(NSError *)error {
    NSString *message = error ? [error localizedDescription] : @"Could not load your likes. Try again.";
    UIAlertView *alert = [[[UIAlertView alloc] initWithTitle:@"Like Status" message:message delegate:nil cancelButtonTitle:@"OK" otherButtonTitles:nil] autorelease];
    [alert show];
}
- (void)applyLikedIDs:(NSArray *)ids reloadList:(BOOL)reloadList {
    [_likedTrackIDs release]; _likedTrackIDs = [[NSMutableSet alloc] initWithArray:ids];
    [self notifyLikeState];
    if (reloadList) {
        [self clearLikedPages]; _likedIDs = [ids copy];
        [self showTracks:nil];
        if (_likedIDs.count) [self moreLiked];
        else _message.text = @"No liked tracks yet.";
    }
    /* A fresh read may remove the prefetch target even without a local write. */
    [self cancelPendingPrefetch]; [self prefetchNextTrack];
}
- (void)fetchLikeStateForUserID:(NSString *)uid account:(NSUInteger)account revision:(NSUInteger)revision {
    [[LMAPIClient sharedClient] likedTracksForUserID:uid completion:^(id result, NSError *error) {
        if (account != _accountGeneration) return;
        _loadingLikeState = NO;
        if (revision != _likeMutationGeneration) { [self refreshLikeState]; return; }
        if (error) { [self notifyLikeState]; if (!_likedTrackIDs) [self likeError:error]; return; }
        id library = [result isKindOfClass:[NSDictionary class]] ? [result objectForKey:@"library"] : nil;
        id refs = [library isKindOfClass:[NSDictionary class]] ? [library objectForKey:@"tracks"] : nil;
        if (![refs isKindOfClass:[NSArray class]]) { [self notifyLikeState]; [self likeError:nil]; return; }
        NSArray *ordered = [LMLikedTracks trackIDsFromReferences:refs];
        if (!ordered) { [self notifyLikeState]; [self likeError:nil]; return; }
        [self applyLikedIDs:ordered reloadList:_likedIDs != nil];
    }];
}
- (void)refreshLikeState {
    if (_likedTrackIDs || _loadingLikeState || _likeRequest || ![[LMCredentials token] length]) return;
    _loadingLikeState = YES; [self notifyLikeState];
    NSUInteger account = _accountGeneration, revision = _likeMutationGeneration;
    if ([_userID length]) { [self fetchLikeStateForUserID:_userID account:account revision:revision]; return; }
    [[LMAPIClient sharedClient] accountStatusWithCompletion:^(id result, NSError *error) {
        if (account != _accountGeneration) return;
        id data = [result isKindOfClass:[NSDictionary class]] ? [result objectForKey:@"account"] : nil;
        NSString *uid = LMText([data isKindOfClass:[NSDictionary class]] ? [data objectForKey:@"uid"] : nil);
        if (error || ![uid length]) { _loadingLikeState = NO; [self notifyLikeState]; [self likeError:error]; return; }
        [_userID release]; _userID = [uid copy];
        [self fetchLikeStateForUserID:uid account:account revision:revision];
    }];
}
- (void)toggleLike {
    if (![self canToggleLike]) return;
    if (!_likedTrackIDs || ![_userID length]) { [self refreshLikeState]; return; }
    NSString *trackID = [LMPlaybackQueue canonicalTrackID:_currentTrack];
    if (![trackID length]) return;
    BOOL liked = ![_likedTrackIDs containsObject:trackID];
    NSUInteger account = _accountGeneration; ++_likeMutationGeneration;
    _likeRequest = [[[LMAPIClient sharedClient] setTrackID:trackID liked:liked forUserID:_userID completion:^(id result, NSError *error) {
        if (account != _accountGeneration) return;
        [_likeRequest release]; _likeRequest = nil;
        ++_likeMutationGeneration; /* Invalidate reads begun during the write. */
        if (error || ![result isKindOfClass:[NSNumber class]] || ![result boolValue]) {
            [_likedTrackIDs release]; _likedTrackIDs = nil;
            [self cancelPendingPrefetch];
            if (_likedIDs) {
                ++_likedPageSerial; _loadingLikedPage = NO;
                _moreLikedButton.enabled = YES; _moreLikedButton.hidden = YES;
                [self showTracks:nil];
            }
            [self notifyLikeState]; [self likeError:error]; [self refreshLikeState]; return;
        }
        if (liked) [_likedTrackIDs addObject:trackID]; else [_likedTrackIDs removeObject:trackID];
        if (!liked && _likedIDs) {
            NSUInteger removed = [_likedIDs indexOfObject:trackID];
            NSMutableArray *remaining = [[_likedIDs mutableCopy] autorelease];
            [remaining removeObject:trackID];
            [_likedIDs release]; _likedIDs = [remaining copy];
            if (removed != NSNotFound && removed < _likedCursor) --_likedCursor;
            ++_likedPageSerial; BOOL restartPage = _loadingLikedPage;
            _loadingLikedPage = NO; _moreLikedButton.enabled = YES;
            [self showTracks:[LMLikedTracks tracks:_results matchingIDs:_likedIDs]];
            _moreLikedButton.hidden = _likedCursor >= _likedIDs.count;
            if (!_likedIDs.count) _message.text = @"No liked tracks yet.";
            else if (restartPage) [self moreLiked];
        }
        if (liked && _likedIDs) [self requestLikes:_generation];
        [self cancelPendingPrefetch]; [self prefetchNextTrack];
        [self notifyLikeState];
    }] retain];
    [self notifyLikeState];
}
- (void)publishCurrentTrack:(NSNotification *)notification {
    if (_currentTrack && _player) {
        NSMutableDictionary *info = [NSMutableDictionary dictionaryWithDictionary:[_selection userInfoForPlayer:_player]];
        [info setObject:[NSNumber numberWithDouble:[self selectedPlaybackPosition]] forKey:@"position"];
        [[NSNotificationCenter defaultCenter] postNotificationName:@"LMNowPlayingChanged" object:_currentTrack userInfo:info];
    }
}
- (void)observeValueForKeyPath:(NSString *)keyPath ofObject:(id)object change:(NSDictionary *)change context:(void *)context {
    if (context == self) {
        if (![NSThread isMainThread]) [self performSelectorOnMainThread:@selector(playerItemStatusChanged:) withObject:object waitUntilDone:NO];
        else [self playerItemStatusChanged:object];
    } else [super observeValueForKeyPath:keyPath ofObject:object change:change context:context];
}
- (void)playerItemStatusChanged:(AVPlayerItem *)item {
    if (item != _player.currentItem) return;
    if (item.status == AVPlayerItemStatusFailed) {
        LMPlaybackRecoveryStalled(&_recovery);
        [_player pause]; _playButton.title = @"Play";
        [self cancelPendingPrefetch];
        NSError *stream = _proxy.lastError;
        NSString *codes = [LMDiagnosticReport playbackErrorSummary:item.error];
        NSString *upstream = [LMDiagnosticReport playbackErrorSummary:stream];
        if (upstream.length) codes = [codes stringByAppendingFormat:@"\n%@", upstream];
        NSArray *events = item.errorLog.events;
        if (events.count) {
            AVPlayerItemErrorLogEvent *event = [events lastObject];
            NSError *logError = [NSError errorWithDomain:event.errorDomain ?: @"Other" code:event.errorStatusCode userInfo:nil];
            codes = [codes stringByAppendingFormat:@"\n%@", [LMDiagnosticReport playbackErrorSummary:logError]];
        }
        NSString *message = [NSString stringWithFormat:@"%@\n%@", stream.localizedDescription ?: @"The audio stream could not be played.", codes];
        [self playbackError:[NSError errorWithDomain:@"LocalMusic.Playback" code:item.error.code userInfo:[NSDictionary dictionaryWithObject:message forKey:NSLocalizedDescriptionKey]]];
    }
    else if (item.status == AVPlayerItemStatusReadyToPlay && !_streamRequest) {
        [self showQueueStatus];
        [self prefetchNextTrack];
        if (_resumePending && _resumeGeneration == _playGeneration) [self beginRestoredSeek:item];
        else [_selection transitionTo:_recovery.wantsPlayback ? @"ready" : @"paused" position:[self selectedPlaybackPosition] generation:_playGeneration];
    }
}
- (void)togglePlay {
    [self dismissKeyboard];
    if (_streamRequest || _resumeSeekInFlight || (([_selection.state isEqual:@"preparing"] || [_selection.state isEqual:@"buffering"]) && _recovery.wantsPlayback) || (_resumePending && _resumeGeneration == _playGeneration && _player.currentItem)) { [self pauseOnline]; return; }
    if (!_player.currentItem) {
        if (_currentTrack && _queueIndex >= 0 && (NSUInteger)_queueIndex < [_queue count]) [self playIndex:_queueIndex];
        return;
    }
    if (_player.rate > 0) [self pauseOnline];
    else [self resumeOnline];
}
- (void)pauseOnline {
    LMPlaybackRecoveryPause(&_recovery);
    [self cancelPendingPrefetch];
    [self invalidateWaveRequest];
    ++_playGeneration; _resumeSeekInFlight = NO;
    [self cancelStreamRequest]; [_player.currentItem cancelPendingSeeks];
    self.navigationItem.prompt = nil; [_player pause]; _playButton.title = @"Play";
    [_selection advanceTo:@"paused" position:[self selectedPlaybackPosition] generation:_playGeneration];
    [self savePlaybackSession];
}
- (void)resumeOnline {
    if (_streamRequest) return;
    BOOL selection = _queueIndex >= 0 && (NSUInteger)_queueIndex < _queue.count;
    BOOL changedSelection = selection && ![[LMPlaybackQueue canonicalTrackID:[_queue objectAtIndex:(NSUInteger)_queueIndex]] isEqual:[LMPlaybackQueue canonicalTrackID:_currentTrack]];
    BOOL rebuild = _player.currentItem && (_player.currentItem.status == AVPlayerItemStatusFailed || (_recovery.stalled && _player.rate <= 0) || changedSelection);
    LMPlaybackRecoveryPlay(&_recovery);
    if (rebuild) { [self restartCurrentSelection]; return; }
    if (!_player.currentItem) {
        if (_currentTrack && _queueIndex >= 0 && (NSUInteger)_queueIndex < [_queue count]) [self playIndex:_queueIndex];
        return;
    }
    ++_playGeneration;
    BOOL ready = _player.currentItem.status == AVPlayerItemStatusReadyToPlay && !_resumePending && !_resumeSeekInFlight;
    [_selection advanceTo:ready ? @"ready" : @"buffering" position:[self selectedPlaybackPosition] generation:_playGeneration];
    NSError *error = nil;
    if (![[AVAudioSession sharedInstance] setActive:YES error:&error]) { [self playbackError:error]; return; }
    [[NSNotificationCenter defaultCenter] postNotificationName:@"LMOnlineWillPlay" object:self];
    if (_resumePending) {
        _resumeGeneration = _playGeneration;
        [self beginRestoredSeek:_player.currentItem];
    } else [_player play];
    _playButton.title = @"Pause";
    [self savePlaybackSession];
    [self prefetchNextTrack];
}
- (void)previous {
    [self dismissKeyboard];
    if (!_playbackQueue) return;
    NSString *playingID = LMText([_currentTrack objectForKey:@"id"]);
    BOOL selectedIsPlaying = (_player.currentItem || _resumePending) && _queueIndex >= 0 && (NSUInteger)_queueIndex < [_queue count] &&
        [playingID length] && [playingID isEqualToString:LMText([[_queue objectAtIndex:_queueIndex] objectForKey:@"id"])];
    NSTimeInterval elapsed = selectedIsPlaying ? (_resumePending ? _resumePosition : CMTimeGetSeconds(_player.currentTime)) : 0;
    NSInteger index = [LMLikedTracks previousIndexInQueue:_playbackQueue tracks:_queue allowedIDs:[self likedQueueMembership] elapsed:elapsed];
    if (index < 0 || (NSUInteger)index >= [_queue count]) return;
    if (_player.currentItem && [playingID length] &&
        [playingID isEqualToString:LMText([[_queue objectAtIndex:index] objectForKey:@"id"])]) {
        [self invalidateWaveRequest];
        ++_playGeneration; _resumePending = NO; _resumeSeekInFlight = NO; _resumePosition = 0;
        [self cancelStreamRequest]; [_player.currentItem cancelPendingSeeks]; _queueIndex = index;
        [_selection advanceTo:_recovery.wantsPlayback ? @"ready" : @"paused" position:0 generation:_playGeneration];
        [self showQueueStatus];
        [_player seekToTime:kCMTimeZero toleranceBefore:kCMTimeZero toleranceAfter:kCMTimeZero];
    } else { if (_resumePending && index == _queueIndex) _resumePosition = 0; [self playIndex:index flipRight:YES]; }
}
- (NSSet *)likedQueueMembership { return [LMLikedTracks queueMembershipForOrigin:_queueOrigin knownIDs:_likedTrackIDs]; }
- (void)next { [self dismissKeyboard]; NSInteger index = [LMLikedTracks nextIndexInQueue:_playbackQueue tracks:_queue allowedIDs:[self likedQueueMembership] automatically:NO]; if (_playbackQueue && index >= 0) [self playIndex:index]; else if (_waveMode) [self extendWave]; }
- (void)ended:(NSNotification *)notification {
    if (notification.object != _player.currentItem) return;
    NSInteger index = _playbackQueue ? [LMLikedTracks nextIndexInQueue:_playbackQueue tracks:_queue allowedIDs:[self likedQueueMembership] automatically:YES] : -1;
    if (index >= 0) [self playIndex:index];
    else if (_waveMode) [self extendWave];
    else { LMPlaybackRecoveryPause(&_recovery); _playButton.title = @"Play"; [_selection transitionTo:@"paused" position:[self selectedPlaybackPosition] generation:_playGeneration]; }
}
- (void)otherPlayback:(NSNotification *)notification { [self pauseOnline]; }
- (void)restartCurrentSelection {
    if (_queueIndex < 0 || (NSUInteger)_queueIndex >= _queue.count) return;
    NSDictionary *selected = [_queue objectAtIndex:(NSUInteger)_queueIndex];
    BOOL same = [[LMPlaybackQueue canonicalTrackID:selected] isEqual:[LMPlaybackQueue canonicalTrackID:_currentTrack]];
    NSTimeInterval position = same ? (_resumePending ? _resumePosition : CMTimeGetSeconds(_player.currentTime)) : 0;
    if (!isfinite(position) || position < 0) position = same ? _resumePosition : 0;
    if (!isfinite(position) || position < 0) position = 0;
    [_player pause]; [self stopObservingItem]; [_player replaceCurrentItemWithPlayerItem:nil];
    [self releaseCachedAudio]; [_proxy stop]; [_proxy release]; _proxy = nil;
    _resumeSeekInFlight = NO; _resumePending = same; _resumePosition = position;
    [self playIndex:_queueIndex];
}
- (void)playbackWillResignActive:(NSNotification *)notification {
    (void)notification;
    ++_foregroundRecoverySerial;
    LMPlaybackRecoveryInactive(&_recovery);
    [self savePlaybackSession];
}
- (void)playbackBecameActive:(NSNotification *)notification {
    (void)notification;
    if (!_recovery.inactive) return;
    NSUInteger serial = ++_foregroundRecoverySerial;
    BOOL selection = _queueIndex >= 0 && (NSUInteger)_queueIndex < _queue.count;
    AVPlayerItem *item = _player.currentItem;
    BOOL preparing = _streamRequest || (item && item.status == AVPlayerItemStatusUnknown);
    if (LMPlaybackRecoveryActivate(&_recovery, selection, preparing,
        item.status == AVPlayerItemStatusFailed, _player.rate > 0 && !item.playbackBufferEmpty)) { [self restartCurrentSelection]; return; }
    if (!_recovery.foregroundCheckPending) return;
    NSUInteger generation = _playGeneration;
    NSInteger index = _queueIndex;
    double before = CMTimeGetSeconds(_player.currentTime);
    /* A buffer flag may be transient on activation. Observe the playback
     * clock before replacing a live item, rather than cutting healthy audio. */
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (serial != _foregroundRecoverySerial || generation != _playGeneration ||
            item != _player.currentItem || index != _queueIndex) return;
        BOOL needsRecovery = [UIApplication sharedApplication].applicationState == UIApplicationStateActive &&
            LMPlaybackRecoveryNeedsRecovery(_streamRequest != nil || item.status == AVPlayerItemStatusUnknown,
                item.status == AVPlayerItemStatusFailed, _recovery.stalled, item.playbackBufferEmpty,
                _player.rate <= 0, before, CMTimeGetSeconds(_player.currentTime));
        if (LMPlaybackRecoveryTakeReadyCheck(&_recovery, index >= 0 && (NSUInteger)index < _queue.count,
            needsRecovery)) [self restartCurrentSelection];
    });
}
- (void)playbackStalled:(NSNotification *)notification {
    if (![NSThread isMainThread]) { [self performSelectorOnMainThread:@selector(playbackStalled:) withObject:notification waitUntilDone:NO]; return; }
    if (notification.object == _player.currentItem) LMPlaybackRecoveryStalled(&_recovery);
}
- (void)interrupted:(NSNotification *)notification {
    if (![NSThread isMainThread]) { [self performSelectorOnMainThread:@selector(interrupted:) withObject:notification waitUntilDone:NO]; return; }
    NSUInteger type = [[notification.userInfo objectForKey:AVAudioSessionInterruptionTypeKey] unsignedIntegerValue];
    if (type == AVAudioSessionInterruptionTypeBegan) {
        if (_recovery.interrupted) return;
        BOOL wanted = _recovery.wantsPlayback;
        [self pauseOnline];
        LMPlaybackRecoveryInterruptionBegan(&_recovery, wanted);
    } else if (type == AVAudioSessionInterruptionTypeEnded) {
        BOOL allowed = ([[notification.userInfo objectForKey:AVAudioSessionInterruptionOptionKey] unsignedIntegerValue] & AVAudioSessionInterruptionOptionShouldResume) != 0;
        if (LMPlaybackRecoveryInterruptionEnded(&_recovery, allowed)) [self resumeOnline];
    }
}
- (void)routeChanged:(NSNotification *)notification {
    if (![NSThread isMainThread]) { [self performSelectorOnMainThread:@selector(routeChanged:) withObject:notification waitUntilDone:NO]; return; }
    if ([[[notification userInfo] objectForKey:AVAudioSessionRouteChangeReasonKey] unsignedIntegerValue] == AVAudioSessionRouteChangeReasonOldDeviceUnavailable) [self otherPlayback:notification];
}
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section { return [_results count]; }
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"OnlineTrack"];
    if (!cell) cell = [[[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"OnlineTrack"] autorelease];
    cell.textLabel.font = [UIFont systemFontOfSize:17];
    cell.textLabel.textColor = [UIColor blackColor];
    cell.accessibilityTraits &= ~UIAccessibilityTraitSelected;
    if (indexPath.row < 0 || (NSUInteger)indexPath.row >= [_results count]) {
        cell.textLabel.text = @""; cell.detailTextLabel.text = @"";
        cell.accessoryType = UITableViewCellAccessoryNone;
        return cell;
    }
    NSDictionary *track = [_results objectAtIndex:indexPath.row];
    NSString *currentID = [LMPlaybackQueue canonicalTrackID:_currentTrack];
    BOOL current = [_resultKind isEqualToString:@"tracks"] && currentID.length &&
        [currentID isEqualToString:[LMPlaybackQueue canonicalTrackID:track]];
    if (current) { cell.textLabel.font = [UIFont boldSystemFontOfSize:17]; cell.textLabel.textColor = [UIColor blueColor]; cell.accessibilityTraits |= UIAccessibilityTraitSelected; }
    cell.textLabel.text = [_resultKind isEqualToString:@"artists"] ? LMText([track objectForKey:@"name"]) : LMText([track objectForKey:@"title"]);
    NSMutableArray *names = [NSMutableArray array];
    id artists = [track objectForKey:@"artists"];
    if ([artists isKindOfClass:[NSArray class]]) for (id artist in artists) {
        if ([artist isKindOfClass:[NSDictionary class]]) [names addObject:LMText([artist objectForKey:@"name"])];
    }
    cell.detailTextLabel.text = [names componentsJoinedByString:@", "];
    cell.accessoryType = [_resultKind isEqualToString:@"tracks"] ? UITableViewCellAccessoryNone : UITableViewCellAccessoryDisclosureIndicator;
    return cell;
}
- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.row < 0 || (NSUInteger)indexPath.row >= [_results count]) {
        [tableView deselectRowAtIndexPath:indexPath animated:NO]; return;
    }
    if (![_resultKind isEqualToString:@"tracks"]) {
        [self setSearchTypesVisible:NO];
        [self clearLikedPages];
        NSDictionary *item = [_results objectAtIndex:indexPath.row];
        NSUInteger generation = ++_generation;
        _message.text = @"Loading tracks…";
        LMAPICompletion completion = ^(id tracks, NSError *error) {
            if (generation != _generation) return;
            if (error) [self error:error]; else [self showTracks:tracks];
        };
        if ([_resultKind isEqualToString:@"artists"]) [[LMCatalogClient sharedClient] artistTracksForID:LMText([item objectForKey:@"id"]) completion:completion];
        else if ([_resultKind isEqualToString:@"albums"]) [[LMCatalogClient sharedClient] albumTracksForID:LMText([item objectForKey:@"id"]) completion:completion];
        else {
            id owner = [item objectForKey:@"owner"];
            NSString *uid = LMText([item objectForKey:@"uid"]);
            if (![uid length] && [owner isKindOfClass:[NSDictionary class]]) uid = LMText([owner objectForKey:@"uid"]);
            [[LMCatalogClient sharedClient] playlistTracksForUserID:uid kind:LMText([item objectForKey:@"kind"]) completion:completion];
        }
        [tableView deselectRowAtIndexPath:indexPath animated:YES]; return;
    }
    if (!(_waveMode && _showingWaveResults)) [self replaceQueue:_results startIndex:indexPath.row];
    [self playIndex:indexPath.row];
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    [_search resignFirstResponder];
}
- (void)dealloc {
    [self cancelPendingPrefetch];
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    if (_ownsOrientationNotifications) [[UIDevice currentDevice] endGeneratingDeviceOrientationNotifications];
    _landscapeController.controls = nil; [_landscapeController release];
    [self cancelStreamRequest];
    [_likeRequest cancel]; [_likeRequest release]; [_likedTrackIDs release];
    [_menuDismissTap.view removeGestureRecognizer:_menuDismissTap];
    _menuDismissTap.delegate = nil;
    [_menuDismissTap release];
    _activeMenu.delegate = nil;
    [_activeMenu dismissWithClickedButtonIndex:-1 animated:NO];
    [_activeMenu release];
    [self stopObservingItem];
    [_player pause]; [_player release];
    [self releaseCachedAudio];
    [_proxy stop]; [_proxy release];
    [_download cancel]; [_download release];
    _search.delegate = nil;
    [_search release]; [_message release]; [_results release]; [_queue release];
    [_waveSeedTrackID release];
    _selection.observer = nil; [_selection release];
    [_playButton release]; [_shuffleButton release]; [_currentTrack release]; [_userID release]; [_accountCaption release];
    [_scope release]; [_resultKind release];
    [_likedIDs release]; [_moreLikedButton release];
    [_playbackQueue release];
    [_queueOrigin release];
    [super dealloc];
}
@end
