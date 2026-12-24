#import <Foundation/Foundation.h>
#import "LMAPIClient.h"

@class LMContentClient, LMContentRequest;
/* One current cover, retained across view/background transitions. Main-thread
 * only; cancel pending work without discarding already displayed artwork. */
@interface LMArtworkLoader : NSObject {
    LMContentClient *_client;
    LMContentRequest *_request;
    NSString *_URI;
    NSData *_data;
    NSUInteger _generation;
}
@property(nonatomic, readonly) NSString *URI;
- (id)initWithClient:(LMContentClient *)client;
- (void)loadURI:(NSString *)uri completion:(LMAPICompletion)completion;
- (void)cancel;
- (BOOL)isLoading;
@end
