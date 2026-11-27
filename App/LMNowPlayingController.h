#import <UIKit/UIKit.h>
#import <AVFoundation/AVFoundation.h>

@protocol LMNowPlayingActions <NSObject>
- (void)toggleLike;
- (BOOL)isCurrentTrackLiked;
- (BOOL)canToggleLike;
- (void)refreshLikeState;
@end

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
    id<LMNowPlayingActions> _actions;
    UIBarButtonItem *_likeButton;
    BOOL _visible;
}
/* The actions owner must outlive this controller or clear the property. */
@property(nonatomic, assign) id<LMNowPlayingActions> actions;
- (id)initWithPlayer:(AVPlayer *)player track:(NSDictionary *)track;
@end
