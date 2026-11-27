#import <UIKit/UIKit.h>
#import <AVFoundation/AVFoundation.h>

@interface LMNowPlayingController : UIViewController <UITableViewDelegate, UITableViewDataSource> {
    AVPlayer *_player;
    NSDictionary *_track;
    UIImageView *_artwork;
    UILabel *_caption;
    UILabel *_status;
    UITableView *_lyricsTable;
    NSArray *_lines;
    id _timeObserver;
    NSUInteger _generation;
    NSInteger _highlightedLine;
    BOOL _following;
    UISlider *_position;
    UILabel *_positionLabel;
    BOOL _seeking;
}
- (id)initWithPlayer:(AVPlayer *)player track:(NSDictionary *)track;
@end
