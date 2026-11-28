#import <Foundation/Foundation.h>
/* Authenticated production GET checks. Run on the host main thread after OAuth.
 * Returned reports contain no account IDs, titles, request URLs or credentials. */
NSArray *LMLiveReadOnlyChecks(NSDictionary *selectedTrack);
