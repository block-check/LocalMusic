#import <UIKit/UIKit.h>
@class LMCollectionMenu;
@protocol LMCollectionMenuDelegate <NSObject>
- (void)collectionMenu:(LMCollectionMenu *)menu didSelectItem:(NSInteger)item;
- (void)collectionMenuDidDismiss:(LMCollectionMenu *)menu;
@end
@interface LMCollectionMenu : UIView <UITableViewDelegate, UITableViewDataSource> {
    UITableView *_table;
    UIControl *_outside;
    id<LMCollectionMenuDelegate> _delegate;
    NSInteger _repeatMode;
    BOOL _offlineEnabled;
}
@property(nonatomic, assign) id<LMCollectionMenuDelegate> delegate;
@property(nonatomic, assign) NSInteger repeatMode;
- (id)initWithFrame:(CGRect)frame offlineEnabled:(BOOL)offlineEnabled;
@end
