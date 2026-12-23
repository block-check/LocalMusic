#import "LMDiagnosticReport.h"
#include <stdio.h>
#ifndef __APPLE__
#include <dlfcn.h>
#include <unistd.h>
#include <stdlib.h>
#include <sys/stat.h>
static NSString *FixtureDocuments;
/* Interpose only this executable's Documents lookup; genuine user files are never used. */
NSArray *NSSearchPathForDirectoriesInDomains(NSSearchPathDirectory directory,NSSearchPathDomainMask domains,BOOL expand) {
    if(directory==NSDocumentDirectory && FixtureDocuments) return [NSArray arrayWithObject:FixtureDocuments];
    typedef NSArray *(*Lookup)(NSSearchPathDirectory,NSSearchPathDomainMask,BOOL);
    Lookup real=(Lookup)dlsym(RTLD_NEXT,"NSSearchPathForDirectoriesInDomains");
    return real ? real(directory,domains,expand) : [NSArray array];
}
#endif
static int checks,failures;
#define CHECK(x) do {checks++;if(!(x)){failures++;fprintf(stderr,"FAIL line %d\n",__LINE__);}}while(0)
@interface FixtureException : NSException
@end
@implementation FixtureException
- (NSArray *)callStackReturnAddresses {
    NSMutableArray *a=[NSMutableArray array]; for (int i=0;i<1000;i++) [a addObject:[NSNumber numberWithInt:4096+i]];
    return a;
}
@end
int main(void) {
    NSAutoreleasePool *pool=[[NSAutoreleasePool alloc] init];
    NSString *secret=@"OAuth 123456; Authorization: credential; https://example.org/?token=private; OTP 987654; lil peep";
    NSError *underlying=[NSError errorWithDomain:NSOSStatusErrorDomain code:-12939 userInfo:[NSDictionary dictionaryWithObject:secret forKey:NSLocalizedDescriptionKey]];
    NSError *playback=[NSError errorWithDomain:@"AVFoundationErrorDomain" code:-11800 userInfo:[NSDictionary dictionaryWithObjectsAndKeys:underlying,NSUnderlyingErrorKey,secret,NSLocalizedDescriptionKey,nil]];
    NSString *summary=[LMDiagnosticReport playbackErrorSummary:playback];
    CHECK([summary isEqual:@"AVFoundationErrorDomain: -11800\nNSOSStatusErrorDomain: -12939"]);
    CHECK([summary rangeOfString:secret].location==NSNotFound);
    CHECK([[LMDiagnosticReport playbackErrorSummary:[NSError errorWithDomain:secret code:308 userInfo:nil]] isEqual:@"Other: 308"]);
    CHECK([[LMDiagnosticReport playbackErrorSummary:nil] isEqual:@""]);
    NSError *deep=underlying;for(int i=0;i<20;i++)deep=[NSError errorWithDomain:@"LocalMusic.Transport" code:i userInfo:[NSDictionary dictionaryWithObject:deep forKey:NSUnderlyingErrorKey]];
    CHECK([[[LMDiagnosticReport playbackErrorSummary:deep] componentsSeparatedByString:@"\n"] count]==6);
    NSException *exception=[FixtureException exceptionWithName:@"NSRangeException" reason:secret userInfo:[NSDictionary dictionaryWithObject:secret forKey:@"token"]];
    NSDictionary *image=[NSDictionary dictionaryWithObjectsAndKeys:@"0x4000",@"base",@"0x2000",@"slide",@"0123456789abcdef0123456789abcdef",@"uuid",secret,@"path",nil];
    NSDictionary *r=[LMDiagnosticReport reportForException:exception buildIdentifier:@"0.2.2" imageRecord:image];
    CHECK([[r objectForKey:@"name"] isEqual:@"NSRangeException"]);
    CHECK([[r objectForKey:@"reason"] isEqual:@"Index or range outside collection bounds"]);
    CHECK([[r objectForKey:@"return_addresses"] count]==32);
    CHECK([[[r objectForKey:@"return_addresses"] objectAtIndex:0] isEqual:@"0x1000"]);
    CHECK([[r objectForKey:@"main_image"] count]==3);
    NSData *encoded=[LMDiagnosticReport encodedReport:r]; CHECK(encoded && encoded.length<16384);
    NSString *text=[[[NSString alloc] initWithData:encoded encoding:NSUTF8StringEncoding] autorelease];
    for (NSString *word in [NSArray arrayWithObjects:@"OAuth",@"Authorization",@"credential",@"example.org",@"private",@"987654",@"lil peep",nil]) CHECK([text rangeOfString:word].location==NSNotFound);
    NSException *unknown=[NSException exceptionWithName:secret reason:secret userInfo:nil];
    r=[LMDiagnosticReport reportForException:unknown buildIdentifier:secret imageRecord:[NSDictionary dictionaryWithObjectsAndKeys:secret,@"base",@"0x",@"slide",secret,@"uuid",nil]];
    CHECK([[r objectForKey:@"name"] isEqual:@"NSException"]); CHECK([[r objectForKey:@"build"] isEqual:@"unknown"]); CHECK([[r objectForKey:@"main_image"] count]==0);
    CHECK([LMDiagnosticReport encodedReport:[NSDictionary dictionaryWithObject:[@"a" stringByPaddingToLength:17000 withString:@"a" startingAtIndex:0] forKey:@"large"]]==nil);
    CHECK([LMDiagnosticReport encodedReport:(id)[NSNull null]]==nil);
    CHECK(![LMDiagnosticReport installInDirectory:@"/var/log" buildIdentifier:@"0.2.2"]);
    CHECK(![LMDiagnosticReport installInDirectory:nil buildIdentifier:@"0.2.2"]);
    for (NSString *name in [NSArray arrayWithObjects:@"NSInvalidArgumentException",@"NSInternalInconsistencyException",@"NSMallocException",@"NSGenericException",nil]) {
        r=[LMDiagnosticReport reportForException:[NSException exceptionWithName:name reason:secret userInfo:nil] buildIdentifier:@"deadbeef" imageRecord:nil];
        CHECK([[r objectForKey:@"name"] isEqual:name]); CHECK([[r objectForKey:@"build"] isEqual:@"deadbeef"]);
        text=[[[NSString alloc] initWithData:[LMDiagnosticReport encodedReport:r] encoding:NSUTF8StringEncoding] autorelease]; CHECK([text rangeOfString:secret].location==NSNotFound);
    }
    NSDictionary *captured=[LMDiagnosticReport reportForException:exception buildIdentifier:@"0.2.3-6" imageRecord:image];
    NSString *rendered=[LMDiagnosticReport textForReportData:[LMDiagnosticReport encodedReport:captured]];
    CHECK([rendered rangeOfString:@"Build: 0.2.3-6"].location!=NSNotFound);
    CHECK([rendered rangeOfString:@"00 0x1000"].location!=NSNotFound);
    CHECK([rendered rangeOfString:@"31 0x101f"].location!=NSNotFound);
    CHECK([rendered rangeOfString:@"32 0x1020"].location==NSNotFound);
    CHECK([rendered rangeOfString:@"jetsam are not captured"].location!=NSNotFound);
    NSMutableDictionary *forged=[NSMutableDictionary dictionaryWithDictionary:captured];
    [forged setObject:secret forKey:@"reason"]; [forged setObject:secret forKey:@"query"];
    [forged setObject:secret forKey:@"build"]; [forged setObject:secret forKey:@"name"];
    [forged setObject:[NSArray arrayWithObjects:secret,@"0x1234",[NSNull null],@12,@"0xZZ",@"0x12345678901234567",nil] forKey:@"return_addresses"];
    rendered=[LMDiagnosticReport textForReportData:[LMDiagnosticReport encodedReport:forged]];
    CHECK(rendered!=nil); CHECK([rendered rangeOfString:@"Build: unknown"].location!=NSNotFound);
    CHECK([rendered rangeOfString:@"Exception: NSException"].location!=NSNotFound);
    CHECK([rendered rangeOfString:@"00 0x1234"].location!=NSNotFound);
    for(NSString *word in [NSArray arrayWithObjects:@"OAuth",@"Authorization",@"credential",@"example.org",@"private",@"987654",@"lil peep",nil]) CHECK([rendered rangeOfString:word].location==NSNotFound);
    CHECK([LMDiagnosticReport textForReportData:nil]==nil);
    CHECK([LMDiagnosticReport textForReportData:(id)[NSNull null]]==nil);
    CHECK([LMDiagnosticReport textForReportData:[@"not JSON" dataUsingEncoding:NSUTF8StringEncoding]]==nil);
    CHECK([LMDiagnosticReport textForReportData:[@"[]" dataUsingEncoding:NSUTF8StringEncoding]]==nil);
    [forged setObject:@2 forKey:@"schema"]; CHECK([LMDiagnosticReport textForReportData:[LMDiagnosticReport encodedReport:forged]]==nil);
    [forged setObject:@1 forKey:@"schema"]; [forged setObject:@"foreign" forKey:@"kind"];
    CHECK([LMDiagnosticReport textForReportData:[LMDiagnosticReport encodedReport:forged]]==nil);
    CHECK([LMDiagnosticReport textForReportData:[[@"x" stringByPaddingToLength:16385 withString:@"x" startingAtIndex:0] dataUsingEncoding:NSUTF8StringEncoding]]==nil);
    CHECK([LMDiagnosticReport textForReportData:[@"[[[[[[[[[0]]]]]]]]]" dataUsingEncoding:NSUTF8StringEncoding]]==nil);
    NSMutableDictionary *event=[NSMutableDictionary dictionaryWithObjectsAndKeys:@"json-parsed",@"phase",@12345,@"bytes",@27,@"items",@50331648,@"rss_bytes",secret,@"query",nil];
    NSMutableDictionary *trace=[NSMutableDictionary dictionaryWithObjectsAndKeys:@1,@"schema",@"own_search_trace",@"kind",@"0.2.4-6",@"build",[NSArray arrayWithObject:event],@"events",secret,@"url",nil];
    NSData *traceBytes=[NSJSONSerialization dataWithJSONObject:trace options:0 error:NULL];
    NSString *traceText=[LMDiagnosticReport textForSearchTraceData:traceBytes];
    CHECK([traceText rangeOfString:@"json-parsed bytes=12345 items=27 rss_bytes=50331648"].location!=NSNotFound);
    for(NSString *word in [NSArray arrayWithObjects:@"OAuth",@"Authorization",@"credential",@"example.org",@"private",@"987654",@"lil peep",nil]) CHECK([traceText rangeOfString:word].location==NSNotFound);
    [event setObject:@"json-check-passed" forKey:@"phase"];
    traceText=[LMDiagnosticReport textForSearchTraceData:[NSJSONSerialization dataWithJSONObject:trace options:0 error:NULL]];
    CHECK([traceText rangeOfString:@"json-check-passed bytes=12345 items=27"].location!=NSNotFound);
    [event setObject:@0 forKey:@"rss_bytes"];
    traceText=[LMDiagnosticReport textForSearchTraceData:[NSJSONSerialization dataWithJSONObject:trace options:0 error:NULL]];
    CHECK([traceText rangeOfString:@"rss_bytes=unavailable"].location!=NSNotFound);
    for(id phase in [NSArray arrayWithObjects:secret,@"request-start ",[NSNull null],@42,nil]) {
        [event setObject:phase forKey:@"phase"];
        CHECK([LMDiagnosticReport textForSearchTraceData:[NSJSONSerialization dataWithJSONObject:trace options:0 error:NULL]]==nil);
    }
    [event setObject:@"request-start" forKey:@"phase"];
    for(id invalid in [NSArray arrayWithObjects:@-1,@1.5,@4294967297ULL,@"42",[NSNull null],nil]) {
        [event setObject:invalid forKey:@"rss_bytes"];
        CHECK([LMDiagnosticReport textForSearchTraceData:[NSJSONSerialization dataWithJSONObject:trace options:0 error:NULL]]==nil);
    }
    [event setObject:@4096 forKey:@"rss_bytes"];
    CHECK([LMDiagnosticReport textForSearchTraceData:nil]==nil);
    CHECK([LMDiagnosticReport textForSearchTraceData:[@"{}" dataUsingEncoding:NSUTF8StringEncoding]]==nil);
    CHECK([LMDiagnosticReport textForSearchTraceData:[[@"x" stringByPaddingToLength:4097 withString:@"x" startingAtIndex:0] dataUsingEncoding:NSUTF8StringEncoding]]==nil);
#ifndef __APPLE__
    char template[]="/tmp/localmusic-diagnostics-XXXXXX"; char *created=mkdtemp(template); CHECK(created!=NULL);
    FixtureDocuments=[[NSString alloc] initWithUTF8String:created];
    NSString *tracePath=[FixtureDocuments stringByAppendingPathComponent:@"own-search-trace.json"];
    NSString *exceptionPath=[FixtureDocuments stringByAppendingPathComponent:@"own-exception.json"];
    CHECK([traceBytes writeToFile:tracePath atomically:YES]);
    [LMDiagnosticReport recordSearchPhase:@"request-start" bytes:999 items:999];
    CHECK([[NSData dataWithContentsOfFile:tracePath] isEqual:traceBytes]); /* Relaunch callbacks preserve prior trace. */
    NSError *readError=nil;
    CHECK([LMDiagnosticReport savedReportTextWithError:&readError]!=nil && readError==nil);
    CHECK([[NSData dataWithContentsOfFile:tracePath] isEqual:traceBytes]); /* Reading never rewrites. */
    [LMDiagnosticReport recordSearchPhase:@"ui-submit" bytes:0 items:0];
    NSDictionary *disk=[NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfFile:tracePath] options:0 error:NULL];
    CHECK([[disk objectForKey:@"events"] count]==1);
    CHECK([[[[disk objectForKey:@"events"] objectAtIndex:0] objectForKey:@"phase"] isEqual:@"ui-submit"]);
    [LMDiagnosticReport recordSearchPhase:@"json-check-passed" bytes:78698 items:0];
    disk=[NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfFile:tracePath] options:0 error:NULL];
    CHECK([[[[disk objectForKey:@"events"] lastObject] objectForKey:@"phase"] isEqual:@"json-check-passed"]);
    NSData *before=[NSData dataWithContentsOfFile:tracePath];
    [LMDiagnosticReport recordSearchPhase:secret bytes:1 items:2]; CHECK([[NSData dataWithContentsOfFile:tracePath] isEqual:before]);
    for(int i=0;i<40;i++) [LMDiagnosticReport recordSearchPhase:@"response-received" bytes:(NSUInteger)i items:2];
    NSData *ring=[NSData dataWithContentsOfFile:tracePath]; CHECK([ring length]<=4096);
    disk=[NSJSONSerialization JSONObjectWithData:ring options:0 error:NULL]; CHECK([[disk objectForKey:@"events"] count]==24);
    CHECK([[[[[disk objectForKey:@"events"] objectAtIndex:0] objectForKey:@"bytes"] description] isEqual:@"16"]);
    CHECK([LMDiagnosticReport textForSearchTraceData:ring]!=nil);
    CHECK([[LMDiagnosticReport encodedReport:captured] writeToFile:exceptionPath atomically:YES]);
    NSString *combined=[LMDiagnosticReport savedReportTextWithError:&readError];
    CHECK([combined rangeOfString:@"own-process exception"].location!=NSNotFound && [combined rangeOfString:@"search trace"].location!=NSNotFound);
    CHECK([LMDiagnosticReport deleteSavedReportWithError:NULL]);
    CHECK(![[NSFileManager defaultManager] fileExistsAtPath:tracePath] && ![[NSFileManager defaultManager] fileExistsAtPath:exceptionPath]);
    [LMDiagnosticReport recordSearchPhase:@"request-error" bytes:0 items:0]; CHECK(![[NSFileManager defaultManager] fileExistsAtPath:tracePath]);
    NSString *foreign=[FixtureDocuments stringByAppendingPathComponent:@"foreign.txt"];
    CHECK([traceBytes writeToFile:foreign atomically:YES]);
    CHECK(symlink([foreign fileSystemRepresentation],[tracePath fileSystemRepresentation])==0);
    readError=nil; CHECK([LMDiagnosticReport savedReportTextWithError:&readError]==nil && readError!=nil);
    CHECK([LMDiagnosticReport deleteSavedReportWithError:NULL]); CHECK([[NSData dataWithContentsOfFile:foreign] isEqual:traceBytes]);
    CHECK(mkfifo([tracePath fileSystemRepresentation],0600)==0);
    readError=nil; CHECK([LMDiagnosticReport savedReportTextWithError:&readError]==nil && readError!=nil); /* Does not block on FIFO. */
    CHECK([LMDiagnosticReport deleteSavedReportWithError:NULL]);
    CHECK([LMDiagnosticReport savedReportTextWithError:&readError]==nil && readError==nil);
    [[NSFileManager defaultManager] removeItemAtPath:FixtureDocuments error:NULL]; [FixtureDocuments release]; FixtureDocuments=nil;
#endif
    printf("Diagnostic formatter checks: %d, failures: %d\n",checks,failures); [pool drain]; return failures ? 1 : 0;
}
