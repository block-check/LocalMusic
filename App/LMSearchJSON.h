#import <Foundation/Foundation.h>
/* Strict UTF-8 JSON decoder used only for search compatibility on iOS6.
 * Limits:1MiB input,64 levels,32768 values/keys,4096 containers,
 * 8192 entries/container,131072 UTF-16 units/string,524288 units total. */
@interface LMSearchJSON : NSObject
+ (id)parseData:(NSData *)data error:(NSError **)error;
@end
