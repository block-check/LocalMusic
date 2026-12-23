#import "LMDiagnosticReport.h"
#include <signal.h>
#include <stdint.h>
#include <fcntl.h>
#include <unistd.h>
#include <sys/stat.h>
#include <errno.h>
#include <math.h>
#ifdef __APPLE__
#include <mach/mach.h>
#include <mach-o/dyld.h>
#include <mach-o/loader.h>
#endif
static NSString *ReportPath;
static NSString *BuildIdentifier;
static NSMutableArray *SearchTrace;
static NSUncaughtExceptionHandler *PreviousHandler;
static volatile sig_atomic_t Reporting;

static NSString *SafeBuild(NSString *value) {
    if (![value isKindOfClass:[NSString class]] || !value.length || value.length>48) return @"unknown";
    NSCharacterSet *allowed=[NSCharacterSet characterSetWithCharactersInString:@"0123456789abcdefABCDEF.-"];
    return [value rangeOfCharacterFromSet:[allowed invertedSet]].location==NSNotFound ? value : @"unknown";
}
static NSString *Address(unsigned long long value) { return [NSString stringWithFormat:@"0x%llx",value]; }
static NSString *SafeHex(id value) {
    if (![value isKindOfClass:[NSString class]] || [value length]<3 || [value length]>18 || ![value hasPrefix:@"0x"]) return nil;
    NSString *digits=[value substringFromIndex:2];
    return [digits rangeOfCharacterFromSet:[[NSCharacterSet characterSetWithCharactersInString:@"0123456789abcdefABCDEF"] invertedSet]].location==NSNotFound ? value : nil;
}
static NSString *OwnFilePath(NSString *name) {
    NSArray *paths=NSSearchPathForDirectoriesInDomains(NSDocumentDirectory,NSUserDomainMask,YES);
    return [paths count] ? [[paths objectAtIndex:0] stringByAppendingPathComponent:name] : nil;
}
static NSString *OwnPath(void) { return OwnFilePath(@"own-exception.json"); }
static NSError *ReadError(NSInteger code) {
    return [NSError errorWithDomain:@"LocalMusic.Diagnostics" code:code userInfo:
        [NSDictionary dictionaryWithObject:@"The saved report could not be read. You can delete it." forKey:NSLocalizedDescriptionKey]];
}
static NSString *SearchPhase(id phase) {
    if (![phase isKindOfClass:[NSString class]] || [phase length]>40) return nil;
    for (NSString *fixed in [NSArray arrayWithObjects:@"ui-submit",@"request-scheduled",@"request-start",@"response-received",@"json-parse-start",@"json-check-passed",@"json-parsed",@"search-completion",@"render-start",@"render-complete",@"request-error",nil])
        if ([fixed isEqualToString:phase]) return fixed;
    return nil;
}
static BOOL SearchCount(id value, unsigned long long maximum, unsigned long long *result) {
    if (![value isKindOfClass:[NSNumber class]]) return NO;
    double number=[value doubleValue];
    if (!isfinite(number) || number<0 || number>(double)maximum) return NO;
    unsigned long long integer=[value unsignedLongLongValue];
    if ((double)integer!=number) return NO;
    *result=integer; return YES;
}
static unsigned long long OwnResidentBytes(void) {
#ifdef __APPLE__
    struct task_basic_info info; mach_msg_type_number_t count=TASK_BASIC_INFO_COUNT;
    if (task_info(mach_task_self(),TASK_BASIC_INFO,(task_info_t)&info,&count)==KERN_SUCCESS)
        return MIN((unsigned long long)info.resident_size,4294967296ULL);
#endif
    return 0; /* Unavailable, not a zero-memory claim. */
}
static NSData *ReadOwnData(NSString *path, NSUInteger maximum, NSError **error) {
    if (error) *error=nil;
    if (!path) { if(error) *error=ReadError(1); return nil; }
    int fd=open([path fileSystemRepresentation],O_RDONLY|O_NOFOLLOW|O_NONBLOCK);
    if(fd<0) { if(error && errno!=ENOENT) *error=ReadError(errno); return nil; }
    struct stat st; BOOL valid=fstat(fd,&st)==0 && S_ISREG(st.st_mode) && st.st_size>0 && (unsigned long long)st.st_size<=maximum;
    NSMutableData *data=[NSMutableData data]; unsigned char bytes[1024];
    while(valid) {
        ssize_t count=read(fd,bytes,sizeof(bytes));
        if(count<0 && errno==EINTR) continue;
        if(count<0) { valid=NO; break; }
        if(!count) break;
        if([data length]+(NSUInteger)count>maximum) { valid=NO; break; }
        [data appendBytes:bytes length:(NSUInteger)count];
    }
    close(fd);
    if(!valid) { if(error) *error=ReadError(2); return nil; }
    return data;
}
/* Bound JSON nesting before invoking older Foundation parsers on an own file. */
static BOOL BoundedJSON(NSData *data) {
    const unsigned char *bytes=[data bytes]; NSUInteger depth=0; BOOL quoted=NO,escaped=NO;
    for (NSUInteger i=0;i<[data length];i++) {
        unsigned char c=bytes[i];
        if (quoted) { if (escaped) escaped=NO; else if(c=='\\') escaped=YES; else if(c=='"') quoted=NO; }
        else if(c=='"') quoted=YES;
        else if(c=='{' || c=='[') { if(++depth>8) return NO; }
        else if(c=='}' || c==']') { if(!depth) return NO; depth--; }
    }
    return !quoted && !depth;
}
static NSDictionary *OwnImage(void) {
#ifdef __APPLE__
    const struct mach_header *header=_dyld_get_image_header(0);
    if (!header) return [NSDictionary dictionary];
    NSMutableDictionary *record=[NSMutableDictionary dictionaryWithObjectsAndKeys:
        Address((unsigned long long)(uintptr_t)header),@"base",
        Address((unsigned long long)(uintptr_t)_dyld_get_image_vmaddr_slide(0)),@"slide",nil];
    if (header->magic==MH_MAGIC) {
        const unsigned char *cursor=(const unsigned char *)(header+1);
        size_t offset=0;
        for (uint32_t i=0;i<header->ncmds && i<1024;i++) {
            if (offset>header->sizeofcmds || header->sizeofcmds-offset<sizeof(struct load_command)) break;
            const struct load_command *command=(const struct load_command *)(cursor+offset);
            if (command->cmdsize<sizeof(*command) || command->cmdsize>header->sizeofcmds-offset) break;
            if (command->cmd==LC_UUID && command->cmdsize>=sizeof(struct uuid_command)) {
                const struct uuid_command *uuid=(const struct uuid_command *)command;
                NSMutableString *value=[NSMutableString string];
                for (unsigned j=0;j<16;j++) [value appendFormat:@"%02x",uuid->uuid[j]];
                [record setObject:value forKey:@"uuid"]; break;
            }
            offset+=command->cmdsize;
        }
    }
    return record;
#else
    return [NSDictionary dictionary];
#endif
}
static void Capture(NSException *exception) {
    if (__sync_lock_test_and_set(&Reporting,1)) return;
    NSAutoreleasePool *pool=[[NSAutoreleasePool alloc] init];
    @try {
        NSDictionary *report=[LMDiagnosticReport reportForException:exception buildIdentifier:BuildIdentifier imageRecord:OwnImage()];
        NSData *data=[LMDiagnosticReport encodedReport:report];
        if (data && ReportPath) {
            [data writeToFile:ReportPath options:NSDataWritingAtomic error:NULL];
#ifdef __APPLE__
            [[NSFileManager defaultManager] setAttributes:[NSDictionary dictionaryWithObject:NSFileProtectionCompleteUntilFirstUserAuthentication forKey:NSFileProtectionKey] ofItemAtPath:ReportPath error:NULL];
#endif
        }
    } @catch (NSException *ignored) { (void)ignored; }
    [pool drain];
    if (PreviousHandler && PreviousHandler!=Capture) PreviousHandler(exception);
    /* Keep guard set: never recurse while terminating. */
}
@implementation LMDiagnosticReport
+ (NSString *)playbackErrorSummary:(NSError *)error {
    NSSet *allowed = [NSSet setWithObjects:@"AVFoundationErrorDomain", NSOSStatusErrorDomain, NSURLErrorDomain,
        @"LocalMusic.Transport", @"LocalMusic.Stream", @"LocalMusic.API", nil];
    NSMutableArray *lines = [NSMutableArray array];
    NSMutableSet *seen = [NSMutableSet set];
    for (NSUInteger depth = 0; [error isKindOfClass:[NSError class]] && depth < 6; depth++) {
        NSValue *identity = [NSValue valueWithNonretainedObject:error];
        if ([seen containsObject:identity]) break;
        [seen addObject:identity];
        NSString *domain = [allowed containsObject:error.domain] ? error.domain : @"Other";
        [lines addObject:[NSString stringWithFormat:@"%@: %ld", domain, (long)error.code]];
        error = [error.userInfo objectForKey:NSUnderlyingErrorKey];
    }
    return [lines componentsJoinedByString:@"\n"];
}
+ (NSDictionary *)reportForException:(NSException *)exception buildIdentifier:(NSString *)buildIdentifier imageRecord:(NSDictionary *)imageRecord {
    NSString *name=@"NSException",*reason=@"Unclassified Objective-C exception";
    NSString *rawName=[exception name];
    NSArray *names=[NSArray arrayWithObjects:@"NSRangeException",@"NSInvalidArgumentException",@"NSInternalInconsistencyException",@"NSMallocException",@"NSGenericException",nil];
    if ([names containsObject:rawName]) name=rawName;
    if ([name isEqualToString:@"NSRangeException"]) reason=@"Index or range outside collection bounds";
    else if ([name isEqualToString:@"NSInvalidArgumentException"]) reason=@"Invalid argument or unsupported selector";
    else if ([name isEqualToString:@"NSInternalInconsistencyException"]) reason=@"Internal consistency check failed";
    else if ([name isEqualToString:@"NSMallocException"]) reason=@"Memory allocation failed";
    /* Arbitrary name/reason/userInfo/symbol strings are intentionally omitted. */
    NSMutableArray *addresses=[NSMutableArray array];
    id stack=[exception callStackReturnAddresses];
    if ([stack isKindOfClass:[NSArray class]]) for (id address in stack) {
        if ([addresses count]>=32) break;
        if ([address isKindOfClass:[NSNumber class]]) [addresses addObject:Address([address unsignedLongLongValue])];
    }
    NSMutableDictionary *image=[NSMutableDictionary dictionary];
    if ([imageRecord isKindOfClass:[NSDictionary class]]) {
        for (NSString *key in [NSArray arrayWithObjects:@"base",@"slide",nil]) {
            NSString *value=SafeHex([imageRecord objectForKey:key]); if (value) [image setObject:value forKey:key];
        }
        id uuid=[imageRecord objectForKey:@"uuid"];
        if ([uuid isKindOfClass:[NSString class]] && [uuid length]==32 &&
            [uuid rangeOfCharacterFromSet:[[NSCharacterSet characterSetWithCharactersInString:@"0123456789abcdefABCDEF"] invertedSet]].location==NSNotFound) [image setObject:uuid forKey:@"uuid"];
    }
    return [NSDictionary dictionaryWithObjectsAndKeys:@1,@"schema",@"own_process_ns_exception",@"kind",name,@"name",reason,@"reason",SafeBuild(buildIdentifier),@"build",addresses,@"return_addresses",image,@"main_image",[NSNumber numberWithBool:YES],@"reason_redacted",nil];
}
+ (NSData *)encodedReport:(NSDictionary *)report {
    if (![report isKindOfClass:[NSDictionary class]] || ![NSJSONSerialization isValidJSONObject:report]) return nil;
    NSData *data=[NSJSONSerialization dataWithJSONObject:report options:0 error:NULL];
    return [data length]<=16384 ? data : nil;
}
+ (BOOL)install {
    NSString *path=OwnPath();
    NSDictionary *info=[[NSBundle mainBundle] infoDictionary];
    NSString *version=[info objectForKey:@"CFBundleShortVersionString"];
    NSString *build=[info objectForKey:@"CFBundleVersion"];
    NSString *identifier=[NSString stringWithFormat:@"%@-%@",SafeBuild(version),SafeBuild(build)];
    return path && [self installInDirectory:[path stringByDeletingLastPathComponent] buildIdentifier:identifier];
}
+ (NSString *)textForReportData:(NSData *)data {
    if (![data isKindOfClass:[NSData class]] || ![data length] || [data length]>16384 || !BoundedJSON(data)) return nil;
    @try {
        id value=[NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
        if (![value isKindOfClass:[NSDictionary class]] || ![[value objectForKey:@"schema"] isEqual:@1] ||
            ![[value objectForKey:@"kind"] isEqual:@"own_process_ns_exception"]) return nil;
        /* Reuse the capture allowlist rather than trusting text stored on disk. */
        id name=[value objectForKey:@"name"];
        if (![name isKindOfClass:[NSString class]]) name=@"NSException";
        NSException *exception=[NSException exceptionWithName:name reason:nil userInfo:nil];
        NSDictionary *safe=[self reportForException:exception buildIdentifier:[value objectForKey:@"build"] imageRecord:[value objectForKey:@"main_image"]];
        NSDictionary *image=[safe objectForKey:@"main_image"];
        NSMutableString *text=[NSMutableString stringWithFormat:@"LocalMusic own-process exception\nBuild: %@\nException: %@\nCategory: %@\nMain image UUID: %@\nBase: %@  Slide: %@\nReturn addresses:\n",[safe objectForKey:@"build"],[safe objectForKey:@"name"],[safe objectForKey:@"reason"],[image objectForKey:@"uuid"] ?: @"unknown",[image objectForKey:@"base"] ?: @"unknown",[image objectForKey:@"slide"] ?: @"unknown"];
        id frames=[value objectForKey:@"return_addresses"]; NSUInteger count=0;
        if ([frames isKindOfClass:[NSArray class]]) for (id frame in frames) {
            NSString *address=SafeHex(frame);
            if (address) { [text appendFormat:@"%02lu %@\n",(unsigned long)count,address]; if(++count>=32) break; }
        }
        if (!count) [text appendString:@"(none available)\n"];
        [text appendString:@"\nOnly uncaught Objective-C exceptions are recorded. Signals, watchdog exits and jetsam are not captured.\n"];
        return [text lengthOfBytesUsingEncoding:NSUTF8StringEncoding]<=16384 ? text : nil;
    } @catch (NSException *ignored) { (void)ignored; return nil; }
}
+ (void)recordSearchPhase:(NSString *)phase bytes:(NSUInteger)bytes items:(NSUInteger)items {
    NSString *fixed=SearchPhase(phase); if(!fixed) return;
    @synchronized(self) {
        @try {
            if ([fixed isEqualToString:@"ui-submit"]) { [SearchTrace release]; SearchTrace=[[NSMutableArray alloc] init]; }
            if (!SearchTrace) return; /* Preserve the previous launch until a new search. */
            if ([SearchTrace count]>=24) [SearchTrace removeObjectAtIndex:0];
            [SearchTrace addObject:[NSDictionary dictionaryWithObjectsAndKeys:fixed,@"phase",
                [NSNumber numberWithUnsignedLongLong:MIN((unsigned long long)bytes,104857600ULL)],@"bytes",
                [NSNumber numberWithUnsignedLongLong:MIN((unsigned long long)items,1000000ULL)],@"items",
                [NSNumber numberWithUnsignedLongLong:OwnResidentBytes()],@"rss_bytes",nil]];
            NSDictionary *trace=[NSDictionary dictionaryWithObjectsAndKeys:@1,@"schema",@"own_search_trace",@"kind",SafeBuild(BuildIdentifier),@"build",SearchTrace,@"events",nil];
            NSData *data=[NSJSONSerialization dataWithJSONObject:trace options:0 error:NULL];
            NSString *path=OwnFilePath(@"own-search-trace.json");
            if (path && [data length] && [data length]<=4096 && [data writeToFile:path options:NSDataWritingAtomic error:NULL]) {
#ifdef __APPLE__
                [[NSFileManager defaultManager] setAttributes:[NSDictionary dictionaryWithObjectsAndKeys:NSFileProtectionCompleteUntilFirstUserAuthentication,NSFileProtectionKey,[NSNumber numberWithUnsignedInt:0600],NSFilePosixPermissions,nil] ofItemAtPath:path error:NULL];
#endif
            }
        } @catch(NSException *ignored) { (void)ignored; } /* Diagnostics must not break search. */
    }
}
+ (NSString *)textForSearchTraceData:(NSData *)data {
    if (![data isKindOfClass:[NSData class]] || ![data length] || [data length]>4096 || !BoundedJSON(data)) return nil;
    @try {
        id value=[NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
        if (![value isKindOfClass:[NSDictionary class]] || ![[value objectForKey:@"schema"] isEqual:@1] || ![[value objectForKey:@"kind"] isEqual:@"own_search_trace"]) return nil;
        id events=[value objectForKey:@"events"];
        if (![events isKindOfClass:[NSArray class]] || ![events count] || [events count]>24) return nil;
        NSMutableString *text=[NSMutableString stringWithFormat:@"LocalMusic search trace\nBuild: %@\n",SafeBuild([value objectForKey:@"build"])];
        NSUInteger index=0;
        for (id event in events) {
            if (![event isKindOfClass:[NSDictionary class]]) return nil;
            NSString *phase=SearchPhase([event objectForKey:@"phase"]);
            unsigned long long bytes=0,items=0,rss=0;
            if (!phase || !SearchCount([event objectForKey:@"bytes"],104857600ULL,&bytes) || !SearchCount([event objectForKey:@"items"],1000000ULL,&items) || !SearchCount([event objectForKey:@"rss_bytes"],4294967296ULL,&rss)) return nil;
            [text appendFormat:@"%02lu %@ bytes=%llu items=%llu rss_bytes=%@\n",(unsigned long)index++,phase,bytes,items,rss ? [NSString stringWithFormat:@"%llu",rss] : @"unavailable"];
        }
        [text appendString:@"Latest 24 stages at most. Zero counts may mean unavailable. RSS is sampled, not peak memory.\nA last stage does not prove a crash cause. Native faults, jetsam and watchdog exits are not captured.\n"];
        return text;
    } @catch(NSException *ignored) { (void)ignored; return nil; }
}
+ (NSString *)savedReportTextWithError:(NSError **)error {
    if (error) *error=nil;
    NSError *exceptionError=nil,*traceError=nil;
    NSData *exceptionData=ReadOwnData(OwnPath(),16384,&exceptionError);
    NSData *traceData=ReadOwnData(OwnFilePath(@"own-search-trace.json"),4096,&traceError);
    NSString *exception=exceptionData ? [self textForReportData:exceptionData] : nil;
    NSString *trace=traceData ? [self textForSearchTraceData:traceData] : nil;
    if(exceptionData && !exception) exceptionError=ReadError(2);
    if(traceData && !trace) traceError=ReadError(2);
    if(error) *error=exceptionError ?: traceError;
    if (!exception && !trace) return nil;
    NSMutableArray *parts=[NSMutableArray array];
    if(exception) [parts addObject:exception];
    if(trace) [parts addObject:trace];
    if(exceptionError || traceError) [parts addObject:@"Another saved diagnostic file could not be read. You can delete it."];
    return [parts componentsJoinedByString:@"\n---\n\n"];
}
+ (BOOL)deleteSavedReportWithError:(NSError **)error {
    if(error) *error=nil;
    @synchronized(self) {
        BOOL removed=YES;
        for(NSString *name in [NSArray arrayWithObjects:@"own-exception.json",@"own-search-trace.json",nil]) {
            NSString *path=OwnFilePath(name);
            if(!path || (unlink([path fileSystemRepresentation])!=0 && errno!=ENOENT)) removed=NO;
        }
        [SearchTrace release]; SearchTrace=nil; /* Pending callbacks cannot recreate a deleted trace. */
        if(removed) return YES;
    }
    if(error) *error=[NSError errorWithDomain:@"LocalMusic.Diagnostics" code:3 userInfo:[NSDictionary dictionaryWithObject:@"The saved diagnostics could not be deleted." forKey:NSLocalizedDescriptionKey]];
    return NO;
}
+ (BOOL)installInDirectory:(NSString *)directory buildIdentifier:(NSString *)buildIdentifier {
    if (![directory isKindOfClass:[NSString class]]) return NO;
    NSArray *paths=NSSearchPathForDirectoriesInDomains(NSDocumentDirectory,NSUserDomainMask,YES);
    NSString *documents=[paths count] ? [paths objectAtIndex:0] : nil;
    if (!documents || ![[directory stringByStandardizingPath] isEqualToString:[documents stringByStandardizingPath]]) return NO;
    if (ReportPath) return NO;
    if (![[NSFileManager defaultManager] createDirectoryAtPath:documents withIntermediateDirectories:YES attributes:nil error:NULL]) return NO;
    ReportPath=[[directory stringByAppendingPathComponent:@"own-exception.json"] copy];
    BuildIdentifier=[SafeBuild(buildIdentifier) copy];
    PreviousHandler=NSGetUncaughtExceptionHandler(); NSSetUncaughtExceptionHandler(Capture); return YES;
}
@end
