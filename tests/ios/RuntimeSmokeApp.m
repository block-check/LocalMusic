/* Isolated iOS runtime fixture. Uses real UIKit, AVPlayer, Security and the
 * production NowPlaying controller and loopback streaming proxy. External
 * HTTPS is a delayed synthetic MP3 fixture; no genuine credentials are used. */
#import <UIKit/UIKit.h>
#import <AVFoundation/AVFoundation.h>
#import <Security/Security.h>
#import <dispatch/dispatch.h>
#import <CoreMedia/CoreMedia.h>
#import "LMNowPlayingController.h"
#import "LMContentClient.h"
#import "LMCredentials.h"
#import "LMStreamProxy.h"
#import "LMHTTPTransport.h"
#import "LMHTTPRules.h"
#include <math.h>
#include <unistd.h>

static NSData *fixtureMP3;
static NSMutableIndexSet *fixtureCoverage;
static NSUInteger fixtureSentBytes, fixtureRangeRequests, fixtureRequests, fixtureCompleted, fixtureErrors;
static double fixtureFirstChunk = -1, fixtureLastChunk = -1;

static NSData *LMSmokeMP3(void) {
    @synchronized([LMHTTPTransport class]) {
        if (!fixtureMP3) fixtureMP3 = [[NSData alloc] initWithContentsOfFile:[[NSBundle mainBundle] pathForResource:@"test-tone" ofType:@"mp3"]];
        if (!fixtureCoverage) fixtureCoverage = [[NSMutableIndexSet alloc] init];
        return [[fixtureMP3 retain] autorelease];
    }
}
static NSDictionary *LMSmokeStreamStats(void) {
    @synchronized([LMHTTPTransport class]) {
        return [NSDictionary dictionaryWithObjectsAndKeys:
            [NSNumber numberWithUnsignedInteger:[fixtureMP3 length]], @"fixture_bytes",
            [NSNumber numberWithUnsignedInteger:fixtureSentBytes], @"sent_bytes",
            [NSNumber numberWithUnsignedInteger:[fixtureCoverage count]], @"unique_sent_bytes",
            [NSNumber numberWithUnsignedInteger:fixtureRequests], @"upstream_requests",
            [NSNumber numberWithUnsignedInteger:fixtureRangeRequests], @"range_requests",
            [NSNumber numberWithUnsignedInteger:fixtureCompleted], @"completed_responses",
            [NSNumber numberWithUnsignedInteger:fixtureErrors], @"fixture_errors",
            [NSNumber numberWithDouble:fixtureFirstChunk], @"first_chunk_timestamp",
            [NSNumber numberWithDouble:fixtureLastChunk], @"last_chunk_timestamp", nil];
    }
}

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wincomplete-implementation"
@implementation LMHTTPTransport
+ (NSOperation *)sendRequest:(NSURLRequest *)request completion:(LMHTTPCompletion)completion {
    @synchronized(self) { ++fixtureErrors; }
    dispatch_async(dispatch_get_main_queue(), ^{ if (completion) completion(nil, nil,
        [NSError errorWithDomain:@"RuntimeSmoke.UnexpectedExternalRequest" code:1 userInfo:nil]); });
    return nil;
}
+ (NSOperation *)downloadURL:(NSURL *)url toPath:(NSString *)path completion:(LMHTTPCompletion)completion {
    return [self sendRequest:[NSURLRequest requestWithURL:url] completion:completion];
}
+ (BOOL)streamRequest:(NSURLRequest *)request response:(BOOL (^)(NSHTTPURLResponse *))response data:(BOOL (^)(NSData *))data cancelled:(BOOL (^)(void))cancelled error:(NSError **)error {
    NSData *file = LMSmokeMP3();
    NSURL *url = request.URL;
    if (!file.length || ![url.host isEqualToString:@"fixture.storage.yandex.net"] ||
        ![url.scheme isEqualToString:@"https"] || [request valueForHTTPHeaderField:@"Authorization"]) {
        @synchronized(self) { ++fixtureErrors; }
        if (error) *error = [NSError errorWithDomain:@"RuntimeSmoke.BadFixtureRequest" code:1 userInfo:nil];
        return NO;
    }
    unsigned long long total = file.length, start = 0, end = total - 1;
    NSInteger status = 200;
    NSString *range = [request valueForHTTPHeaderField:@"Range"];
    @synchronized(self) { ++fixtureRequests; if (range) ++fixtureRangeRequests; }
    if (range) {
        status = 206;
        if (!LMValidByteRange([range UTF8String])) { @synchronized(self) { ++fixtureErrors; } return NO; }
        NSString *specification = [range substringFromIndex:6];
        NSRange dash = [specification rangeOfString:@"-"];
        NSString *left = [specification substringToIndex:dash.location], *right = [specification substringFromIndex:dash.location + 1];
        if (![left length]) { unsigned long long suffix = 0; LMParseUnsigned([right UTF8String], &suffix); start = suffix >= total ? 0 : total - suffix; }
        else {
            LMParseUnsigned([left UTF8String], &start);
            if ([right length]) LMParseUnsigned([right UTF8String], &end);
            if (end >= total) end = total - 1;
        }
        if (start >= total || end < start) status = 416;
    }
    NSMutableDictionary *headers = [NSMutableDictionary dictionaryWithObjectsAndKeys:@"audio/mpeg", @"Content-Type", @"bytes", @"Accept-Ranges", nil];
    if (status == 416) {
        [headers setObject:[NSString stringWithFormat:@"bytes */%llu", total] forKey:@"Content-Range"];
        [headers setObject:@"0" forKey:@"Content-Length"];
    } else {
        [headers setObject:[NSString stringWithFormat:@"%llu", end - start + 1] forKey:@"Content-Length"];
        if (status == 206) [headers setObject:[NSString stringWithFormat:@"bytes %llu-%llu/%llu", start, end, total] forKey:@"Content-Range"];
    }
    NSHTTPURLResponse *reply = [[[NSHTTPURLResponse alloc] initWithURL:url statusCode:status HTTPVersion:@"HTTP/1.1" headerFields:headers] autorelease];
    if (!response(reply) || status == 416) return NO;
    for (unsigned long long offset = start; offset <= end;) {
        if (cancelled && cancelled()) return NO;
        NSUInteger count = (NSUInteger)MIN(4096ULL, end - offset + 1);
        NSData *chunk = [file subdataWithRange:NSMakeRange((NSUInteger)offset, count)];
        if (!data(chunk)) return NO;
        @synchronized(self) {
            fixtureSentBytes += count;
            [fixtureCoverage addIndexesInRange:NSMakeRange((NSUInteger)offset, count)];
            double now = [[NSDate date] timeIntervalSince1970];
            if (fixtureFirstChunk < 0) fixtureFirstChunk = now;
            fixtureLastChunk = now;
        }
        offset += count;
        /* ~13KB/s versus an 8KB/s MP3: enough to play in real time while
         * keeping the 15-second file incomplete for roughly nine seconds. */
        if (offset <= end) for (int i = 0; i < 6; ++i) {
            usleep(50000); if (cancelled && cancelled()) return NO;
        }
    }
    @synchronized(self) { ++fixtureCompleted; }
    return YES;
}
@end
#pragma clang diagnostic pop

@interface LMSmokeCredentials : LMCredentials
+ (NSMutableDictionary *)query;
@end
@implementation LMSmokeCredentials
+ (NSMutableDictionary *)query {
    return [NSMutableDictionary dictionaryWithObjectsAndKeys:(id)kSecClassGenericPassword, (id)kSecClass,
            @"org.localmusic.legacy.smoke.oauth", (id)kSecAttrService,
            @"runtime-fixture", (id)kSecAttrAccount, nil];
}
@end

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wincomplete-implementation"
@implementation LMContentClient
+ (LMContentClient *)sharedClient { static LMContentClient *client; if (!client) client = [[self alloc] init]; return client; }
- (void)lyricsForTrackID:(NSString *)trackID completion:(LMAPICompletion)completion {
    dispatch_async(dispatch_get_main_queue(), ^{
        NSMutableArray *lines = [NSMutableArray array];
        for (int i = 0; i < 15; i++) [lines addObject:[NSDictionary dictionaryWithObjectsAndKeys:
            [NSNumber numberWithInt:i], @"time",
#if LM_PROFILE
            [NSString stringWithFormat:@"Трек %@ · тестовая строка %d", trackID, i],
#else
            [NSString stringWithFormat:@"Тестовая строка %d", i],
#endif
            @"text", nil]];
        completion([NSDictionary dictionaryWithObjectsAndKeys:lines, @"lines", @"LRC", @"format", @"Synthetic timing fixture", @"text", nil], nil);
    });
}
- (void)coverForURI:(NSString *)uri completion:(LMAPICompletion)completion {
    dispatch_async(dispatch_get_main_queue(), ^{
        UIGraphicsBeginImageContext(CGSizeMake(200, 200));
#if LM_PROFILE
        NSInteger variant = [[[uri componentsSeparatedByString:@"-"] lastObject] integerValue];
        [[UIColor colorWithHue:fmod(variant * .137, 1.0) saturation:.65 brightness:.7 alpha:1] setFill];
#else
        [[UIColor colorWithRed:0 green:0.55 blue:0.6 alpha:1] setFill];
#endif
        UIRectFill(CGRectMake(0, 0, 200, 200));
        [[UIColor whiteColor] setFill]; UIRectFill(CGRectMake(80, 40, 40, 120));
        NSData *png = UIImagePNGRepresentation(UIGraphicsGetImageFromCurrentImageContext());
        UIGraphicsEndImageContext(); completion(png, nil);
    });
}
@end
#pragma clang diagnostic pop

@interface LMSmokeDelegate : NSObject <UIApplicationDelegate> {
    UIWindow *_window;
    AVPlayer *_player;
    LMNowPlayingController *_controller;
    NSMutableDictionary *_report;
    NSDictionary *_track;
    NSTimer *_timer;
    LMStreamProxy *_proxy;
    BOOL _progressiveObserved;
    BOOL _seekIssued;
    BOOL _seekCompleted;
    BOOL _seekObserved;
    double _firstAudio;
#if LM_PROFILE
    NSInteger _benchmarkState;
    NSUInteger _benchmarkStartedCycles, _benchmarkCompletedCycles;
    NSTimeInterval _benchmarkLaunched, _benchmarkStageStarted, _benchmarkCycleStarted;
    BOOL _benchmarkStreamMarked, _benchmarkComplete, _benchmarkFailed, _initialItemEnded, _stopBenchmarkTimer;
    NSMutableArray *_benchmarkEvents;
#endif
}
@property(nonatomic, retain) UIWindow *window;
#if LM_PROFILE
- (void)benchmarkTickAtTime:(double)time duration:(double)duration;
- (void)benchmarkEvent:(NSString *)event resourcePhase:(NSString *)phase;
- (void)benchmarkSwitchTrack;
- (void)benchmarkFail:(NSString *)reason;
#endif
@end
@implementation LMSmokeDelegate
@synthesize window = _window;
- (BOOL)application:(UIApplication *)application didFinishLaunchingWithOptions:(NSDictionary *)options {
    _firstAudio = -1;
    _report = [[NSMutableDictionary alloc] initWithObjectsAndKeys:@"Runtime smoke: real UIKit/AVPlayer/Keychain/loopback proxy, delayed synthetic MP3 and fixture content", @"scope", nil];
#if LM_PROFILE
    _benchmarkLaunched = [[NSProcessInfo processInfo] systemUptime];
    _benchmarkEvents = [[NSMutableArray alloc] init];
    [_report setObject:_benchmarkEvents forKey:@"benchmark_events"];
    [_report setObject:[NSNumber numberWithBool:YES] forKey:@"fixture_transport"];
    [_report setObject:@"External HTTPS is replaced by an in-memory fixture; these samples do not measure mbedTLS handshake CPU." forKey:@"benchmark_transport_scope"];
    [_report setObject:[NSNumber numberWithInt:20] forKey:@"benchmark_cycles_target"];
    [self benchmarkEvent:@"initial_stream" resourcePhase:@"play"];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(benchmarkItemEnded:) name:AVPlayerItemDidPlayToEndTimeNotification object:nil];
#endif
    NSError *keychainError = nil;
    [LMSmokeCredentials deleteToken];
    BOOL stored = [LMSmokeCredentials setToken:@"isolated-runtime-fixture-token" error:&keychainError];
    BOOL read = [[LMSmokeCredentials token] isEqualToString:@"isolated-runtime-fixture-token"];
    [LMSmokeCredentials deleteToken];
    [_report setObject:[NSNumber numberWithBool:stored] forKey:@"keychain_store"];
    [_report setObject:[NSNumber numberWithBool:read] forKey:@"keychain_read"];
    [_report setObject:[NSNumber numberWithBool:[LMSmokeCredentials token] == nil] forKey:@"keychain_delete"];
    if (keychainError) [_report setObject:[NSNumber numberWithInteger:keychainError.code] forKey:@"keychain_error_code"];
    LMSmokeMP3();
    NSError *proxyError = nil;
    _proxy = [[LMStreamProxy alloc] initWithURL:[NSURL URLWithString:@"https://fixture.storage.yandex.net/synthetic.mp3"] error:&proxyError];
    [_report setObject:[NSNumber numberWithBool:_proxy != nil] forKey:@"proxy_started"];
    if (proxyError) [_report setObject:[NSNumber numberWithInteger:proxyError.code] forKey:@"proxy_error_code"];
    _player = _proxy ? [[AVPlayer alloc] initWithURL:_proxy.localURL] : [[AVPlayer alloc] init];
    _track = [[NSDictionary alloc] initWithObjectsAndKeys:@"1", @"id", @"Synthetic MP3 · 15 секунд", @"title", @"fixture", @"coverUri", nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(publishTrack:) name:@"LMRequestNowPlaying" object:nil];
    _controller = [[LMNowPlayingController alloc] initWithPlayer:_player track:_track];
    _controller.toolbarItems = [NSArray arrayWithObjects:
        [[[UIBarButtonItem alloc] initWithTitle:@"Играть" style:UIBarButtonItemStyleBordered target:self action:@selector(play)] autorelease],
        [[[UIBarButtonItem alloc] initWithTitle:@"Пауза" style:UIBarButtonItemStyleBordered target:self action:@selector(pause)] autorelease], nil];
    UINavigationController *navigation = [[[UINavigationController alloc] initWithRootViewController:_controller] autorelease];
    [navigation setToolbarHidden:NO];
    self.window = [[[UIWindow alloc] initWithFrame:[[UIScreen mainScreen] bounds]] autorelease];
    self.window.rootViewController = navigation; [self.window makeKeyAndVisible];
    NSError *audioError = nil;
    BOOL category = [[AVAudioSession sharedInstance] setCategory:AVAudioSessionCategoryPlayback error:&audioError];
    BOOL active = [[AVAudioSession sharedInstance] setActive:YES error:&audioError];
    [_report setObject:[NSNumber numberWithBool:category && active] forKey:@"audio_session"];
    if (audioError) [_report setObject:[NSNumber numberWithInteger:audioError.code] forKey:@"audio_error_code"];
    _timer = [[NSTimer scheduledTimerWithTimeInterval:0.25 target:self selector:@selector(record) userInfo:nil repeats:YES] retain];
    [self record]; return YES;
}
- (void)publishTrack:(NSNotification *)notification { [[NSNotificationCenter defaultCenter] postNotificationName:@"LMNowPlayingChanged" object:_track]; }
- (void)applicationDidBecomeActive:(UIApplication *)application { [self play]; }
- (void)play {
#if LM_PROFILE
    if (_benchmarkState != 0 || _benchmarkComplete || _benchmarkFailed) return;
#endif
    if (CMTimeGetSeconds(_player.currentTime) >= 14.9) [_player seekToTime:kCMTimeZero]; [_player play];
}
- (void)pause { [_player pause]; }
- (void)record {
    double time = CMTimeGetSeconds(_player.currentTime);
    double duration = CMTimeGetSeconds(_player.currentItem.duration);
    NSDictionary *stream = LMSmokeStreamStats();
    [_report addEntriesFromDictionary:stream];
    NSUInteger delivered = [[stream objectForKey:@"unique_sent_bytes"] unsignedIntegerValue];
    NSUInteger total = [[stream objectForKey:@"fixture_bytes"] unsignedIntegerValue];
    if (isfinite(time) && time > .05 && _player.rate > 0) {
        if (_firstAudio < 0) _firstAudio = [[NSDate date] timeIntervalSince1970];
        if (total && delivered < total) _progressiveObserved = YES;
    }
    if (!_seekIssued && _progressiveObserved && isfinite(time) && time > 1 && isfinite(duration) && duration > 11) {
        _seekIssued = YES;
#if LM_PROFILE
        [self benchmarkEvent:@"initial_seek" resourcePhase:@"seek"];
#endif
        [_player seekToTime:CMTimeMakeWithSeconds(10, 1000) toleranceBefore:kCMTimeZero toleranceAfter:kCMTimeZero completionHandler:^(BOOL finished) {
            dispatch_async(dispatch_get_main_queue(), ^{ _seekCompleted = finished; [_player play]; });
        }];
    }
    if (_seekIssued && _seekCompleted && isfinite(time) && time >= 9.5) _seekObserved = YES;
    [_report setObject:[NSNumber numberWithBool:_progressiveObserved] forKey:@"progressive_observed"];
    [_report setObject:[NSNumber numberWithDouble:_firstAudio] forKey:@"first_audio_timestamp"];
    [_report setObject:[NSNumber numberWithBool:_seekIssued] forKey:@"seek_started"];
    [_report setObject:[NSNumber numberWithBool:_seekCompleted] forKey:@"seek_completed"];
    [_report setObject:[NSNumber numberWithBool:_seekObserved] forKey:@"seek_observed"];
    if (_player.currentItem.error) {
        [_report setObject:_player.currentItem.error.domain forKey:@"player_error_domain"];
        [_report setObject:[NSNumber numberWithInteger:_player.currentItem.error.code] forKey:@"player_error_code"];
    }
    [_report setObject:[NSNumber numberWithDouble:isfinite(time) ? time : -1] forKey:@"time"];
    [_report setObject:[NSNumber numberWithDouble:isfinite(duration) ? duration : -1] forKey:@"duration"];
    [_report setObject:[NSNumber numberWithFloat:_player.rate] forKey:@"rate"];
    [_report setObject:[NSNumber numberWithInteger:_player.currentItem.status] forKey:@"item_status"];
    [_report setObject:[_controller valueForKey:@"highlightedLine"] ?: [NSNull null] forKey:@"highlighted_line"];
    UIImageView *image = [_controller valueForKey:@"artwork"];
    [_report setObject:[NSNumber numberWithBool:image.image != nil] forKey:@"artwork_loaded"];
    [_report setObject:[NSNumber numberWithInteger:[UIApplication sharedApplication].applicationState] forKey:@"application_state"];
#if LM_PROFILE
    [self benchmarkTickAtTime:time duration:duration];
#endif
    NSString *directory = [NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES) objectAtIndex:0];
    [[NSFileManager defaultManager] createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:nil error:NULL];
    NSData *json = [NSJSONSerialization dataWithJSONObject:_report options:NSJSONWritingPrettyPrinted error:NULL];
    [json writeToFile:[directory stringByAppendingPathComponent:@"runtime-smoke.json"] atomically:YES];
#if LM_PROFILE
    if (_stopBenchmarkTimer) { [_timer invalidate]; [_report setObject:[NSNumber numberWithBool:YES] forKey:@"benchmark_timer_stopped"]; }
#endif
}
#if LM_PROFILE
/* Profile-only bounded scenario. Ordinary smoke has none of these state changes.
 * Exact stages live in JSON; sampler-compatible labels remain unchanged:
 * track_switch/content -> coverslyrics, stream -> play, idle -> idle. */
- (void)benchmarkEvent:(NSString *)event resourcePhase:(NSString *)phase {
    NSTimeInterval elapsed = [[NSProcessInfo processInfo] systemUptime] - _benchmarkLaunched;
    if (_benchmarkEvents.count < 128) [_benchmarkEvents addObject:[NSDictionary dictionaryWithObjectsAndKeys:
        event, @"stage", phase, @"resource_phase", [NSNumber numberWithDouble:elapsed], @"elapsed_guest_seconds",
        [NSNumber numberWithUnsignedInteger:_benchmarkStartedCycles], @"cycle_started", nil]];
    [_report setObject:event forKey:@"benchmark_stage"];
    NSString *directory = [NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES) objectAtIndex:0];
    [[NSFileManager defaultManager] createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:nil error:NULL];
    [[phase dataUsingEncoding:NSUTF8StringEncoding] writeToFile:[directory stringByAppendingPathComponent:@"resource-phase.txt"] atomically:YES];
}
- (void)benchmarkItemEnded:(NSNotification *)notification {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{ [self benchmarkItemEnded:notification]; });
        return;
    }
    if (_benchmarkState == 0 && notification.object == _player.currentItem) _initialItemEnded = YES;
}
- (void)benchmarkFail:(NSString *)reason {
    if (_benchmarkFailed || _benchmarkComplete) return;
    _benchmarkFailed = YES; _stopBenchmarkTimer = YES;
    [_report setObject:reason forKey:@"benchmark_error"];
    [_player pause]; [_proxy stop];
    [self benchmarkEvent:@"failed" resourcePhase:@"idle"];
}
- (void)benchmarkSwitchTrack {
    NSError *error = nil;
    LMStreamProxy *next = [[LMStreamProxy alloc] initWithURL:[NSURL URLWithString:@"https://fixture.storage.yandex.net/synthetic.mp3"] error:&error];
    if (!next) { [self benchmarkFail:@"cycle-proxy-error"]; return; }
    [_player pause];
    [_player replaceCurrentItemWithPlayerItem:[AVPlayerItem playerItemWithURL:next.localURL]];
    [_proxy stop]; [_proxy release]; _proxy = next;
    ++_benchmarkStartedCycles;
    [_track release];
    _track = [[NSDictionary alloc] initWithObjectsAndKeys:
        [NSString stringWithFormat:@"%lu", (unsigned long)_benchmarkStartedCycles + 100], @"id",
        [NSString stringWithFormat:@"Synthetic switch %lu", (unsigned long)_benchmarkStartedCycles], @"title",
        [NSString stringWithFormat:@"fixture-cover-%lu", (unsigned long)_benchmarkStartedCycles], @"coverUri", nil];
    _benchmarkCycleStarted = [[NSProcessInfo processInfo] systemUptime]; _benchmarkStreamMarked = NO;
    [self benchmarkEvent:@"track_switch" resourcePhase:@"coverslyrics"];
    [[NSNotificationCenter defaultCenter] postNotificationName:@"LMNowPlayingChanged" object:_track];
    [self benchmarkEvent:@"content" resourcePhase:@"coverslyrics"];
    [_player play];
}
- (void)benchmarkTickAtTime:(double)time duration:(double)duration {
    NSTimeInterval now = [[NSProcessInfo processInfo] systemUptime];
    NSTimeInterval elapsed = now - _benchmarkLaunched;
    if (!_benchmarkComplete && !_benchmarkFailed && (!isfinite(elapsed) || elapsed < 0 || elapsed > 210)) [self benchmarkFail:@"benchmark-clock-or-total-timeout"];
    if (!_benchmarkComplete && !_benchmarkFailed && _player.currentItem.status == AVPlayerItemStatusFailed) [self benchmarkFail:@"player-item-failed"];
    if (!_benchmarkComplete && !_benchmarkFailed) {
        if (_benchmarkState == 0) {
            if (_progressiveObserved && _seekObserved && _seekCompleted && _initialItemEnded) {
                [_report setObject:[NSNumber numberWithInteger:_player.currentItem.status] forKey:@"initial_item_status"];
                [_report setObject:[NSNumber numberWithDouble:isfinite(duration) ? duration : -1] forKey:@"initial_duration"];
                [_report setObject:[NSNumber numberWithDouble:isfinite(time) ? time : -1] forKey:@"initial_final_time"];
                [_player pause]; _benchmarkState = 1; _benchmarkStageStarted = now;
                [self benchmarkEvent:@"idle_before_switches" resourcePhase:@"idle"];
            } else if (elapsed > 85) [self benchmarkFail:@"initial-progressive-seek-end-timeout"];
        } else if (_benchmarkState == 1 && now - _benchmarkStageStarted >= 10) {
            _benchmarkState = 2; [self benchmarkSwitchTrack];
        } else if (_benchmarkState == 2) {
            if (!_benchmarkStreamMarked && now - _benchmarkCycleStarted >= 1) {
                _benchmarkStreamMarked = YES; [self benchmarkEvent:@"stream" resourcePhase:@"play"];
            }
            if (now - _benchmarkCycleStarted >= 5) {
                ++_benchmarkCompletedCycles;
                if (_benchmarkCompletedCycles == 20) {
                    [_player pause]; _benchmarkState = 3; _benchmarkStageStarted = now;
                    [self benchmarkEvent:@"idle_after_switches" resourcePhase:@"idle"];
                } else [self benchmarkSwitchTrack];
            }
        } else if (_benchmarkState == 3 && now - _benchmarkStageStarted >= 15) {
            _benchmarkComplete = YES; _stopBenchmarkTimer = YES; [_player pause];
            [self benchmarkEvent:@"complete" resourcePhase:@"idle"];
        }
    }
    [_report setObject:[NSNumber numberWithBool:_benchmarkComplete] forKey:@"benchmark_complete"];
    [_report setObject:[NSNumber numberWithBool:_benchmarkFailed] forKey:@"benchmark_failed"];
    [_report setObject:[NSNumber numberWithUnsignedInteger:_benchmarkCompletedCycles] forKey:@"benchmark_cycles"];
    [_report setObject:[NSNumber numberWithUnsignedInteger:_benchmarkStartedCycles] forKey:@"benchmark_cycles_started"];
    [_report setObject:[NSNumber numberWithDouble:isfinite(elapsed) ? elapsed : -1] forKey:@"benchmark_elapsed_guest_seconds"];
    [_report setObject:[NSNumber numberWithBool:_stopBenchmarkTimer] forKey:@"benchmark_timer_stopped"];
}
#endif
- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [_timer invalidate]; [_timer release]; [_player pause];
    [_proxy stop]; [_proxy release];
#if LM_PROFILE
    [_benchmarkEvents release];
#endif
    [_player release]; [_controller release]; [_track release]; [_report release]; [_window release]; [super dealloc];
}
@end

int main(int argc, char **argv) {
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    int status = UIApplicationMain(argc, argv, nil, NSStringFromClass([LMSmokeDelegate class]));
    [pool drain]; return status;
}
