#import <Foundation/Foundation.h>

/* Read-only Foundation index used by both the iOS controller and host tests.
 * Successful paths are absolute/canonical and sorted. Symlinks are excluded. */
@interface LMLibraryIndex : NSObject
+ (NSArray *)audioFilesInDirectory:(NSString *)directory error:(NSError **)error;
+ (NSArray *)filterFiles:(NSArray *)files query:(NSString *)query directory:(NSString *)directory;
@end
