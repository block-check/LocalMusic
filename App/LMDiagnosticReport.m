#import "LMDiagnosticReport.h"
#include <signal.h>
#include <stdint.h>
#include <fcntl.h>
#include <unistd.h>
#include <sys/stat.h>
#include <errno.h>
#ifdef __APPLE__
#include <mach-o/dyld.h>
#include <mach-o/loader.h>
#endif
static NSString *ReportPath;
static NSString *BuildIdentifier;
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
static NSString *OwnPath(void) {
    NSArray *paths=NSSearchPathForDirectoriesInDomains(NSDocumentDirectory,NSUserDomainMask,YES);
    return [paths count] ? [[paths objectAtIndex:0] stringByAppendingPathComponent:@"own-exception.json"] : nil;
}
static NSError *ReadError(NSInteger code) {
    return [NSError errorWithDomain:@"LocalMusic.Diagnostics" code:code userInfo:
        [NSDictionary dictionaryWithObject:@"The saved report could not be read. You can delete it." forKey:NSLocalizedDescriptionKey]];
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
+ (NSString *)savedReportTextWithError:(NSError **)error {
    if (error) *error=nil;
    NSString *path=OwnPath(); if(!path) { if(error) *error=ReadError(1); return nil; }
    int fd=open([path fileSystemRepresentation],O_RDONLY|O_NOFOLLOW);
    if(fd<0) { if(error && errno!=ENOENT) *error=ReadError(errno); return nil; }
    struct stat st; BOOL valid=fstat(fd,&st)==0 && S_ISREG(st.st_mode) && st.st_size>0 && st.st_size<=16384;
    NSMutableData *data=[NSMutableData data]; unsigned char bytes[1024];
    while(valid) {
        ssize_t count=read(fd,bytes,sizeof(bytes));
        if(count<0 && errno==EINTR) continue;
        if(count<0) { valid=NO; break; }
        if(!count) break;
        if([data length]+(NSUInteger)count>16384) { valid=NO; break; }
        [data appendBytes:bytes length:(NSUInteger)count];
    }
    close(fd);
    NSString *text=valid ? [self textForReportData:data] : nil;
    if(!text && error) *error=ReadError(2);
    return text;
}
+ (BOOL)deleteSavedReportWithError:(NSError **)error {
    if(error) *error=nil;
    NSString *path=OwnPath();
    if(path && (unlink([path fileSystemRepresentation])==0 || errno==ENOENT)) return YES;
    if(error) *error=[NSError errorWithDomain:@"LocalMusic.Diagnostics" code:3 userInfo:[NSDictionary dictionaryWithObject:@"The saved report could not be deleted." forKey:NSLocalizedDescriptionKey]];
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
