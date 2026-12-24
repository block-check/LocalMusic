#import "LMArtworkLoader.h"
#import "LMContentClient.h"

@implementation LMArtworkLoader
- (id)initWithClient:(LMContentClient *)client {
    if ((self = [super init])) _client = [client retain];
    return self;
}
- (NSString *)URI { return _URI; }
- (BOOL)isLoading { return _request != nil; }
- (void)cancel {
    ++_generation;
    LMContentRequest *request = _request; _request = nil;
    [request cancel]; [request release];
}
- (void)loadURI:(NSString *)uri completion:(LMAPICompletion)completion {
    [self cancel];
    NSError *error = nil;
    NSString *key = [[LMContentParser coverURLForURI:uri error:&error] absoluteString];
    if (!key || ![_URI isEqual:key]) {
        [_URI release]; _URI = [key copy];
        [_data release]; _data = nil;
    }
    if (!key) { if (completion) completion(nil, error); return; }
    if (_data) { if (completion) completion(_data, nil); return; }
    NSUInteger generation = _generation;
    __block BOOL completed = NO;
    LMContentRequest *request = [_client coverForURI:key completion:^(id data, NSError *failure) {
        completed = YES;
        if (generation != _generation) return;
        [_request release]; _request = nil;
        if (!failure && [data isKindOfClass:[NSData class]] && [data length] && [data length] <= 2 * 1024 * 1024)
            _data = [data retain];
        if (completion) completion(_data, failure);
    }];
    /* A fixture or validation error can complete synchronously. Do not retain
     * a finished handle, nor overwrite a request started by the callback. */
    if (!completed && generation == _generation) _request = [request retain];
}
- (void)dealloc {
    [self cancel]; [_client release]; [_URI release]; [_data release];
    [super dealloc];
}
@end
