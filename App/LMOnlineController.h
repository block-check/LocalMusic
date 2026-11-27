#import <UIKit/UIKit.h>
#import <AVFoundation/AVFoundation.h>
@class LMFileDownload;
@class LMStreamProxy;
@class LMPlaybackQueue;

@interface LMOnlineController : UITableViewController <UISearchBarDelegate, UIAlertViewDelegate, UIActionSheetDelegate, UIGestureRecognizerDelegate> {
    NSArray *_results;
    NSArray *_queue;
    NSInteger _queueIndex;
    NSUInteger _generation;
    NSUInteger _playGeneration;
    UISearchBar *_search;
    UILabel *_message;
    AVPlayer *_player;
    UIBarButtonItem *_playButton;
    NSDictionary *_currentTrack;
    NSString *_userID;
    LMFileDownload *_download;
    LMStreamProxy *_proxy;
    UISegmentedControl *_scope;
    NSString *_resultKind;
    BOOL _waveMode;
    NSArray *_likedIDs;
    NSUInteger _likedCursor;
    BOOL _loadingLikedPage;
    UIButton *_moreLikedButton;
    LMPlaybackQueue *_playbackQueue;
    UIActionSheet *_activeMenu;
    UITapGestureRecognizer *_menuDismissTap;
}
@end
