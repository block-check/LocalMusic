#import <Foundation/Foundation.h>
#import "LMAPIClient.h"

@interface LMContentParser : NSObject
/* LRC timestamps are seconds, adjusted by [offset:milliseconds] (positive = earlier), sorted stably.
 * Plain text is preserved; an LRC without timed lines becomes TEXT. */
+ (NSString *)preferredLyricsFormatForTrack:(NSDictionary *)track;
+ (NSDictionary *)parseLyrics:(NSString *)text format:(NSString *)format error:(NSError **)error;
/* Signed URL from authenticated lyrics metadata: existing trusted media-host
 * policy, HTTPS/443, no userinfo/fragment, and no API/OAuth destination. */
+ (NSURL *)lyricsResourceURLForString:(NSString *)address error:(NSError **)error;
+ (NSURL *)coverURLForURI:(NSString *)uri error:(NSError **)error;
+ (NSString *)lyricsSignatureForTrackID:(NSString *)trackID timestamp:(unsigned long long)timestamp;
@end

@interface LMContentClient : NSObject {
    NSString *_cachedCoverURL, *_cachedLyricsTrackID;
    NSData *_cachedCoverData, *_cachedLyricsData, *_lyricsAccountKey;
    NSUInteger _coverCacheGeneration, _lyricsCacheGeneration;
}
+ (LMContentClient *)sharedClient;
/* Session memory only: one cover and one lyrics entry, each <=2MiB.
 * Call from applicationDidReceiveMemoryWarning: and on explicit account reset.
 * Also invalidates in-flight cache writes; requests themselves are not cancelled. */
- (void)purgePlayerCache;
/* Results: @{text, lines:@[@{time:seconds,text}], format:LRC/TEXT}, or NSData cover.
 * All transport completions arrive on the main thread. OAuth only reaches the
 * exact API host; resource requests never carry it and never follow redirects. */
/* Only explicit boolean sync=false and text=true chooses initial TEXT. */
- (void)lyricsForTrack:(NSDictionary *)track completion:(LMAPICompletion)completion;
- (void)lyricsForTrackID:(NSString *)trackID completion:(LMAPICompletion)completion;
- (void)coverForURI:(NSString *)uri completion:(LMAPICompletion)completion;
@end
