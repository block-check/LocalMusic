#import <Foundation/Foundation.h>
#import "LMAPIClient.h"
/* Real production callbacks pumped on the host main thread, max90seconds.
 * Result/error are retained across callback pools and returned autoreleased. */
id LMLiveAwait(void (^start)(LMAPICompletion), NSError **error);
/* Only code/domain/stage/format/httpStatus and bounded ASCII host; never messages. */
NSDictionary *LMLiveSafeError(NSError *error);
void LMLiveDispatch(void (^block)(void));
void LMLiveInitializeQueue(void);
BOOL LMLivePumpOnce(void);
