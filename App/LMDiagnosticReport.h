#import <Foundation/Foundation.h>
/* Own-process NSException and bounded search stages. Never reads OS crash reports. */
@interface LMDiagnosticReport : NSObject
/* Bounded numeric NSError cause chain. Never includes userInfo, URL or text. */
+ (NSString *)playbackErrorSummary:(NSError *)error;
+ (NSDictionary *)reportForException:(NSException *)exception
                    buildIdentifier:(NSString *)buildIdentifier
                        imageRecord:(NSDictionary *)imageRecord;
+ (NSData *)encodedReport:(NSDictionary *)report;
/* Explicit startup installation; directory must be this app's Documents path.
   Reports overwrite own-exception.json. No automatic upload. */
+ (BOOL)install;
/* ui-submit begins a new bounded trace; no query/URL/token arguments.
   Later phases before the first ui-submit of this process are ignored. */
+ (void)recordSearchPhase:(NSString *)phase bytes:(NSUInteger)bytes items:(NSUInteger)items;
+ (NSString *)textForSearchTraceData:(NSData *)data;
/* Fixed own file; reader validates and redacts again before display/copy. */
+ (NSString *)textForReportData:(NSData *)data;
+ (NSString *)savedReportTextWithError:(NSError **)error;
+ (BOOL)deleteSavedReportWithError:(NSError **)error;
+ (BOOL)installInDirectory:(NSString *)directory buildIdentifier:(NSString *)buildIdentifier;
@end
