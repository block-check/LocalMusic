#import "LPLibraryController.h"

@implementation LPLibraryController

- (id)initWithStyle:(UITableViewStyle)style {
    if ((self = [super initWithStyle:style])) {
        _currentIndex = -1;
        _documents = [[NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES) objectAtIndex:0] copy];
        _tracks = [[NSArray alloc] init];
        _visibleTracks = [[NSArray alloc] init];
        _query = [@"" copy];
        [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(applicationBecameActive:) name:UIApplicationDidBecomeActiveNotification object:nil];
        [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(audioInterrupted:) name:AVAudioSessionInterruptionNotification object:nil];
        [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(audioRouteChanged:) name:AVAudioSessionRouteChangeNotification object:nil];
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"Local Music";
    self.navigationItem.rightBarButtonItem = [[[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemRefresh target:self action:@selector(reloadLibrary)] autorelease];
    _searchBar = [[UISearchBar alloc] initWithFrame:CGRectMake(0, 0, 320, 44)];
    _searchBar.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    _searchBar.placeholder = @"Поиск по имени файла";
    _searchBar.delegate = self;
    _searchBar.showsCancelButton = YES;
    self.tableView.tableHeaderView = _searchBar;
    _statusLabel = [[UILabel alloc] initWithFrame:CGRectMake(0, 0, 320, 100)];
    _statusLabel.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    _statusLabel.numberOfLines = 4;
    _statusLabel.textAlignment = NSTextAlignmentCenter;
    _statusLabel.font = [UIFont systemFontOfSize:14];
    self.tableView.tableFooterView = _statusLabel;
    UIBarButtonItem *previous = [[[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemRewind target:self action:@selector(previousTrack)] autorelease];
    _playButton = [[UIBarButtonItem alloc] initWithTitle:@"Играть" style:UIBarButtonItemStyleBordered target:self action:@selector(togglePlayback)];
    UIBarButtonItem *next = [[[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemFastForward target:self action:@selector(nextTrack)] autorelease];
    UIBarButtonItem *space = [[[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemFlexibleSpace target:nil action:NULL] autorelease];
    UIBarButtonItem *space2 = [[[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemFlexibleSpace target:nil action:NULL] autorelease];
    self.toolbarItems = [NSArray arrayWithObjects:previous, space, _playButton, space2, next, nil];
    [self.navigationController setToolbarHidden:NO animated:NO];
    [self reloadLibrary];
}

- (void)showError:(NSString *)message {
    UIAlertView *alert = [[[UIAlertView alloc] initWithTitle:@"Не удалось воспроизвести" message:message delegate:nil cancelButtonTitle:@"OK" otherButtonTitles:nil] autorelease];
    [alert show];
}

- (void)applicationBecameActive:(NSNotification *)notification { [self reloadLibrary]; }

- (void)updateStatus {
    _playButton.title = [_player isPlaying] ? @"Пауза" : @"Играть";
    if (_player && _currentIndex >= 0 && (NSUInteger)_currentIndex < [_tracks count]) {
        _statusLabel.text = [NSString stringWithFormat:@"%@\n%@", [[_tracks objectAtIndex:_currentIndex] lastPathComponent], [_player isPlaying] ? @"Воспроизведение" : @"Пауза / остановлено"];
    } else if ([_tracks count] == 0) {
        _statusLabel.text = @"Добавьте MP3, M4A, AAC, WAV, AIFF или CAF\nв Documents приложения через обмен файлами.\nПосле копирования нажмите обновление.";
    } else {
        _statusLabel.text = [NSString stringWithFormat:@"Файлов: %lu\nВыберите трек для воспроизведения.", (unsigned long)[_tracks count]];
    }
    [self.tableView reloadData];
}

- (void)applyFilter {
    NSMutableArray *matches = [NSMutableArray array];
    for (NSString *path in _tracks) {
        NSString *relative = [path substringFromIndex:[_documents length] + 1];
        if ([_query length] == 0 || [relative rangeOfString:_query options:NSCaseInsensitiveSearch | NSDiacriticInsensitiveSearch].location != NSNotFound) {
            [matches addObject:path];
        }
    }
    [_visibleTracks release];
    _visibleTracks = [matches copy];
    [self.tableView reloadData];
}

- (void)reloadLibrary {
    NSString *current = nil;
    if (_currentIndex >= 0 && (NSUInteger)_currentIndex < [_tracks count]) current = [[_tracks objectAtIndex:_currentIndex] retain];
    NSFileManager *manager = [NSFileManager defaultManager];
    NSError *directoryError = nil;
    if (![manager createDirectoryAtPath:_documents withIntermediateDirectories:YES attributes:nil error:&directoryError]) {
        [self showError:[directoryError localizedDescription]];
        [current release];
        return;
    }
    NSSet *extensions = [NSSet setWithObjects:@"mp3", @"m4a", @"aac", @"wav", @"aif", @"aiff", @"caf", nil];
    NSMutableArray *found = [NSMutableArray array];
    NSDirectoryEnumerator *enumerator = [manager enumeratorAtPath:_documents];
    NSString *relative;
    while ((relative = [enumerator nextObject])) {
        NSString *path = [_documents stringByAppendingPathComponent:relative];
        NSDictionary *attributes = [manager attributesOfItemAtPath:path error:NULL];
        NSString *type = [attributes objectForKey:NSFileType];
        if ([type isEqualToString:NSFileTypeSymbolicLink]) {
            [enumerator skipDescendants];
            continue;
        }
        if (![type isEqualToString:NSFileTypeRegular] || ![extensions containsObject:[[relative pathExtension] lowercaseString]]) continue;
        // Do not follow links outside the app's Documents directory.
        NSString *resolved = [path stringByResolvingSymlinksInPath];
        NSString *root = [[_documents stringByResolvingSymlinksInPath] stringByAppendingString:@"/"];
        if ([resolved hasPrefix:root]) [found addObject:path];
    }
    [found sortUsingSelector:@selector(localizedCaseInsensitiveCompare:)];
    [_tracks release];
    _tracks = [found copy];
    NSUInteger index = current ? [_tracks indexOfObject:current] : NSNotFound;
    if (index == NSNotFound) {
        [_player stop];
        _player.delegate = nil;
        [_player release];
        _player = nil;
        _currentIndex = -1;
    } else {
        _currentIndex = (NSInteger)index;
    }
    [current release];
    [self applyFilter];
    [self updateStatus];
}

- (void)playIndex:(NSInteger)index {
    if (index < 0 || (NSUInteger)index >= [_tracks count]) return;
    [_searchBar resignFirstResponder];
    NSError *error = nil;
    AVAudioSession *session = [AVAudioSession sharedInstance];
    if (![session setCategory:AVAudioSessionCategoryPlayback error:&error] || ![session setActive:YES error:&error]) {
        [self showError:[error localizedDescription]];
        return;
    }
    AVAudioPlayer *candidate = [[AVAudioPlayer alloc] initWithContentsOfURL:[NSURL fileURLWithPath:[_tracks objectAtIndex:index]] error:&error];
    if (!candidate || ![candidate prepareToPlay]) {
        [candidate release];
        [self showError:error ? [error localizedDescription] : @"Формат файла не поддерживается или файл повреждён."];
        return;
    }
    [_player stop];
    _player.delegate = nil;
    [_player release];
    _player = candidate;
    _player.delegate = self;
    _currentIndex = index;
    if (![_player play]) [self showError:@"Аудиосистема отказала в запуске воспроизведения."];
    [self updateStatus];
}

- (void)togglePlayback {
    if ([_player isPlaying]) {
        [_player pause];
    } else if (_player) {
        NSError *error = nil;
        if (![[AVAudioSession sharedInstance] setActive:YES error:&error] || ![_player play]) {
            [self showError:error ? [error localizedDescription] : @"Не удалось продолжить воспроизведение."];
        }
    } else if ([_visibleTracks count]) {
        [self playIndex:(NSInteger)[_tracks indexOfObject:[_visibleTracks objectAtIndex:0]]];
    }
    [self updateStatus];
}

- (void)previousTrack {
    if (_player.currentTime > 3.0) {
        _player.currentTime = 0;
    } else if (_currentIndex > 0) {
        [self playIndex:_currentIndex - 1];
    }
}

- (void)nextTrack {
    if (_currentIndex < 0) { [self togglePlayback]; return; }
    if ((NSUInteger)(_currentIndex + 1) < [_tracks count]) [self playIndex:_currentIndex + 1];
}

- (void)audioPlayerDidFinishPlaying:(AVAudioPlayer *)player successfully:(BOOL)flag {
    if (!flag) { [self showError:@"Не удалось декодировать аудиофайл."]; [self updateStatus]; return; }
    if ((NSUInteger)(_currentIndex + 1) < [_tracks count]) [self nextTrack];
    else { _player.currentTime = 0; [self updateStatus]; }
}

- (void)audioPlayerDecodeErrorDidOccur:(AVAudioPlayer *)player error:(NSError *)error {
    [_player stop];
    [self updateStatus];
    [self showError:error ? [error localizedDescription] : @"Ошибка декодирования аудио."];
}

- (void)audioInterrupted:(NSNotification *)notification {
    if ([[[notification userInfo] objectForKey:AVAudioSessionInterruptionTypeKey] unsignedIntegerValue] == AVAudioSessionInterruptionTypeBegan) [_player pause];
    // Resume only on explicit user action after calls and other interruptions.
    [self updateStatus];
}

- (void)audioRouteChanged:(NSNotification *)notification {
    if ([[[notification userInfo] objectForKey:AVAudioSessionRouteChangeReasonKey] unsignedIntegerValue] == AVAudioSessionRouteChangeReasonOldDeviceUnavailable) {
        [_player pause];
        [self updateStatus];
    }
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section { return [_visibleTracks count]; }

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"Track"];
    if (!cell) cell = [[[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"Track"] autorelease];
    NSString *path = [_visibleTracks objectAtIndex:indexPath.row];
    cell.textLabel.text = [[path lastPathComponent] stringByDeletingPathExtension];
    cell.detailTextLabel.text = [path substringFromIndex:[_documents length] + 1];
    BOOL current = _currentIndex >= 0 && (NSUInteger)_currentIndex < [_tracks count] && [path isEqualToString:[_tracks objectAtIndex:_currentIndex]];
    cell.accessoryType = current ? UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryNone;
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    NSString *path = [_visibleTracks objectAtIndex:indexPath.row];
    [self playIndex:(NSInteger)[_tracks indexOfObject:path]];
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
}

- (void)searchBar:(UISearchBar *)searchBar textDidChange:(NSString *)searchText {
    [_query release];
    _query = [searchText copy];
    [self applyFilter];
}

- (void)searchBarSearchButtonClicked:(UISearchBar *)searchBar { [searchBar resignFirstResponder]; }
- (void)searchBarCancelButtonClicked:(UISearchBar *)searchBar {
    searchBar.text = @"";
    [self searchBar:searchBar textDidChange:@""];
    [searchBar resignFirstResponder];
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    _player.delegate = nil;
    [_player stop];
    [_player release];
    _searchBar.delegate = nil;
    [_searchBar release];
    [_statusLabel release];
    [_playButton release];
    [_tracks release];
    [_visibleTracks release];
    [_documents release];
    [_query release];
    [super dealloc];
}
@end
