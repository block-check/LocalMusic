#import "LMCollectionMenu.h"
@implementation LMCollectionMenu
@synthesize delegate = _delegate;
- (id)initWithFrame:(CGRect)frame offlineEnabled:(BOOL)offlineEnabled {
    if ((self = [super initWithFrame:frame])) {
        _offlineEnabled = offlineEnabled;
        self.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        _outside = [[UIControl alloc] initWithFrame:self.bounds];
        _outside.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        _outside.backgroundColor = [UIColor colorWithWhite:0 alpha:0.3];
        [_outside addTarget:self action:@selector(outsideTap) forControlEvents:UIControlEventTouchUpInside];
        [self addSubview:_outside];
        _table = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStyleGrouped];
        _table.backgroundView = nil;
        _table.backgroundColor = [UIColor colorWithWhite:0.96 alpha:1];
        _table.clipsToBounds = YES;
        _table.rowHeight = 44;
        _table.delegate = self; _table.dataSource = self;
        UILabel *title = [[[UILabel alloc] initWithFrame:CGRectMake(0, 0, frame.size.width, 36)] autorelease];
        title.backgroundColor = [UIColor clearColor];
        title.textAlignment = NSTextAlignmentCenter;
        title.font = [UIFont boldSystemFontOfSize:15];
        title.text = @"Collection and Queue";
        _table.tableHeaderView = title;
        [self addSubview:_table];
        self.accessibilityViewIsModal = YES;
    }
    return self;
}
- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat height = MIN(self.bounds.size.height - 32, (_offlineEnabled ? 6 : 5) * 44 + 64);
    CGFloat width = MIN(320, MAX(0, self.bounds.size.width - 16));
    _table.frame = CGRectMake((self.bounds.size.width - width) / 2,
                             MAX(16, self.bounds.size.height - height - 48), width, height);
}
- (NSInteger)repeatMode { return _repeatMode; }
- (void)setRepeatMode:(NSInteger)mode { _repeatMode = (mode >= 0 && mode <= 2) ? mode : 0; [_table reloadData]; }
- (void)outsideTap {
    [[self retain] autorelease];
    [_delegate collectionMenuDidDismiss:self];
}
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section { return _offlineEnabled ? 6 : 5; }
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"CollectionAction"];
    if (!cell) cell = [[[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"CollectionAction"] autorelease];
    NSArray *titles = [NSArray arrayWithObjects:@"Liked Tracks", @"Liked Albums", @"Playlists", @"My Wave", @"Repeat", @"Save for Offline", nil];
    cell.textLabel.text = indexPath.row == 4 ?
        [[NSArray arrayWithObjects:@"Repeat: Off", @"Repeat: One", @"Repeat: All", nil] objectAtIndex:_repeatMode] : [titles objectAtIndex:indexPath.row];
    cell.textLabel.font = [UIFont systemFontOfSize:17];
    cell.accessibilityTraits = UIAccessibilityTraitButton;
    return cell;
}
- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    [[self retain] autorelease];
    [_delegate collectionMenu:self didSelectItem:indexPath.row];
}
- (void)dealloc {
    _table.delegate = nil; _table.dataSource = nil;
    [_table release]; [_outside release];
    [super dealloc];
}
@end
