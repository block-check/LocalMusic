#import "LMLibraryIndex.h"

static NSError *LMIndexError(NSString *message) {
    return [NSError errorWithDomain:@"LocalMusic.Library" code:1 userInfo:
        [NSDictionary dictionaryWithObject:message forKey:NSLocalizedDescriptionKey]];
}
static NSString *LMIndexPath(id value) {
    if (![value isKindOfClass:[NSString class]] || ![value length]) return nil;
    for (NSUInteger i = 0; i < [value length]; ++i) if ([value characterAtIndex:i] == 0) return nil;
    NSString *path = value;
    if (![path isAbsolutePath]) path = [[[NSFileManager defaultManager] currentDirectoryPath] stringByAppendingPathComponent:path];
    return [[path stringByStandardizingPath] stringByResolvingSymlinksInPath];
}
static NSString *LMIndexPrefix(NSString *root) { return [root isEqualToString:@"/"] ? @"/" : [root stringByAppendingString:@"/"]; }
static NSString *LMIndexFold(NSString *text) {
    /* Explicit canonical decomposition makes diacritic-insensitive matching
     * deterministic across Foundation implementations, including GNUstep. */
    NSString *decomposed = [text decomposedStringWithCanonicalMapping];
    return [[[decomposed componentsSeparatedByCharactersInSet:[NSCharacterSet nonBaseCharacterSet]] componentsJoinedByString:@""] lowercaseString];
}

@implementation LMLibraryIndex
+ (NSArray *)audioFilesInDirectory:(NSString *)directory error:(NSError **)error {
    NSString *root = LMIndexPath(directory);
    if (!root) { if (error) *error = LMIndexError(@"Некорректная директория библиотеки."); return nil; }
    NSFileManager *manager = [NSFileManager defaultManager];
    NSError *failure = nil;
    NSDictionary *attributes = [manager attributesOfItemAtPath:root error:&failure];
    if (!attributes || ![[attributes objectForKey:NSFileType] isEqualToString:NSFileTypeDirectory]) {
        if (error) *error = failure ?: LMIndexError(@"Библиотека должна быть директорией."); return nil;
    }
    NSString *prefix = LMIndexPrefix(root);
    NSSet *extensions = [NSSet setWithObjects:@"mp3", @"m4a", @"aac", @"wav", @"aif", @"aiff", @"caf", nil];
    NSMutableArray *pending = [NSMutableArray arrayWithObject:root];
    NSMutableArray *tracks = [NSMutableArray array];
    while ([pending count]) {
        NSString *parent = [[[pending lastObject] retain] autorelease];
        [pending removeLastObject];
        NSArray *names = [manager contentsOfDirectoryAtPath:parent error:&failure];
        if (!names) { if (error) *error = failure ?: LMIndexError(@"Не удалось прочитать библиотеку."); return nil; }
        for (NSString *name in names) {
            NSString *path = [parent stringByAppendingPathComponent:name];
            NSDictionary *entry = [manager attributesOfItemAtPath:path error:&failure];
            if (!entry) { if (error) *error = failure ?: LMIndexError(@"Не удалось прочитать файл библиотеки."); return nil; }
            NSString *type = [entry objectForKey:NSFileType];
            if ([type isEqualToString:NSFileTypeSymbolicLink]) continue;
            NSString *resolved = LMIndexPath(path);
            if (![resolved hasPrefix:prefix]) continue;
            if ([type isEqualToString:NSFileTypeDirectory]) [pending addObject:resolved];
            else if ([type isEqualToString:NSFileTypeRegular] && [extensions containsObject:[[name pathExtension] lowercaseString]]) [tracks addObject:resolved];
        }
    }
    [tracks sortUsingSelector:@selector(localizedCaseInsensitiveCompare:)];
    return tracks;
}
+ (NSArray *)filterFiles:(NSArray *)files query:(NSString *)query directory:(NSString *)directory {
    NSString *root = LMIndexPath(directory);
    if (!root || ![files isKindOfClass:[NSArray class]]) return [NSArray array];
    if (![query isKindOfClass:[NSString class]]) query = @"";
    NSString *foldedQuery = LMIndexFold(query);
    NSString *prefix = LMIndexPrefix(root);
    NSMutableArray *matches = [NSMutableArray array];
    for (id file in files) {
        if (![file isKindOfClass:[NSString class]] || ![file isAbsolutePath]) continue;
        NSString *canonical = LMIndexPath(file);
        if (![canonical hasPrefix:prefix]) continue;
        /* Return the original file spelling/order, while containment is tested
         * after canonicalization. The normal index already yields canonical paths. */
        NSString *relative = [canonical substringFromIndex:[prefix length]];
        if (![query length] || [LMIndexFold(relative) rangeOfString:foldedQuery options:NSCaseInsensitiveSearch].location != NSNotFound) [matches addObject:file];
    }
    return matches;
}
@end
