#import <UIKit/UIKit.h>
#import <AVFoundation/AVFoundation.h>

@interface LPLibraryController : UITableViewController <UISearchBarDelegate, AVAudioPlayerDelegate> {
    NSArray *_tracks;
    NSArray *_visibleTracks;
    NSString *_documents;
    NSString *_query;
    AVAudioPlayer *_player;
    NSInteger _currentIndex;
    UISearchBar *_searchBar;
    UILabel *_statusLabel;
    UIBarButtonItem *_playButton;
}
@end
