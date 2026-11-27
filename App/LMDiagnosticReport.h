#import <Foundation/Foundation.h>
/* Own-process NSException reporting only. Never reads OS crash reports. */
@interface LMDiagnosticReport : NSObject
+ (NSDictionary *)reportForException:(NSException *)exception
                    buildIdentifier:(NSString *)buildIdentifier
                        imageRecord:(NSDictionary *)imageRecord;
+ (NSData *)encodedReport:(NSDictionary *)report;
/* Explicit startup installation; directory must be this app's Documents path.
   Reports overwrite own-exception.json. No automatic upload. */
+ (BOOL)install;
/* Fixed own file; reader validates and redacts again before display/copy. */
+ (NSString *)textForReportData:(NSData *)data;
+ (NSString *)savedReportTextWithError:(NSError **)error;
+ (BOOL)deleteSavedReportWithError:(NSError **)error;
+ (BOOL)installInDirectory:(NSString *)directory buildIdentifier:(NSString *)buildIdentifier;
@end
