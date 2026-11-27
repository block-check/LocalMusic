#import "LMDiagnosticsController.h"
#import "LMDiagnosticReport.h"

@implementation LMDiagnosticsController
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title=@"Diagnostics";
    self.view.backgroundColor=[UIColor whiteColor];
    _reportView=[[UITextView alloc] initWithFrame:self.view.bounds];
    _reportView.autoresizingMask=UIViewAutoresizingFlexibleWidth|UIViewAutoresizingFlexibleHeight;
    _reportView.editable=NO;
    _reportView.dataDetectorTypes=UIDataDetectorTypeNone;
    _reportView.font=[UIFont fontWithName:@"Courier" size:13] ?: [UIFont systemFontOfSize:13];
    [self.view addSubview:_reportView];
    _copyButton=[[UIBarButtonItem alloc] initWithTitle:@"Copy" style:UIBarButtonItemStyleBordered target:self action:@selector(copyReport)];
    self.navigationItem.rightBarButtonItem=_copyButton;
    _deleteButton=[[UIBarButtonItem alloc] initWithTitle:@"Delete Reports" style:UIBarButtonItemStyleBordered target:self action:@selector(deleteReport)];
    self.toolbarItems=[NSArray arrayWithObject:_deleteButton];
}
- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    _restoreToolbarHidden=self.navigationController.toolbarHidden;
    [self.navigationController setToolbarHidden:NO animated:animated];
    [self reloadReport];
}
- (void)viewWillDisappear:(BOOL)animated {
    [self.navigationController setToolbarHidden:_restoreToolbarHidden animated:animated];
    [super viewWillDisappear:animated];
}
- (void)reloadReport {
    NSError *error=nil;
    [_reportText release]; _reportText=[[LMDiagnosticReport savedReportTextWithError:&error] copy];
    _reportView.text=_reportText ?: (error ? [error localizedDescription] : @"No saved exception or search trace.\n\nTry Search, then reopen Diagnostics. Search stages contain only numeric counts and memory, never your query.\n\nNative faults, watchdog exits and jetsam are not captured. A missing report does not mean no crash occurred.");
    _copyButton.enabled=_reportText!=nil;
    _deleteButton.enabled=_reportText!=nil || error!=nil;
    self.navigationItem.prompt=nil;
}
- (void)copyReport {
    if (!_reportText) return;
    [UIPasteboard generalPasteboard].string=_reportText;
    self.navigationItem.prompt=@"Copied to clipboard.";
}
- (void)deleteReport {
    NSError *error=nil;
    if (![LMDiagnosticReport deleteSavedReportWithError:&error]) {
        UIAlertView *alert=[[[UIAlertView alloc] initWithTitle:@"Unable to Delete Reports" message:[error localizedDescription] delegate:nil cancelButtonTitle:@"OK" otherButtonTitles:nil] autorelease];
        [alert show]; return;
    }
    [self reloadReport];
}
- (void)dealloc {
    [_reportView release]; [_reportText release]; [_copyButton release]; [_deleteButton release]; [super dealloc];
}
@end
