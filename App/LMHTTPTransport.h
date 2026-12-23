#import <Foundation/Foundation.h>

typedef void (^LMHTTPCompletion)(NSData *data, NSHTTPURLResponse *response, NSError *error);

/* Independent TLS 1.2+ transport. No implicit redirects, cookies, credential challenges,
 * compression or trust exceptions. Callbacks always run on the main thread.
 * A download's data argument is nil; the caller owns the temporary output path. */
@interface LMHTTPTransport : NSObject
/* Explicit streaming-only opt-in for at most three HTTPS 307/308 redirects
 * within trusted media host families. Never enabled for API/OAuth/cover/lyrics. */
+ (void)allowMediaRedirectsForRequest:(NSMutableURLRequest *)request;
+ (NSOperation *)sendRequest:(NSURLRequest *)request completion:(LMHTTPCompletion)completion;
+ (NSOperation *)downloadURL:(NSURL *)url toPath:(NSString *)path completion:(LMHTTPCompletion)completion;
+ (BOOL)streamRequest:(NSURLRequest *)request
             response:(BOOL (^)(NSHTTPURLResponse *response))responseHandler
                 data:(BOOL (^)(NSData *chunk))dataHandler
            cancelled:(BOOL (^)(void))cancelled
                error:(NSError **)error;
@end
