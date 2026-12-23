#import <Foundation/Foundation.h>
@class LMDiskCacheWriter;
/* Use one instance per private directory. Capacity includes active writer bytes.
 * Pins may temporarily exceed a reduced limit; clear hides pins until unpin.
 * Pin first, then resolve fileURLForKey, to keep eviction from racing playback.
 * Failed cache writes are optional-cache failures, not playback failures. */
@interface LMDiskCache : NSObject {
    NSString *_directory;
    NSMutableDictionary *_pins;
    NSMutableSet *_hidden;
    NSMutableDictionary *_entries, *_temporaries;
    unsigned long long _totalBytes;
    NSUInteger _generation;
    unsigned long long _byteLimit;
}
+ (LMDiskCache *)sharedCache;
+ (NSString *)keyForKind:(NSString *)kind identifier:(NSString *)identifier accountToken:(NSString *)token;
- (id)initWithDirectory:(NSString *)directory byteLimit:(unsigned long long)limit;
@property(nonatomic) unsigned long long byteLimit;
@property(nonatomic, readonly) NSUInteger generation;
- (NSData *)dataForKey:(NSString *)key maxBytes:(NSUInteger)maximum;
- (NSURL *)fileURLForKey:(NSString *)key;
- (BOOL)storeData:(NSData *)data forKey:(NSString *)key generation:(NSUInteger)generation;
- (LMDiskCacheWriter *)writerForKey:(NSString *)key;
- (void)clear;
- (void)pinKey:(NSString *)key;
- (void)unpinKey:(NSString *)key;
@end
@interface LMDiskCacheWriter : NSObject {
    LMDiskCache *_cache;
    NSString *_key,*_temporary;
    int _fd;
    NSUInteger _generation;
    unsigned long long _bytes;
}
- (BOOL)appendData:(NSData *)data;
- (BOOL)finish;
- (void)cancel;
@end
