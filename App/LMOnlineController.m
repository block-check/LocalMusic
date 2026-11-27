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
#import <MediaPlayer/MediaPlayer.h>

static NSString *LMText(id value) {
    return [value isKindOfClass:[NSString class]] ? value : ([value isKindOfClass:[NSNumber class]] ? [value stringValue] : @"");
}

@implementation LMOnlineController
- (void)viewDidLoad {
    [super viewDidLoad];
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
    [_scope addTarget:self action:@selector(scopeChanged) forControlEvents:UIControlEventValueChanged];
    [header addSubview:_scope];
    self.tableView.tableHeaderView = header;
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
    UIBarButtonItem *previous = [LMVisualAssets buttonWithAsset:@"player_prev" label:@"Previous Track" target:self action:@selector(previous)];
    UIBarButtonItem *next = [LMVisualAssets buttonWithAsset:@"player_next" label:@"Next Track" target:self action:@selector(next)];
    UIBarButtonItem *space = [[[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemFlexibleSpace target:nil action:NULL] autorelease];
    UIBarButtonItem *space2 = [[[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemFlexibleSpace target:nil action:NULL] autorelease];
    UIBarButtonItem *lyrics = [[[UIBarButtonItem alloc] initWithTitle:@"Player" style:UIBarButtonItemStyleBordered target:self action:@selector(showNowPlaying)] autorelease];
#if LM_ENABLE_LOCAL_LIBRARY
    UIBarButtonItem *save = [LMVisualAssets buttonWithAsset:@"download_icon" label:@"Save for Offline" target:self action:@selector(downloadCurrent)];
    self.toolbarItems = [NSArray arrayWithObjects:previous, space, _playButton, space2, next, save, lyrics, nil];
#else
    self.toolbarItems = [NSArray arrayWithObjects:previous, space, _playButton, space2, next, lyrics, nil];
#endif
    [self.navigationController setToolbarHidden:NO];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(ended:) name:AVPlayerItemDidPlayToEndTimeNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(otherPlayback:) name:@"LMLocalWillPlay" object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(interrupted:) name:AVAudioSessionInterruptionNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(routeChanged:) name:AVAudioSessionRouteChangeNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(publishCurrentTrack:) name:@"LMRequestNowPlaying" object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(queueOptionsChanged:) name:@"LMQueueOptionsChanged" object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(accountAuthorized:) name:@"LMAccountAuthorized" object:nil];
    if ([[LMCredentials token] length]) [self loadAccountAndLikes:NO];
}
- (BOOL)canBecomeFirstResponder { return YES; }
- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    [self becomeFirstResponder];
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
    self.navigationItem.prompt = nil;
    [self error:error];
    NSString *message = error ? [NSString stringWithFormat:@"%@\n(%@: %ld)",
        [error localizedDescription], error.domain, (long)error.code] : @"The audio stream could not be started.";
    UIAlertView *alert = [[[UIAlertView alloc] initWithTitle:@"Playback Error" message:message
        delegate:nil cancelButtonTitle:@"OK" otherButtonTitles:nil] autorelease];
    [alert show];
}
- (void)showTracks:(id)tracks {
    [self showItems:tracks kind:@"tracks"];
}
- (void)showItems:(id)tracks kind:(NSString *)kind {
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
- (void)scopeChanged { [self dismissKeyboard]; if ([_search.text length]) [self searchBarSearchButtonClicked:_search]; }
- (void)clearLikedPages { [_likedIDs release]; _likedIDs = nil; _likedCursor = 0; _loadingLikedPage = NO; _moreLikedButton.hidden = YES; }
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
    [self clearLikedPages];
    NSUInteger generation = ++_generation;
    _message.text = @"Searching…";
    NSString *kind = [[NSArray arrayWithObjects:@"tracks", @"artists", @"albums", @"playlists", nil] objectAtIndex:_scope.selectedSegmentIndex];
    [[LMAPIClient sharedClient] searchText:text type:kind completion:^(id result, NSError *error) {
        if (generation != _generation) return;
        if (error) { [self error:error]; return; }
        id tracks = [result isKindOfClass:[NSDictionary class]] ? [result objectForKey:kind] : nil;
        [self showItems:[tracks isKindOfClass:[NSDictionary class]] ? [tracks objectForKey:@"results"] : nil kind:kind];
    }];
}
- (void)account {
    UIActionSheet *menu = [[[UIActionSheet alloc] initWithTitle:@"Account" delegate:self cancelButtonTitle:nil destructiveButtonTitle:nil otherButtonTitles:@"Sign In with Yandex", @"Enter OAuth Token", @"Sign Out", nil] autorelease];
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
    [self loadAccountAndLikes:NO];
}
- (void)resetAccountState {
    self.navigationItem.prompt = nil;
    ++_generation;
    [self clearLikedPages];
    ++_playGeneration;
    [_download cancel];
    [_player pause];
    [self stopObservingItem];
    [_player replaceCurrentItemWithPlayerItem:nil];
    [_proxy stop]; [_proxy release]; _proxy = nil;
    [_queue release]; _queue = nil; _queueIndex = -1;
    [_playbackQueue release]; _playbackQueue = nil;
    [_currentTrack release]; _currentTrack = nil;
    [_userID release]; _userID = nil;
    [MPNowPlayingInfoCenter defaultCenter].nowPlayingInfo = nil;
    [self showTracks:nil];
}
- (void)accountAuthorized:(NSNotification *)notification {
    [self resetAccountState];
    [self loadAccountAndLikes:NO];
}
- (void)loadAccountAndLikes:(BOOL)loadLikes {
    NSUInteger generation = ++_generation;
    _message.text = @"Checking account…";
    [[LMAPIClient sharedClient] accountStatusWithCompletion:^(id result, NSError *error) {
        if (generation != _generation) return;
        if (error) { [self error:error]; return; }
        id account = [result isKindOfClass:[NSDictionary class]] ? [result objectForKey:@"account"] : nil;
        [_userID release]; _userID = [LMText([account isKindOfClass:[NSDictionary class]] ? [account objectForKey:@"uid"] : nil) copy];
        _message.text = [_userID length] ? @"Signed in. Search for music to get started." : @"Could not load your account.";
        if (loadLikes && [_userID length]) [self requestLikes:generation];
    }];
}
- (void)requestLikes:(NSUInteger)generation {
    _message.text = @"Loading liked tracks…";
    [[LMAPIClient sharedClient] likedTracksForUserID:_userID completion:^(id result, NSError *error) {
        if (generation != _generation) return;
        if (error) { [self error:error]; return; }
        id library = [result isKindOfClass:[NSDictionary class]] ? [result objectForKey:@"library"] : nil;
        id refs = [library isKindOfClass:[NSDictionary class]] ? [library objectForKey:@"tracks"] : nil;
        NSMutableArray *ids = [NSMutableArray array];
        if ([refs isKindOfClass:[NSArray class]]) {
            for (id ref in refs) {
                if ([ref isKindOfClass:[NSDictionary class]]) {
                    NSString *trackID = LMText([ref objectForKey:@"id"]);
                    if ([trackID length]) [ids addObject:trackID];
                }
            }
        }
        [self clearLikedPages]; _likedIDs = [ids copy];
        [self showTracks:nil];
        [self moreLiked];
    }];
}
- (void)liked { [self clearLikedPages]; [self loadAccountAndLikes:YES]; }
- (void)moreLiked {
    if (_loadingLikedPage || _likedCursor >= [_likedIDs count]) return;
    NSUInteger generation = _generation;
    NSUInteger count = MIN((NSUInteger)100, [_likedIDs count] - _likedCursor);
    NSArray *ids = [_likedIDs subarrayWithRange:NSMakeRange(_likedCursor, count)];
    _loadingLikedPage = YES; _moreLikedButton.enabled = NO;
    _message.text = @"Loading more tracks…";
    [[LMAPIClient sharedClient] tracksForIDs:ids completion:^(id tracks, NSError *error) {
        if (generation != _generation) return;
        _loadingLikedPage = NO; _moreLikedButton.enabled = YES;
        if (error) { [self error:error]; _moreLikedButton.hidden = NO; return; }
        _likedCursor += count;
        NSArray *combined = [tracks isKindOfClass:[NSArray class]] ? [_results arrayByAddingObjectsFromArray:tracks] : _results;
        [self showTracks:combined];
        _moreLikedButton.hidden = _likedCursor >= [_likedIDs count];
        _message.text = [NSString stringWithFormat:@"Loaded: %lu of %lu", (unsigned long)_likedCursor, (unsigned long)[_likedIDs count]];
    }];
}
- (void)libraryActions {
    UIActionSheet *menu = [[[UIActionSheet alloc] initWithTitle:@"Collection and Queue" delegate:self cancelButtonTitle:nil destructiveButtonTitle:nil otherButtonTitles:@"Liked Tracks", @"Playlists", @"My Wave", @"Toggle Shuffle", @"Change Repeat Mode", nil] autorelease];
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
        return;
    }
    if (buttonIndex == 0) [self liked];
    else if (buttonIndex == 1) [self personalPlaylists];
    else if (buttonIndex == 2) [self loadWave];
    else if (buttonIndex == 3) {
        NSUserDefaults *settings = [NSUserDefaults standardUserDefaults];
        [settings setBool:![settings boolForKey:@"shuffle"] forKey:@"shuffle"];
        [[NSNotificationCenter defaultCenter] postNotificationName:@"LMQueueOptionsChanged" object:self];
        _message.text = [settings boolForKey:@"shuffle"] ? @"Shuffle on." : @"Shuffle off.";
    } else if (buttonIndex == 4) {
        NSUserDefaults *settings = [NSUserDefaults standardUserDefaults];
        NSInteger mode = ([settings integerForKey:@"repeatMode"] + 1) % 3;
        [settings setInteger:mode forKey:@"repeatMode"];
        [[NSNotificationCenter defaultCenter] postNotificationName:@"LMQueueOptionsChanged" object:self];
        _message.text = [[NSArray arrayWithObjects:@"Repeat off.", @"Repeat one.", @"Repeat all.", nil] objectAtIndex:mode];
    }
}
- (void)queueOptionsChanged:(NSNotification *)notification {
    NSUserDefaults *settings = [NSUserDefaults standardUserDefaults];
    _playbackQueue.shuffled = [settings boolForKey:@"shuffle"];
    _playbackQueue.repeatMode = (LMRepeatMode)[settings integerForKey:@"repeatMode"];
}
- (void)replaceQueue:(NSArray *)tracks startIndex:(NSInteger)index {
    [_queue release]; _queue = [tracks copy];
    [_playbackQueue release]; _playbackQueue = [[LMPlaybackQueue alloc] initWithTracks:tracks startIndex:index];
    [self queueOptionsChanged:nil];
}
- (void)personalPlaylists {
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
- (void)loadWave {
    [self clearLikedPages];
    NSUInteger generation = ++_generation;
    NSUInteger playback = ++_playGeneration;
    _message.text = @"Loading My Wave…";
    NSString *afterID = LMText([_currentTrack objectForKey:@"id"]);
    [[LMCatalogClient sharedClient] waveTracksAfterID:[afterID length] ? afterID : nil completion:^(id tracks, NSError *error) {
        if (generation != _generation || playback != _playGeneration) return;
        if (error) { [self error:error]; return; }
        [self showTracks:tracks];
        if (![_results count]) return;
        [self replaceQueue:_results startIndex:0]; _waveMode = YES;
        [self playIndex:0];
    }];
}
- (void)playIndex:(NSInteger)index {
    if (index < 0 || (NSUInteger)index >= [_queue count]) return;
    _queueIndex = index;
    [_playbackQueue selectIndex:index];
    NSDictionary *track = [_queue objectAtIndex:index];
    NSUInteger generation = ++_playGeneration;
    _message.text = @"Preparing stream…";
    self.navigationItem.prompt = @"Preparing stream…";
    [[LMAPIClient sharedClient] streamURLForTrackID:LMText([track objectForKey:@"id"]) completion:^(id result, NSError *error) {
        if (generation != _playGeneration) return;
        if (error) { [self playbackError:error]; return; }
        if (![result isKindOfClass:[NSURL class]]) { [self playbackError:nil]; return; }
        NSError *proxyError = nil;
        LMStreamProxy *nextProxy = [[LMStreamProxy alloc] initWithTrackID:LMText([track objectForKey:@"id"]) initialURL:result error:&proxyError];
        if (!nextProxy) { [self playbackError:proxyError]; return; }
        [_player pause];
        [_proxy stop]; [_proxy release]; _proxy = nextProxy;
        [self playLocalFile:_proxy.localURL track:track];
    }];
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
    [item addObserver:self forKeyPath:@"status" options:NSKeyValueObservingOptionNew | NSKeyValueObservingOptionInitial context:self];
    [_currentTrack release]; _currentTrack = [track copy];
    [[NSNotificationCenter defaultCenter] postNotificationName:@"LMNowPlayingChanged" object:track];
    [_player play];
    _playButton.title = @"Pause";
    _message.text = LMText([track objectForKey:@"title"]);
    [MPNowPlayingInfoCenter defaultCenter].nowPlayingInfo = [NSDictionary dictionaryWithObject:LMText([track objectForKey:@"title"]) forKey:MPMediaItemPropertyTitle];
}
- (void)stopObservingItem {
    if (_player.currentItem) [_player.currentItem removeObserver:self forKeyPath:@"status" context:self];
}
- (void)showNowPlaying {
    [self dismissKeyboard];
    if (!_currentTrack) { _message.text = @"Choose a track first."; return; }
    if ([self.navigationController.topViewController isKindOfClass:[LMNowPlayingController class]]) return;
    LMNowPlayingController *controller = [[[LMNowPlayingController alloc] initWithPlayer:_player track:_currentTrack] autorelease];
    controller.toolbarItems = self.toolbarItems;
    [self.navigationController pushViewController:controller animated:YES];
}
- (void)publishCurrentTrack:(NSNotification *)notification {
    if (_currentTrack) [[NSNotificationCenter defaultCenter] postNotificationName:@"LMNowPlayingChanged" object:_currentTrack];
}
- (void)observeValueForKeyPath:(NSString *)keyPath ofObject:(id)object change:(NSDictionary *)change context:(void *)context {
    if (context == self) {
        if (![NSThread isMainThread]) [self performSelectorOnMainThread:@selector(playerItemStatusChanged:) withObject:object waitUntilDone:NO];
        else [self playerItemStatusChanged:object];
    } else [super observeValueForKeyPath:keyPath ofObject:object change:change context:context];
}
- (void)playerItemStatusChanged:(AVPlayerItem *)item {
    if (item != _player.currentItem) return;
    if (item.status == AVPlayerItemStatusFailed) { [_player pause]; _playButton.title = @"Play"; [self playbackError:item.error]; }
    else if (item.status == AVPlayerItemStatusReadyToPlay) self.navigationItem.prompt = nil;
}
- (void)togglePlay {
    [self dismissKeyboard];
    if (!_player.currentItem) { [self pauseOnline]; return; }
    if (_player.rate > 0) [self pauseOnline];
    else [self resumeOnline];
}
- (void)pauseOnline { ++_playGeneration; self.navigationItem.prompt = nil; [_player pause]; _playButton.title = @"Play"; }
- (void)resumeOnline {
    if (!_player.currentItem) return;
    ++_playGeneration;
    NSError *error = nil;
    if (![[AVAudioSession sharedInstance] setActive:YES error:&error]) { [self playbackError:error]; return; }
    [[NSNotificationCenter defaultCenter] postNotificationName:@"LMOnlineWillPlay" object:self];
    [_player play]; _playButton.title = @"Pause";
}
- (void)previous { [self dismissKeyboard]; NSInteger index = [_playbackQueue previousIndex]; if (_playbackQueue && index >= 0) [self playIndex:index]; }
- (void)next { [self dismissKeyboard]; NSInteger index = [_playbackQueue nextIndexAutomatically:NO]; if (_playbackQueue && index >= 0) [self playIndex:index]; else if (_waveMode) [self loadWave]; }
- (void)ended:(NSNotification *)notification {
    if (notification.object != _player.currentItem) return;
    NSInteger index = _playbackQueue ? [_playbackQueue nextIndexAutomatically:YES] : -1;
    if (index >= 0) [self playIndex:index];
    else if (_waveMode) [self loadWave];
    else _playButton.title = @"Play";
}
- (void)otherPlayback:(NSNotification *)notification { ++_playGeneration; self.navigationItem.prompt = nil; [_player pause]; _playButton.title = @"Play"; }
- (void)interrupted:(NSNotification *)notification {
    if (![NSThread isMainThread]) { [self performSelectorOnMainThread:@selector(interrupted:) withObject:notification waitUntilDone:NO]; return; }
    if ([[[notification userInfo] objectForKey:AVAudioSessionInterruptionTypeKey] unsignedIntegerValue] == AVAudioSessionInterruptionTypeBegan) [self otherPlayback:notification];
}
- (void)routeChanged:(NSNotification *)notification {
    if (![NSThread isMainThread]) { [self performSelectorOnMainThread:@selector(routeChanged:) withObject:notification waitUntilDone:NO]; return; }
    if ([[[notification userInfo] objectForKey:AVAudioSessionRouteChangeReasonKey] unsignedIntegerValue] == AVAudioSessionRouteChangeReasonOldDeviceUnavailable) [self otherPlayback:notification];
}
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section { return [_results count]; }
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"OnlineTrack"];
    if (!cell) cell = [[[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"OnlineTrack"] autorelease];
    NSDictionary *track = [_results objectAtIndex:indexPath.row];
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
    if (![_resultKind isEqualToString:@"tracks"]) {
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
    _waveMode = NO;
    [self replaceQueue:_results startIndex:indexPath.row];
    [self playIndex:indexPath.row];
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    [_search resignFirstResponder];
}
- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [_menuDismissTap.view removeGestureRecognizer:_menuDismissTap];
    _menuDismissTap.delegate = nil;
    [_menuDismissTap release];
    _activeMenu.delegate = nil;
    [_activeMenu dismissWithClickedButtonIndex:-1 animated:NO];
    [_activeMenu release];
    [self stopObservingItem];
    [_player pause]; [_player release];
    [_proxy stop]; [_proxy release];
    [_download cancel]; [_download release];
    _search.delegate = nil;
    [_search release]; [_message release]; [_results release]; [_queue release];
    [_playButton release]; [_currentTrack release]; [_userID release];
    [_scope release]; [_resultKind release];
    [_likedIDs release]; [_moreLikedButton release];
    [_playbackQueue release];
    [super dealloc];
}
@end
