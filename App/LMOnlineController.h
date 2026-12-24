#import <UIKit/UIKit.h>
#import <AVFoundation/AVFoundation.h>
#import "LMLandscapePlayerController.h"
#import "LMNowPlayingController.h"
#import "LMPlaybackRecovery.h"
#import "LMPlaybackSelection.h"
@class LMFileDownload;
@class LMStreamProxy;
@class LMPlaybackQueue;
@class LMAPIRequest;

@interface LMOnlineController : UITableViewController <UISearchBarDelegate, UIAlertViewDelegate, UIActionSheetDelegate, UIGestureRecognizerDelegate, LMLandscapePlayerControls, LMNowPlayingActions, LMPlaybackSelectionObserver> {
    NSArray *_results;
    NSArray *_queue;
    NSInteger _queueIndex;
    NSUInteger _generation;
    NSUInteger _playGeneration;
    UISearchBar *_search;
    UILabel *_message;
    AVPlayer *_player;
    UIBarButtonItem *_playButton;
    UIBarButtonItem *_shuffleButton;
    NSDictionary *_currentTrack;
    LMPlaybackSelection *_selection;
    NSString *_userID;
    NSString *_accountCaption;
    BOOL _resumePending, _resumeSeekInFlight;
    NSTimeInterval _resumePosition;
    NSUInteger _resumeGeneration;
    LMFileDownload *_download;
    LMStreamProxy *_proxy;
    UISegmentedControl *_scope;
    NSString *_resultKind;
    BOOL _waveMode, _waveLoading, _showingWaveResults;
    NSUInteger _waveRequestSerial;
    NSArray *_likedIDs;
    NSUInteger _likedCursor, _likedPageSerial;
    BOOL _loadingLikedPage;
    UIButton *_moreLikedButton;
    LMPlaybackQueue *_playbackQueue;
    LMAPIRequest *_streamRequest;
    NSString *_queueOrigin;
    NSString *_waveSeedTrackID;
    BOOL _artworkFlipRight;
    UIActionSheet *_activeMenu;
    UITapGestureRecognizer *_menuDismissTap;
    LMLandscapePlayerController *_landscapeController;
    BOOL _landscapeSuppressed, _ownsOrientationNotifications;
    NSMutableSet *_likedTrackIDs;
    LMAPIRequest *_likeRequest;
    NSUInteger _accountGeneration, _likeMutationGeneration;
    BOOL _loadingLikeState;
    NSString *_pinnedAudioKey;
    NSUInteger _prefetchScheduleSerial;
    LMPlaybackRecovery _recovery;
    NSUInteger _foregroundRecoverySerial;
}
@end
