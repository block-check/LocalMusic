#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#include <Block.h>
#import "LMFileDownload.h"
#import "LMAPIClient.h"
#import "LMHTTPTransport.h"
#include "LMTransportRules.h"

static NSMutableArray *pending;
static NSString *directory;
static BOOL lowDisk;
static int checks, failures;
#define CHECK(x, message) do { ++checks; if (!(x)) { ++failures; fprintf(stderr, "FAIL: %s\n", message); } } while (0)

/* The filesystem, production LMFileDownload lifecycle and block ownership are
 * real. Only network transport, reported free space and Foundation response
 * MIME interpretation (different on GNUstep) are explicit test fixtures. */
@interface NSFileManager (LMDownloadTests)
- (NSDictionary *)lm_testAttributesOfFileSystemForPath:(NSString *)path error:(NSError **)error;
@end
@implementation NSFileManager (LMDownloadTests)
- (NSDictionary *)lm_testAttributesOfFileSystemForPath:(NSString *)path error:(NSError **)error {
    if (lowDisk) return [NSDictionary dictionaryWithObject:[NSNumber numberWithUnsignedLongLong:100 * 1024 * 1024] forKey:NSFileSystemFreeSize];
    return [self lm_testAttributesOfFileSystemForPath:path error:error];
}
@end

@interface LMPendingDownload : NSOperation {
    NSString *_path;
    LMHTTPCompletion _callback;
}
@property(nonatomic, readonly) NSString *path;
- (id)initWithPath:(NSString *)path completion:(LMHTTPCompletion)callback;
- (void)complete:(NSHTTPURLResponse *)response error:(NSError *)error;
@end
@implementation LMPendingDownload
@synthesize path = _path;
- (id)initWithPath:(NSString *)path completion:(LMHTTPCompletion)callback {
    if ((self = [super init])) { _path = [path copy]; _callback = Block_copy(callback); } return self;
}
- (void)complete:(NSHTTPURLResponse *)response error:(NSError *)error { if (_callback) _callback(nil, response, error); }
- (void)cancel { [super cancel]; [self complete:nil error:[NSError errorWithDomain:@"Fixture.Cancelled" code:NSURLErrorCancelled userInfo:nil]]; }
- (void)dealloc { [_path release]; Block_release(_callback); [super dealloc]; }
@end

@interface LMFixtureResponse : NSHTTPURLResponse @end
@implementation LMFixtureResponse
- (NSString *)MIMEType {
    for (NSString *key in [self allHeaderFields]) if ([key caseInsensitiveCompare:@"Content-Type"] == NSOrderedSame) return [[[self allHeaderFields] objectForKey:key] lowercaseString];
    return nil;
}
@end

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wincomplete-implementation"
@implementation LMAPIClient
+ (BOOL)isAllowedMediaURL:(NSURL *)url {
    return [[[url scheme] lowercaseString] isEqual:@"https"] && ![url user] && ![url password] &&
        (![url port] || [[url port] integerValue] == 443) && LMTransportMediaHostAllowed([[[url host] lowercaseString] UTF8String]);
}
@end
@implementation LMHTTPTransport
+ (NSOperation *)downloadURL:(NSURL *)url toPath:(NSString *)path completion:(LMHTTPCompletion)completion {
    LMPendingDownload *operation = [[[LMPendingDownload alloc] initWithPath:path completion:completion] autorelease];
    [pending addObject:operation]; return operation;
}
@end
#pragma clang diagnostic pop

static NSString *Destination(NSString *name) { return [directory stringByAppendingPathComponent:name]; }
static LMFileDownload *Download(NSString *path, LMDownloadCompletion completion) {
    return [[LMFileDownload alloc] initWithURL:[NSURL URLWithString:@"https://test.storage.yandex.net/song.mp3"] destination:path completion:completion];
}
static LMPendingDownload *Last(void) { return [pending lastObject]; }
static NSHTTPURLResponse *Response(NSInteger status, NSString *mime) {
    NSDictionary *headers = mime ? [NSDictionary dictionaryWithObject:mime forKey:@"Content-Type"] : [NSDictionary dictionary];
    return [[[LMFixtureResponse alloc] initWithURL:[NSURL URLWithString:@"https://test.storage.yandex.net/song.mp3"] statusCode:status HTTPVersion:@"HTTP/1.1" headerFields:headers] autorelease];
}
static void WriteTemporary(NSString *text) { if (text) CHECK([[text dataUsingEncoding:NSUTF8StringEncoding] writeToFile:Last().path atomically:NO], "fixture writes actual production temporary file"); }
static void Reset(void) { [pending removeAllObjects]; lowDisk = NO; }

static void TestSuccessfulMove(void) {
    Reset(); __block int callbacks = 0; __block NSURL *result = nil; __block NSError *failure = nil;
    NSString *path = Destination(@"success.mp3");
    LMFileDownload *download = Download(path, ^(NSURL *file, NSError *error) { ++callbacks; result = file; failure = error; });
    [download start]; [download start];
    CHECK(pending.count == 1, "starting twice produces one transport operation");
    CHECK(![[NSFileManager defaultManager] fileExistsAtPath:path], "destination invisible before success");
    NSString *temporary = [[Last().path copy] autorelease];
    WriteTemporary(@"ID3 audio fixture"); [Last() complete:Response(200, @"audio/mpeg") error:nil];
    CHECK(callbacks == 1 && result && !failure && [result.path isEqual:path], "success completion delivered exactly once with file URL");
    CHECK([[[NSString alloc] initWithContentsOfFile:path encoding:NSUTF8StringEncoding error:NULL] autorelease] != nil, "successful file moved into destination");
    CHECK(![[NSFileManager defaultManager] fileExistsAtPath:temporary], "success temporary path removed");
    [Last() complete:Response(200, @"audio/mpeg") error:nil]; [download cancel];
    CHECK(callbacks == 1, "late duplicate completion/cancel cannot redeliver"); [download release];
}

static void TestRejectedResults(void) {
    NSArray *names = [NSArray arrayWithObjects:@"html", @"empty", @"status", @"status0", @"network", @"missing", nil];
    for (NSString *name in names) {
        Reset(); __block int callbacks = 0; __block NSError *failure = nil; __block NSURL *result = nil;
        NSString *path = Destination([name stringByAppendingString:@".mp3"]);
        LMFileDownload *download = Download(path, ^(NSURL *file, NSError *error) { ++callbacks; result = file; failure = error; });
        [download start]; NSString *temporary = [[Last().path copy] autorelease];
        if (![name isEqual:@"missing"]) WriteTemporary([name isEqual:@"empty"] ? @"" : @"data");
        NSHTTPURLResponse *response = [name isEqual:@"status0"] ? nil : Response([name isEqual:@"status"] ? 403 : 200, [name isEqual:@"html"] ? @"text/html" : @"audio/mpeg");
        NSError *error = [name isEqual:@"network"] ? [NSError errorWithDomain:@"Fixture.Network" code:7 userInfo:nil] : nil;
        [Last() complete:response error:error];
        CHECK(callbacks == 1 && !result && failure, "invalid status/MIME/empty/missing/error rejects with one terminal callback");
        CHECK(![[NSFileManager defaultManager] fileExistsAtPath:path], "rejected result never creates destination");
        CHECK(![[NSFileManager defaultManager] fileExistsAtPath:temporary], "rejected temporary file cleaned up");
        [download release];
    }
}

static void TestExistingDestination(void) {
    Reset(); NSString *path = Destination(@"existing.mp3"); [@"original" writeToFile:path atomically:NO encoding:NSUTF8StringEncoding error:NULL];
    __block int callbacks = 0; __block NSError *failure = nil;
    LMFileDownload *download = Download(path, ^(NSURL *file, NSError *error) { ++callbacks; failure = error; });
    [download start]; WriteTemporary(@"replacement"); NSString *temporary = [[Last().path copy] autorelease];
    [Last() complete:Response(200, @"audio/mpeg") error:nil];
    CHECK(callbacks == 1 && failure, "existing destination yields move error");
    CHECK([[NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:NULL] isEqual:@"original"], "existing destination never overwritten");
    CHECK(![[NSFileManager defaultManager] fileExistsAtPath:temporary], "failed move removes temporary file"); [download release];
}

static void TestCancellationAndInputs(void) {
    Reset(); __block int callbacks = 0; __block NSError *failure = nil;
    NSString *path = Destination(@"cancel.mp3");
    LMFileDownload *download = Download(path, ^(NSURL *file, NSError *error) { ++callbacks; failure = error; });
    [download start]; WriteTemporary(@"partial"); NSString *temporary = [[Last().path copy] autorelease];
    [download cancel];
    CHECK([Last() isCancelled], "cancel propagates to transport operation");
    CHECK(callbacks == 1 && failure, "cancel receives terminal completion");
    CHECK(![[NSFileManager defaultManager] fileExistsAtPath:temporary] && ![[NSFileManager defaultManager] fileExistsAtPath:path], "cancel removes partial file and no destination"); [download release];
    Reset(); callbacks = 0;
    download = Download(Destination(@"before-start.mp3"), ^(NSURL *file, NSError *error) { ++callbacks; failure = error; });
    [download cancel]; [download start]; CHECK(callbacks == 1 && failure && pending.count == 0, "cancel before start prevents operation"); [download release];
    NSArray *bad = [NSArray arrayWithObjects:@"http://storage.yandex.net/x", @"https://evil.test/x", @"https://storage.yandex.net.evil.test/x", @"https://user:secret@storage.yandex.net/x", nil];
    for (NSString *url in bad) {
        Reset(); callbacks = 0;
        download = [[LMFileDownload alloc] initWithURL:[NSURL URLWithString:url] destination:Destination(@"bad.mp3") completion:^(NSURL *file, NSError *error) { ++callbacks; failure = error; }];
        [download start]; CHECK(callbacks == 1 && failure && pending.count == 0, "unsafe media URL rejected before transport"); [download release];
    }
    Reset(); callbacks = 0; lowDisk = YES;
    download = Download(Destination(@"low-disk.mp3"), ^(NSURL *file, NSError *error) { ++callbacks; failure = error; });
    [download start]; CHECK(callbacks == 1 && failure && pending.count == 0, "low disk rejects before transport"); [download release]; lowDisk = NO;
}

int main(void) {
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    pending = [[NSMutableArray alloc] init];
    directory = [[NSTemporaryDirectory() stringByAppendingPathComponent:[[NSProcessInfo processInfo] globallyUniqueString]] copy];
    [[NSFileManager defaultManager] createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:nil error:NULL];
    Method original = class_getInstanceMethod([NSFileManager class], @selector(attributesOfFileSystemForPath:error:));
    Method fixture = class_getInstanceMethod([NSFileManager class], @selector(lm_testAttributesOfFileSystemForPath:error:));
    method_exchangeImplementations(original, fixture);
    TestSuccessfulMove(); TestRejectedResults(); TestExistingDestination(); TestCancellationAndInputs();
    method_exchangeImplementations(original, fixture);
    [pending removeAllObjects]; [pending release]; [[NSFileManager defaultManager] removeItemAtPath:directory error:NULL]; [directory release];
    printf("Download contracts: %d checks, %d failures\n", checks, failures);
    [pool drain]; return failures ? 1 : 0;
}
