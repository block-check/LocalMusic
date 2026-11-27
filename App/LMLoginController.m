#import "LMLoginController.h"
#import "LMOAuthClient.h"

@implementation LMLoginController
- (NSUInteger)supportedInterfaceOrientations { return UIInterfaceOrientationMaskPortrait; }
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"Sign in with Yandex";
    self.view.backgroundColor = [UIColor whiteColor];
    UILabel *instructions = [[[UILabel alloc] initWithFrame:CGRectMake(16, 16, 288, 74)] autorelease];
    instructions.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    instructions.numberOfLines = 4; instructions.font = [UIFont systemFontOfSize:16];
    instructions.text = @"Open the page below on a Mac or another modern device and enter the code. Enter your password only on Yandex's website.";
    [self.view addSubview:instructions];
    _address = [[UILabel alloc] initWithFrame:CGRectMake(16, 98, 288, 34)];
    _address.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    _address.textAlignment = NSTextAlignmentCenter; _address.font = [UIFont boldSystemFontOfSize:18];
    [self.view addSubview:_address];
    _code = [[UILabel alloc] initWithFrame:CGRectMake(16, 142, 288, 50)];
    _code.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    _code.textAlignment = NSTextAlignmentCenter; _code.font = [UIFont boldSystemFontOfSize:36];
    _code.accessibilityLabel = @"Yandex confirmation code";
    [self.view addSubview:_code];
    _status = [[UILabel alloc] initWithFrame:CGRectMake(16, 204, 288, 76)];
    _status.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    _status.numberOfLines = 4; _status.textAlignment = NSTextAlignmentCenter;
    _status.font = [UIFont systemFontOfSize:14];
    [self.view addSubview:_status];
    _retry = [[UIButton buttonWithType:UIButtonTypeRoundedRect] retain];
    _retry.frame = CGRectMake(40, 292, 240, 36); _retry.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    [_retry setTitle:@"Get a new code" forState:UIControlStateNormal];
    [_retry addTarget:self action:@selector(start) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:_retry];
}
- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    if (!_started) [self start];
}
- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    _restoreToolbar = !self.navigationController.toolbarHidden;
    [self.navigationController setToolbarHidden:YES animated:animated];
}
- (void)start {
    NSUInteger generation = ++_authGeneration;
    _started = YES; _finished = NO; _retry.hidden = YES;
    _code.text = @"…"; _address.text = @""; _status.text = @"Getting a code…";
    [[LMOAuthClient sharedClient] startWithCode:^(NSDictionary *code) {
        if (generation != _authGeneration) return;
        id value = [code objectForKey:@"user_code"];
        _code.text = [value isKindOfClass:[NSString class]] ? value : @"";
        value = [code objectForKey:@"verification_url"];
        _address.text = [value isKindOfClass:[NSString class]] ? value : @"";
        _status.text = @"Waiting for approval.\nKeep this screen open until sign-in is complete.";
    } completion:^(NSError *error) {
        if (generation != _authGeneration) return;
        if (error) { _status.text = [error localizedDescription]; _retry.hidden = NO; return; }
        _finished = YES; _status.text = @"Signed in.";
        [[NSNotificationCenter defaultCenter] postNotificationName:@"LMAccountAuthorized" object:self];
        [self.navigationController popViewControllerAnimated:YES];
    }];
}
- (void)viewWillDisappear:(BOOL)animated {
    ++_authGeneration;
    if (!_finished) { [[LMOAuthClient sharedClient] cancel]; _started = NO; }
    if (_restoreToolbar) [self.navigationController setToolbarHidden:NO animated:animated];
    [super viewWillDisappear:animated];
}
- (void)dealloc {
    [_code release]; [_address release]; [_status release]; [_retry release]; [super dealloc];
}
@end
