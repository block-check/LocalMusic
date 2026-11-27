#import <Foundation/Foundation.h>
#import "LMAPIClient.h"

@interface LMContentParser : NSObject
/* LRC timestamps are seconds, adjusted by [offset:milliseconds] (positive = earlier), sorted stably.
 * Plain text is preserved; an LRC without timed lines becomes TEXT. */
+ (NSDictionary *)parseLyrics:(NSString *)text format:(NSString *)format error:(NSError **)error;
+ (NSURL *)coverURLForURI:(NSString *)uri error:(NSError **)error;
+ (NSString *)lyricsSignatureForTrackID:(NSString *)trackID timestamp:(unsigned long long)timestamp;
@end

@interface LMContentClient : NSObject
+ (LMContentClient *)sharedClient;
/* Results: @{text, lines:@[@{time:seconds,text}], format:LRC/TEXT}, or NSData cover.
 * All transport completions arrive on the main thread. OAuth only reaches the
 * exact API host; resource requests never carry it and never follow redirects. */
- (void)lyricsForTrackID:(NSString *)trackID completion:(LMAPICompletion)completion;
- (void)coverForURI:(NSString *)uri completion:(LMAPICompletion)completion;
@end
