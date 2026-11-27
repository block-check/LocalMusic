#import "LMFileDownload.h"
#import "LMAPIClient.h"
#import "LMHTTPTransport.h"
#include <Block.h>

static NSError *LMDownloadError(NSString *description) {
    return [NSError errorWithDomain:@"LocalMusic.Download" code:1 userInfo:[NSDictionary dictionaryWithObject:description forKey:NSLocalizedDescriptionKey]];
}

@implementation LMFileDownload
- (id)initWithURL:(NSURL *)url destination:(NSString *)path completion:(LMDownloadCompletion)completion {
    if ((self = [super init])) {
        _url = [url copy];
        _destinationPath = [path copy];
        _temporaryPath = [[NSTemporaryDirectory() stringByAppendingPathComponent:[[NSProcessInfo processInfo] globallyUniqueString]] copy];
        _completion = completion ? Block_copy(completion) : NULL;
    }
    return self;
}
- (void)finish:(NSError *)error {
    if (_finished) return;
    _finished = YES;
    NSURL *result = nil;
    if (!error) {
        NSError *moveError = nil;
        if (![[NSFileManager defaultManager] moveItemAtPath:_temporaryPath toPath:_destinationPath error:&moveError]) error = moveError;
        else result = [NSURL fileURLWithPath:_destinationPath];
    }
    [[NSFileManager defaultManager] removeItemAtPath:_temporaryPath error:NULL];
    LMDownloadCompletion callback = _completion ? Block_copy(_completion) : NULL;
    if (_completion) Block_release(_completion); _completion = NULL;
    if (callback) callback(result, error);
    if (callback) Block_release(callback);
    [_operation release]; _operation = nil;
    if (_started) [self release];
}
- (void)start {
    if (_started || _finished) return;
    _started = YES;
    [self retain];
    if (![LMAPIClient isAllowedMediaURL:_url]) { [self finish:LMDownloadError(@"Invalid audio file address.")]; return; }
    NSDictionary *attributes = [[NSFileManager defaultManager] attributesOfFileSystemForPath:NSTemporaryDirectory() error:NULL];
    if ([[attributes objectForKey:NSFileSystemFreeSize] unsignedLongLongValue] < 120ULL * 1024ULL * 1024ULL) {
        [self finish:LMDownloadError(@"At least 120 MB of free storage is required to download.")]; return;
    }
    _operation = [[LMHTTPTransport downloadURL:_url toPath:_temporaryPath completion:^(NSData *data, NSHTTPURLResponse *response, NSError *error) {
        (void)data;
        if (_finished) return;
        NSString *mime = [[response MIMEType] lowercaseString];
        unsigned long long size = [[[[NSFileManager defaultManager] attributesOfItemAtPath:_temporaryPath error:NULL] objectForKey:NSFileSize] unsignedLongLongValue];
        if (!error && (response.statusCode != 200 || size == 0 || !([mime hasPrefix:@"audio/"] || [mime isEqualToString:@"application/octet-stream"]))) error = LMDownloadError(@"The server did not return an audio file.");
        [self finish:error];
    }] retain];
}
- (void)cancel {
    [_operation cancel];
    if (!_started) [self finish:LMDownloadError(@"Download cancelled.")];
}
- (void)dealloc {
    [_operation cancel]; [_operation release]; [_url release];
    [_temporaryPath release]; [_destinationPath release];
    if (_completion) Block_release(_completion);
    [super dealloc];
}
@end
