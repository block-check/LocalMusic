#import <Foundation/Foundation.h>
/* Normalize an unwrapped Search result to the existing kind/results contract.
 * Invalid rows are dropped; unknown envelope types and >1000 rows fail. */
@interface LMSearchResults : NSObject
+ (NSDictionary *)normalizedResult:(id)result type:(NSString *)type error:(NSError **)error;
@end
