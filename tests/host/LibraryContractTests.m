#import <Foundation/Foundation.h>
#import "LMLibraryIndex.h"
#include <unistd.h>

static int checks, failures;
#define CHECK(x, message) do { ++checks; if (!(x)) { ++failures; fprintf(stderr, "FAIL: %s\n", message); } } while (0)
static void File(NSString *path) { CHECK([@"audio fixture" writeToFile:path atomically:NO encoding:NSUTF8StringEncoding error:NULL], "write real library fixture"); }
static BOOL Has(NSArray *files, NSString *path) { return [files containsObject:[path stringByResolvingSymlinksInPath]]; }

int main(void) {
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    NSFileManager *manager = [NSFileManager defaultManager];
    NSString *base = [NSTemporaryDirectory() stringByAppendingPathComponent:[[NSProcessInfo processInfo] globallyUniqueString]];
    NSString *root = [base stringByAppendingPathComponent:@"Documents"];
    NSString *nested = [root stringByAppendingPathComponent:@"Подборка с пробелами"];
    NSString *outside = [base stringByAppendingPathComponent:@"Documents-other"];
    [manager createDirectoryAtPath:nested withIntermediateDirectories:YES attributes:nil error:NULL];
    [manager createDirectoryAtPath:outside withIntermediateDirectories:YES attributes:nil error:NULL];
    NSArray *extensions = [NSArray arrayWithObjects:@"MP3", @"m4a", @"AAC", @"wav", @"aif", @"AIFF", @"caf", nil];
    NSMutableArray *expected = [NSMutableArray array];
    for (NSString *extension in extensions) {
        NSString *path = [root stringByAppendingPathComponent:[@"track." stringByAppendingString:extension]];
        File(path); [expected addObject:[path stringByResolvingSymlinksInPath]];
    }
    NSString *unicode = [nested stringByAppendingPathComponent:@"Café — Музыка.mp3"]; File(unicode); [expected addObject:[unicode stringByResolvingSymlinksInPath]];
    NSString *unknown = [root stringByAppendingPathComponent:@"ignore.flac"]; File(unknown);
    File([root stringByAppendingPathComponent:@"ignore.txt"]);
    [manager createDirectoryAtPath:[root stringByAppendingPathComponent:@"not-a-file.mp3"] withIntermediateDirectories:NO attributes:nil error:NULL];
    NSString *external = [outside stringByAppendingPathComponent:@"outside.mp3"]; File(external);
    NSString *fileLink = [root stringByAppendingPathComponent:@"escape.mp3"];
    NSString *dirLink = [root stringByAppendingPathComponent:@"escape-folder"];
    NSString *internalLink = [root stringByAppendingPathComponent:@"internal-link.mp3"];
    CHECK(symlink([external fileSystemRepresentation], [fileLink fileSystemRepresentation]) == 0, "create external file symlink");
    CHECK(symlink([outside fileSystemRepresentation], [dirLink fileSystemRepresentation]) == 0, "create external directory symlink");
    CHECK(symlink([unicode fileSystemRepresentation], [internalLink fileSystemRepresentation]) == 0, "create internal file symlink");
    NSError *error = nil;
    NSArray *files = [LMLibraryIndex audioFilesInDirectory:root error:&error];
    CHECK(files && !error && files.count == expected.count, "recursive index contains exactly supported regular audio files");
    for (NSString *path in expected) CHECK(Has(files, path), "all supported case-insensitive extensions and Unicode paths indexed");
    CHECK(![files containsObject:fileLink] && ![files containsObject:dirLink] && ![files containsObject:internalLink] && !Has(files, external), "all symlinks and outside paths excluded");
    CHECK(!Has(files, unknown) && !Has(files, [root stringByAppendingPathComponent:@"not-a-file.mp3"]), "unknown extension and directory with audio extension excluded");
    for (NSUInteger i = 1; i < files.count; ++i) CHECK([[files objectAtIndex:i-1] localizedCaseInsensitiveCompare:[files objectAtIndex:i]] != NSOrderedDescending, "index ordering is case-insensitive sorted");
    CHECK([[LMLibraryIndex filterFiles:files query:@"CAFE" directory:root] count] == 1, "filter handles case and diacritics");
    CHECK([[LMLibraryIndex filterFiles:files query:@"музыка" directory:root] count] == 1, "filter handles Cyrillic case");
    CHECK([[LMLibraryIndex filterFiles:files query:@"подборка с" directory:root] count] == 1, "filter matches relative folder names and spaces");
    CHECK([[LMLibraryIndex filterFiles:files query:@"Documents" directory:root] count] == 0, "filter does not match absolute parent directory");
    CHECK([[LMLibraryIndex filterFiles:files query:@"" directory:root] isEqual:files], "empty query preserves sorted files");
    CHECK([[LMLibraryIndex filterFiles:files query:nil directory:root] isEqual:files], "nil query safely means empty");
    NSArray *reversed = [[files reverseObjectEnumerator] allObjects];
    CHECK([[LMLibraryIndex filterFiles:reversed query:@"" directory:root] isEqual:reversed], "filter preserves caller order");
    NSArray *unsafe = [NSArray arrayWithObjects:[files objectAtIndex:0], external, fileLink, [NSNull null], @42, @"relative.mp3", nil];
    CHECK([[LMLibraryIndex filterFiles:unsafe query:@"" directory:root] count] == 1, "filter drops outside prefix-neighbor, escaping symlink and nonstring inputs");
    CHECK([[LMLibraryIndex filterFiles:nil query:@"" directory:root] count] == 0, "nil files safely empty");
    CHECK([[LMLibraryIndex filterFiles:(id)@42 query:@"" directory:root] count] == 0, "nonarray files safely empty");
    CHECK([[LMLibraryIndex filterFiles:files query:@"" directory:nil] count] == 0, "nil filter directory safely empty");
    NSString *missing = [base stringByAppendingPathComponent:@"missing"];
    error = nil; CHECK(![LMLibraryIndex audioFilesInDirectory:missing error:&error] && error, "missing directory returns error");
    CHECK(![manager fileExistsAtPath:missing], "index is read-only and does not create missing directory");
    error = nil; CHECK(![LMLibraryIndex audioFilesInDirectory:unknown error:&error] && error, "file as root returns error");
    error = nil; CHECK(![LMLibraryIndex audioFilesInDirectory:nil error:&error] && error, "nil root returns error");
    error = nil; CHECK(![LMLibraryIndex audioFilesInDirectory:(id)[NSNull null] error:&error] && error, "nonstrings root returns error");
    NSString *empty = [base stringByAppendingPathComponent:@"empty"]; [manager createDirectoryAtPath:empty withIntermediateDirectories:NO attributes:nil error:NULL];
    error = nil; CHECK([[LMLibraryIndex audioFilesInDirectory:empty error:&error] count] == 0 && !error, "empty directory indexes successfully");
    [manager removeItemAtPath:base error:NULL];
    printf("Library contracts: %d checks, %d failures\n", checks, failures); [pool drain]; return failures ? 1 : 0;
}
