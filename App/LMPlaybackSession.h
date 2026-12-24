#import <Foundation/Foundation.h>
@class LMPlaybackQueue;

/* Account-bound, metadata-only local session. No media URL/token/audio is saved. */
@interface LMPlaybackSession : NSObject
+ (NSString *)defaultDirectory;
+ (BOOL)saveTracks:(NSArray *)tracks queue:(LMPlaybackQueue *)queue time:(NSTimeInterval)time
            origin:(NSString *)origin wave:(BOOL)wave directory:(NSString *)directory error:(NSError **)error;
+ (BOOL)saveTracks:(NSArray *)tracks queue:(LMPlaybackQueue *)queue time:(NSTimeInterval)time
            origin:(NSString *)origin wave:(BOOL)wave waveSeedTrackID:(NSString *)seed
         directory:(NSString *)directory error:(NSError **)error;
/* nil for absent/invalid/stale-account file. Keys: version,tracks,queue,time,origin,wave.
 * Optional waveSeedTrackID is a canonical numeric string only for track radio;
 * absent means legacy user My Wave. Old snapshots and save selector remain valid.
 * Build queue with initWithTracks:sessionState:. Restore PAUSED; no network here. */
+ (NSDictionary *)loadFromDirectory:(NSString *)directory error:(NSError **)error;
+ (BOOL)deleteFromDirectory:(NSString *)directory error:(NSError **)error;
@end
