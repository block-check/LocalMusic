#import <UIKit/UIKit.h>
#import <AVFoundation/AVFoundation.h>
#import "LMLandscapeState.h"

@class LMLandscapePlayerController;
@class LMArtworkLoader;
@protocol LMLandscapePlayerControls <NSObject>
- (void)landscapePlayerPrevious:(LMLandscapePlayerController *)controller;
- (void)landscapePlayerTogglePlay:(LMLandscapePlayerController *)controller;
- (void)landscapePlayerNext:(LMLandscapePlayerController *)controller;
- (void)landscapePlayerToggleShuffle:(LMLandscapePlayerController *)controller;
- (void)landscapePlayerToggleLike:(LMLandscapePlayerController *)controller;
- (BOOL)isShuffleEnabled;
- (BOOL)isCurrentTrackLiked;
- (BOOL)canToggleLike;
- (void)refreshLikeState;
- (void)showArtistsForTrack:(NSDictionary *)track;
- (void)startWaveFromTrack:(NSDictionary *)track;
/* Called once after dismissal; manual=YES means Done, NO means portrait/end. */
- (void)landscapePlayerDidClose:(LMLandscapePlayerController *)controller manually:(BOOL)manual;
@end

@interface LMLandscapePlayerController : UIViewController {
    AVPlayer *_player;
    NSDictionary *_track;
    NSDictionary *_artistTrack;
    NSTimer *_orientationTimer;
    LMLandscapeState _transition;
    id<LMLandscapePlayerControls> _controls;
    UIImageView *_artwork;
    LMArtworkLoader *_artworkLoader;
    NSString *_displayedArtworkURI, *_displayedArtworkTrackID;
    BOOL _artworkFlipRight;
    UIButton *_waveButton;
    UILabel *_titleLabel, *_artistLabel, *_timeLabel;
    UISlider *_position;
    UIButton *_previousButton, *_playButton, *_nextButton, *_shuffleButton, *_likeButton, *_doneButton;
    id _timeObserver;
    NSUInteger _generation;
    BOOL _visible, _seeking, _closing, _savedStatusBarHidden, _ownsOrientationNotifications;
}
- (id)initWithPlayer:(AVPlayer *)player track:(NSDictionary *)track controls:(id<LMLandscapePlayerControls>)controls;
@property(nonatomic, assign) id<LMLandscapePlayerControls> controls;
@end
