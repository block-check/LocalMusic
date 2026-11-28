#ifndef _GNU_SOURCE
#define _GNU_SOURCE 1
#endif
#import <Foundation/Foundation.h>
#import "LMSearchJSON.h"
#import "LMSearchResults.h"
#include <math.h>
#include <stdio.h>
#include <locale.h>
#ifndef __APPLE__
static BOOL failLocaleOnce;
extern locale_t __real_newlocale(int mask,const char *name,locale_t base);
locale_t __wrap_newlocale(int mask,const char *name,locale_t base){if(failLocaleOnce){failLocaleOnce=NO;return (locale_t)0;}return __real_newlocale(mask,name,base);}
#endif
@interface ThrowingSearchData : NSData @end
@implementation ThrowingSearchData
- (id)init{return self;}
- (NSUInteger)length{return 1;}
- (const void *)bytes{[NSException raise:NSInvalidArgumentException format:@"SENSITIVE-FIXTURE-MUST-NOT-APPEAR"];return NULL;}
@end
static int checks,failures;
#define CHECK(x,msg) do{checks++;if(!(x)){failures++;fprintf(stderr,"FAIL %s line%d\n",msg,__LINE__);}}while(0)
static id Decode(NSString *text){return [LMSearchJSON parseData:[text dataUsingEncoding:NSUTF8StringEncoding] error:NULL];}
static void TestSyntax(void){
    NSArray *valid=[NSArray arrayWithObjects:@"{}",@"[]",@"null",@"true",@"false",@"\"\"",@"0",@"-0",@"-1",@"1.25",@"1e2",@"-2.5E-2",@"[{},[],true,false,null,1,\"x\"]",@" { \"a\" : [1,2] } \n",nil];
    for(NSString *s in valid)CHECK(Decode(s)!=nil,"valid strict JSON");
    NSArray *bad=[NSArray arrayWithObjects:@"",@" ",@"{",@"[",@"[1,]",@"{\"a\":1,}",@"{\"a\" 1}",@"{a:1}",@"[1 2]",@"truefalse",@"null x",@"01",@"-01",@"+1",@".1",@"1.",@"1e",@"1e+",@"--1",@"NaN",@"Infinity",@"\"unterminated",@"\"\\x\"",@"\"line\nfeed\"",nil];
    for(NSString *s in bad)CHECK(Decode(s)==nil,"malformed JSON rejects");
    CHECK([[Decode(@"{\"a\":1,\"a\":2}") objectForKey:@"a"] integerValue]==2 && [[Decode(@"{\"a\":1,\"\\u0061\":2}") objectForKey:@"a"] integerValue]==2,"duplicate and escaped-equivalent keys use last member");
    CHECK([[Decode(@"18446744073709551615") stringValue] isEqual:@"18446744073709551615"],"uint64 max exact");
    CHECK([[Decode(@"-9223372036854775808") stringValue] isEqual:@"-9223372036854775808"],"int64 min exact");
    CHECK(Decode(@"18446744073709551616")==nil && Decode(@"-9223372036854775809")==nil,"overflow integers rejected rather than rounded");
    CHECK(fabs([Decode(@"-2.5e-2") doubleValue]+0.025)<1e-12,"decimal exponent");
    CHECK(Decode(@"1e9999")==nil && Decode(@"1e-9999")==nil,"unrepresentable floats reject");
    CHECK(signbit([Decode(@"-0") doubleValue]),"negative zero preserved");
    CHECK(![Decode(@"{}") isKindOfClass:[NSMutableDictionary class]] && ![Decode(@"[]") isKindOfClass:[NSMutableArray class]],"immutable containers");
}
static void TestUnicode(void){
    CHECK([Decode(@"\"\\u041f\\u0440\\u0438\\u0432\\u0435\\u0442\"") isEqual:@"Привет"],"BMP escapes");
    CHECK([Decode(@"\"\\ud83d\\ude00\"") isEqual:@"😀"],"surrogate pair");
    CHECK([Decode(@"\"世界 é Привет 😀\"") isEqual:@"世界 é Привет 😀"],"strict UTF8 2/3/4byte characters");
    CHECK([Decode(@"\"\\\"\\\\\\/\\b\\f\\n\\r\\t\"") length]==8,"all simple escapes");
    NSString *zero=Decode(@"\"a\\u0000b\"");CHECK(zero.length==3 && [zero characterAtIndex:1]==0,"escaped NUL retained");
    for(NSString *s in [NSArray arrayWithObjects:@"\"\\ud800\"",@"\"\\udc00\"",@"\"\\ud800\\u0041\"",@"\"\\uZZZZ\"",@"\"\\u12\"",nil])CHECK(Decode(s)==nil,"bad unicode escapes reject");
    const unsigned char raw[][6]={{'"',0xc0,0xaf,'"',0,0},{'"',0xed,0xa0,0x80,'"',0},{'"',0xf4,0x90,0x80,0x80,'"'},{'"',0x80,'"',0,0,0},{'"',0xe2,0x82,'"',0,0},{'"',0,'"',0,0,0}};
    const NSUInteger sizes[]={4,5,6,3,4,3};
    for(NSUInteger i=0;i<6;i++)CHECK([LMSearchJSON parseData:[NSData dataWithBytes:raw[i] length:sizes[i]] error:NULL]==nil,"invalid UTF8/control rejects");
}
static void TestLimits(void){
    NSMutableString *deep=[NSMutableString string];for(int i=0;i<64;i++)[deep appendString:@"["];[deep appendString:@"0"];for(int i=0;i<64;i++)[deep appendString:@"]"];
    CHECK(Decode(deep)!=nil,"depth64 accepted");CHECK(Decode([NSString stringWithFormat:@"[%@]",deep])==nil,"depth65 rejects");
    NSString *large=[@"x" stringByPaddingToLength:131072 withString:@"x" startingAtIndex:0];CHECK(Decode([NSString stringWithFormat:@"\"%@\"",large])!=nil,"string bound accepted");CHECK(Decode([NSString stringWithFormat:@"\"%@x\"",large])==nil,"string bound rejects");
    NSMutableString *total=[NSMutableString stringWithString:@"["];for(int i=0;i<5;i++){if(i)[total appendString:@","];[total appendFormat:@"\"%@\"",large];}[total appendString:@"]"];CHECK(Decode(total)==nil,"total decoded string budget");
    NSMutableString *wide=[NSMutableString stringWithString:@"["];for(int i=0;i<8193;i++){if(i)[wide appendString:@","];[wide appendString:@"0"];}[wide appendString:@"]"];CHECK(Decode(wide)==nil,"container entry budget");
    NSMutableString *containers=[NSMutableString stringWithString:@"["];for(int i=0;i<4096;i++){if(i)[containers appendString:@","];[containers appendString:@"[]"];}[containers appendString:@"]"];CHECK(Decode(containers)==nil,"container total budget");
    NSMutableString *tokens=[NSMutableString stringWithString:@"["];for(int j=0;j<5;j++){if(j)[tokens appendString:@","];[tokens appendString:@"["];for(int i=0;i<7000;i++){if(i)[tokens appendString:@","];[tokens appendString:@"0"];}[tokens appendString:@"]"];}[tokens appendString:@"]"];CHECK(Decode(tokens)==nil,"token total budget");
    NSString *oversize=[@" " stringByPaddingToLength:1024*1024+1 withString:@" " startingAtIndex:0];CHECK(Decode(oversize)==nil,"input1MiB bound");
    for(NSString *valid in [NSArray arrayWithObjects:@"{\"a\":[1,true,null,\"😀\"]}",@"{\"text\":\"escaped \\\" value\"}",nil]){
        NSData *data=[valid dataUsingEncoding:NSUTF8StringEncoding];for(NSUInteger i=0;i<data.length;i++)CHECK([LMSearchJSON parseData:[data subdataWithRange:NSMakeRange(0,i)] error:NULL]==nil,"all truncations reject");
    }
}
static void TestModelAndLargeFixture(void){
    NSMutableArray *rows=[NSMutableArray array];for(int i=1;i<=120;i++)[rows addObject:[NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithInt:i],@"id",[@"Привет 😀 " stringByPaddingToLength:180 withString:@"é" startingAtIndex:0],@"title",[NSArray arrayWithObject:[NSDictionary dictionaryWithObjectsAndKeys:@1,@"id",@"Artist",@"name",nil]],@"artists",[NSArray arrayWithObject:[NSDictionary dictionaryWithObjectsAndKeys:@2,@"id",@"Album",@"title",@"avatars.yandex.net/fixture/%%",@"coverUri",nil]],@"albums",@123456,@"durationMs",nil]];
    NSDictionary *payload=[NSDictionary dictionaryWithObject:[NSDictionary dictionaryWithObjectsAndKeys:@"fixture",@"text",[NSDictionary dictionaryWithObjectsAndKeys:rows,@"results",@120,@"total",nil],@"tracks",nil] forKey:@"result"];
    NSData *data=[NSJSONSerialization dataWithJSONObject:payload options:0 error:NULL];CHECK(data.length>=78698 && data.length<=1024*1024,"representative payload at least phone trace size");
    NSDictionary *decoded=[LMSearchJSON parseData:data error:NULL];NSDictionary *normalized=[LMSearchResults normalizedResult:[decoded objectForKey:@"result"] type:@"tracks" error:NULL];
    CHECK([[[normalized objectForKey:@"tracks"] objectForKey:@"results"] count]==120,"large compatdecode to production search model");
    CHECK([[[[[normalized objectForKey:@"tracks"] objectForKey:@"results"] objectAtIndex:0] objectForKey:@"id"] isEqual:@"1"],"IDs canonicalized for playback");
    for(NSString *kind in [NSArray arrayWithObjects:@"tracks",@"artists",@"albums",@"playlists",nil]){
        NSDictionary *empty=[NSDictionary dictionaryWithObject:@"fixture" forKey:@"text"];
        CHECK([[[[LMSearchResults normalizedResult:empty type:kind error:NULL] objectForKey:kind] objectForKey:@"results"] count]==0,"legitimate absent optional bucket normalizes empty");
    }
    NSDictionary *duplicateAlbums=Decode(@"{\"result\":{\"tracks\":{\"results\":[{\"id\":1,\"title\":\"Fixture\",\"albums\":[{\"id\":10,\"title\":\"Early\"}],\"albums\":[{\"id\":20,\"title\":\"Final\",\"coverUri\":\"avatars.yandex.net/fixture/%%\"}]}]}}}");
    NSDictionary *duplicateModel=[LMSearchResults normalizedResult:[duplicateAlbums objectForKey:@"result"] type:@"tracks" error:NULL];
    NSDictionary *track=[[[duplicateModel objectForKey:@"tracks"] objectForKey:@"results"] objectAtIndex:0];
    CHECK([[[[track objectForKey:@"albums"] objectAtIndex:0] objectForKey:@"id"] intValue]==20,"actual provider duplicate albums keeps final playable metadata");
    NSMutableString *duplicates=[NSMutableString stringWithString:@"{"];for(int i=0;i<8193;i++){if(i)[duplicates appendString:@","];[duplicates appendString:@"\"x\":0"];}[duplicates appendString:@"}"];
    CHECK(Decode(duplicates)==nil,"duplicate members still count toward entry limit");
    NSDictionary *artist=[NSDictionary dictionaryWithObjectsAndKeys:@2,@"id",@"Artist",@"name",nil];
    NSArray *raw=[NSArray arrayWithObjects:artist,[NSNull null],[NSDictionary dictionaryWithObjectsAndKeys:@3,@"id",@42,@"name",nil],artist,nil];
    NSDictionary *result=[NSDictionary dictionaryWithObject:[NSDictionary dictionaryWithObject:raw forKey:@"results"] forKey:@"artists"];
    normalized=[LMSearchResults normalizedResult:result type:@"artists" error:NULL];CHECK([[[normalized objectForKey:@"artists"] objectForKey:@"results"] count]==1,"malformed/double result rows filtered by real model");
}
static void TestSafeFailures(void){
    NSDictionary *cases=[NSDictionary dictionaryWithObjectsAndKeys:@"invalid-syntax",@"{",@"integer-range",@"18446744073709551616",@"float-range",@"1e9999",@"invalid-unicode",@"\"\\ud800\"",nil];
    for(NSString *json in cases){
        NSError *error=nil;id result=[LMSearchJSON parseData:[json dataUsingEncoding:NSUTF8StringEncoding] error:&error];
        CHECK(!result && [[error.userInfo objectForKey:@"reason"] isEqual:[cases objectForKey:json]],"precise reason is allowlisted, not response content");
        CHECK([error.userInfo objectForKey:@"offset"] && [error.userInfo objectForKey:@"tokens"] && [error.userInfo objectForKey:@"containers"] && [error.userInfo objectForKey:@"decodedUnits"],"safe diagnostic counters present");
        CHECK([error.localizedDescription rangeOfString:@"byte "].location!=NSNotFound && error.localizedDescription.length<256,"precise bounded error visible on phone");
    }
    NSError *error=nil;
    CHECK([LMSearchJSON parseData:[[[ThrowingSearchData alloc] init] autorelease] error:&error]==nil && error.code==6 && [[error.userInfo objectForKey:@"reason"] isEqual:@"foundation-invalid-argument"],"Foundation exception classified without exception reason");
    CHECK([error.localizedDescription rangeOfString:@"SENSITIVE"].location==NSNotFound,"exception reason never logged");
#ifndef __APPLE__
    failLocaleOnce=YES;error=nil;
    CHECK([LMSearchJSON parseData:[@"{}" dataUsingEncoding:NSUTF8StringEncoding] error:&error]==nil && error.code==5 && [[error.userInfo objectForKey:@"reason"] isEqual:@"locale-init"],"C locale initialization failure distinguished from numeric range");
#endif
    CHECK([Decode(@"{}") count]==0 && [Decode(@"[]") count]==0,"empty containers remain valid after failure paths");
    CHECK([[Decode(@"4294967295") stringValue] isEqual:@"4294967295"] && [[Decode(@"18446744073709551615") stringValue] isEqual:@"18446744073709551615"],"32bit and64bit unsigned NSNumber initialization semantics");
}
int main(int argc,const char **argv){NSAutoreleasePool *pool=[NSAutoreleasePool new];TestSyntax();TestUnicode();TestLimits();TestModelAndLargeFixture();TestSafeFailures();if(argc>1){NSData *data=[NSData dataWithContentsOfFile:[NSString stringWithUTF8String:argv[1]]];NSError *error=nil;NSDictionary *decoded=[LMSearchJSON parseData:data error:&error];fprintf(stdout,"External fixture bytes=%lu parser=%s\n",(unsigned long)data.length,decoded?"OK":[error.localizedDescription UTF8String]);NSDictionary *model=decoded?[LMSearchResults normalizedResult:[decoded objectForKey:@"result"] type:@"tracks" error:&error]:nil;fprintf(stdout,"External fixture model=%s rows=%lu\n",model?"OK":[error.localizedDescription UTF8String],(unsigned long)[[[model objectForKey:@"tracks"] objectForKey:@"results"] count]);CHECK(decoded && model,"exact externally supplied fixture decodes and normalizes");}printf("Search parser/model checks: %d, failures: %d\n",checks,failures);[pool drain];return failures?1:0;}
