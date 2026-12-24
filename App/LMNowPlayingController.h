#import <UIKit/UIKit.h>
#import <AVFoundation/AVFoundation.h>
@class LMArtworkLoader, LMContentRequest;

@protocol LMNowPlayingActions <NSObject>
- (void)toggleLike;
- (BOOL)isCurrentTrackLiked;
- (BOOL)canToggleLike;
- (void)refreshLikeState;
- (void)showArtistsForTrack:(NSDictionary *)track;
- (void)startWaveFromTrack:(NSDictionary *)track;
@end

@interface LMNowPlayingController : UIViewController <UITableViewDelegate, UITableViewDataSource> {
    AVPlayer *_player;
    NSDictionary *_track;
    UIImageView *_artwork;
    LMArtworkLoader *_artworkLoader;
    NSString *_displayedArtworkURI, *_displayedArtworkTrackID;
    BOOL _artworkFlipRight, _contentLoaded;
    BOOL _audioLoading;
    UIActivityIndicatorView *_audioIndicator;
    LMContentRequest *_lyricsRequest;
    UIButton *_waveButton;
    UILabel *_caption;
    UILabel *_artistLabel;
    UILabel *_status;
    UITableView *_lyricsTable;
    NSArray *_lines;
    id _timeObserver;
    NSUInteger _generation;
    NSInteger _highlightedLine;
    BOOL _following;
    UISlider *_position;
    UILabel *_positionLabel;
    UIButton *_repeatButton;
    BOOL _seeking;
    id<LMNowPlayingActions> _actions;
    UIBarButtonItem *_likeButton;
    BOOL _visible;
    NSTimeInterval _initialPlaybackPosition;
}
/* The actions owner must outlive this controller or clear the property. */
@property(nonatomic, assign) id<LMNowPlayingActions> actions;
/* Display a restored checkpoint while AVPlayer intentionally has no item. */
@property(nonatomic, assign) NSTimeInterval initialPlaybackPosition;
- (id)initWithPlayer:(AVPlayer *)player track:(NSDictionary *)track;
@end
