#import "LMDiagnosticReport.h"
#include <stdio.h>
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
    printf("Diagnostic formatter checks: %d, failures: %d\n",checks,failures); [pool drain]; return failures ? 1 : 0;
}
