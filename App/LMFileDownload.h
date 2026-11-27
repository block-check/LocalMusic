#import <Foundation/Foundation.h>
typedef void (^LMDownloadCompletion)(NSURL *file, NSError *error);

@interface LMFileDownload : NSObject {
    NSOperation *_operation;
    NSURL *_url;
    NSString *_temporaryPath;
    NSString *_destinationPath;
    LMDownloadCompletion _completion;
    BOOL _finished;
    BOOL _started;
}
- (id)initWithURL:(NSURL *)url destination:(NSString *)path completion:(LMDownloadCompletion)completion;
- (void)start;
- (void)cancel;
@end
