#import <Foundation/Foundation.h>
#import "LMCatalogClient.h"
#import "LMCredentials.h"
#import "LMHTTPTransport.h"

static NSMutableArray *fixtures, *requests;
static NSString *token;
static int checks, failures;
#define CHECK(x, label) do { ++checks; if (!(x)) { ++failures; fprintf(stderr, "FAIL: %s\n", label); } } while (0)

/* Actual catalog + API/envelope/auth/URL encoding implementations execute.
 * Only Keychain and transport external effects are synchronous test doubles. */
@implementation LMCredentials
+ (NSString *)token { return token; }
+ (BOOL)setToken:(NSString *)value error:(NSError **)error { token = value; return YES; }
+ (void)deleteToken { token = nil; }
@end
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wincomplete-implementation"
@implementation LMHTTPTransport
+ (NSOperation *)sendRequest:(NSURLRequest *)request completion:(LMHTTPCompletion)completion {
    [requests addObject:[[request copy] autorelease]];
    if (![fixtures count]) { completion(nil, nil, [NSError errorWithDomain:@"Fixture" code:77 userInfo:nil]); return nil; }
    id fixture = [[[fixtures objectAtIndex:0] retain] autorelease]; [fixtures removeObjectAtIndex:0];
    if ([fixture isKindOfClass:[NSError class]]) completion(nil, nil, fixture);
    else completion([NSJSONSerialization dataWithJSONObject:[NSDictionary dictionaryWithObject:fixture forKey:@"result"] options:0 error:NULL], nil, nil);
    return nil;
}
@end
#pragma clang diagnostic pop

static void Reset(void) { [fixtures removeAllObjects]; [requests removeAllObjects]; token = @"fixture-token"; }
static NSDictionary *Track(id identifier) { return [NSDictionary dictionaryWithObjectsAndKeys:identifier, @"id", @"Title", @"title", nil]; }
static NSDictionary *Wrap(id track) { return [NSDictionary dictionaryWithObject:track forKey:@"track"]; }
static NSString *URL(void) { return [[requests lastObject] URL].absoluteString; }
static BOOL Contains(NSString *string, NSString *needle) { return string && [string rangeOfString:needle options:NSCaseInsensitiveSearch].location != NSNotFound; }
static void CheckOrigin(void) {
    for (NSURLRequest *request in requests) {
        CHECK([request.URL.host isEqualToString:@"api.music.yandex.net"] && [request.URL.scheme isEqualToString:@"https"], "catalog uses exact HTTPS API origin");
        CHECK([[request valueForHTTPHeaderField:@"Authorization"] isEqualToString:@"OAuth fixture-token"], "catalog reuses Keychain API auth");
        CHECK([[request HTTPMethod] isEqualToString:@"GET"], "verified read-only catalog GET protocol");
    }
}

static void ArtistTests(void) {
    Reset(); [fixtures addObject:[NSDictionary dictionaryWithObject:[NSArray arrayWithObjects:Track(@1), Track(@"2"), @"bad", [NSNull null], Track([NSNull null]), nil] forKey:@"tracks"]];
    __block id output = nil; __block NSError *failure = nil;
    [[LMCatalogClient sharedClient] artistTracksForID:@"12&x/y" completion:^(id result, NSError *error) { output = result; failure = error; }];
    CHECK(!failure && [output count] == 2, "artist normalizes track dictionaries and skips unavailable/malformed items");
    CHECK(Contains(URL(), @"/artists/12%26x%2Fy/tracks?page=0&page-size=50"), "artist identifier cannot inject path/query"); CheckOrigin();
    Reset();
    [fixtures addObject:[NSDictionary dictionaryWithObjectsAndKeys:[NSArray arrayWithObjects:Track(@1), Track(@2), nil], @"tracks", [NSDictionary dictionaryWithObject:@3 forKey:@"total"], @"pager", nil]];
    [fixtures addObject:[NSDictionary dictionaryWithObjectsAndKeys:[NSArray arrayWithObject:Track(@3)], @"tracks", [NSDictionary dictionaryWithObject:@3 forKey:@"total"], @"pager", nil]];
    [[LMCatalogClient sharedClient] artistTracksForID:@"12" completion:^(id result, NSError *error) { output = result; failure = error; }];
    CHECK(!failure && [output count] == 3 && [requests count] == 2, "artist pager loads subsequent page");
    CHECK(Contains(URL(), @"page=1"), "artist second page advances");
    CHECK([[[output lastObject] objectForKey:@"id"] isEqual:@3], "artist page order preserved");
    Reset(); [fixtures addObject:[NSDictionary dictionaryWithObject:@"bad" forKey:@"tracks"]];
    [[LMCatalogClient sharedClient] artistTracksForID:@"12" completion:^(id result, NSError *error) { failure = error; }];
    CHECK(failure != nil, "artist malformed shape rejects");
    Reset(); NSError *network = [NSError errorWithDomain:@"Fixture" code:99 userInfo:nil]; [fixtures addObject:network];
    [[LMCatalogClient sharedClient] artistTracksForID:@"12" completion:^(id result, NSError *error) { failure = error; }];
    CHECK(failure == network, "artist propagates transport errors unchanged");
    Reset();
    [fixtures addObject:[NSDictionary dictionaryWithObjectsAndKeys:[NSArray arrayWithObjects:Track(@1), [NSNull null], nil], @"tracks", [NSDictionary dictionaryWithObject:@3 forKey:@"total"], @"pager", nil]];
    [fixtures addObject:[NSDictionary dictionaryWithObjectsAndKeys:[NSArray arrayWithObject:Track(@3)], @"tracks", [NSDictionary dictionaryWithObject:@3 forKey:@"total"], @"pager", nil]];
    [[LMCatalogClient sharedClient] artistTracksForID:@"12" completion:^(id result, NSError *error) { output = result; failure = error; }];
    CHECK(!failure && [output count] == 2 && requests.count == 2, "artist pagination counts unavailable records without losing later valid page");
    NSArray *badPagers = [NSArray arrayWithObjects:@"bad", [NSDictionary dictionaryWithObject:@"3" forKey:@"total"], [NSDictionary dictionaryWithObject:@(-1) forKey:@"total"], nil];
    for (id pager in badPagers) {
        Reset(); [fixtures addObject:[NSDictionary dictionaryWithObjectsAndKeys:[NSArray arrayWithObject:Track(@1)], @"tracks", pager, @"pager", nil]];
        [[LMCatalogClient sharedClient] artistTracksForID:@"12" completion:^(id result, NSError *error) { failure = error; }];
        CHECK(failure != nil, "malformed artist pagination rejects");
    }
    Reset(); NSMutableArray *fifty = [NSMutableArray array]; for (int i = 0; i < 50; ++i) [fifty addObject:Track(@1)];
    for (int i = 0; i < 20; ++i) [fixtures addObject:[NSDictionary dictionaryWithObjectsAndKeys:fifty, @"tracks", [NSDictionary dictionaryWithObject:@1001 forKey:@"total"], @"pager", nil]];
    [[LMCatalogClient sharedClient] artistTracksForID:@"12" completion:^(id result, NSError *error) { failure = error; }];
    CHECK(failure != nil && requests.count == 20, "artist pagination bounded to twenty batches with explicit error");
}

static void AlbumTests(void) {
    Reset(); [fixtures addObject:[NSDictionary dictionaryWithObject:[NSArray arrayWithObjects:
        [NSArray arrayWithObjects:Track(@1), Track(@2), nil], [NSArray arrayWithObjects:[NSNull null], Track(@3), nil], nil] forKey:@"volumes"]];
    __block id output = nil; __block NSError *failure = nil;
    [[LMCatalogClient sharedClient] albumTracksForID:@"22" completion:^(id result, NSError *error) { output = result; failure = error; }];
    CHECK(!failure && [output count] == 3, "album volumes flattened");
    CHECK([[[output objectAtIndex:0] objectForKey:@"id"] isEqual:@1] && [[[output objectAtIndex:2] objectForKey:@"id"] isEqual:@3], "album disc/track order preserved");
    CHECK(Contains(URL(), @"/albums/22/with-tracks"), "album endpoint"); CheckOrigin();
    NSArray *bad = [NSArray arrayWithObjects:[NSDictionary dictionary], [NSDictionary dictionaryWithObject:@"bad" forKey:@"volumes"],
        [NSDictionary dictionaryWithObject:[NSArray arrayWithObject:[NSNull null]] forKey:@"volumes"], nil];
    for (id item in bad) {
        Reset(); [fixtures addObject:item]; failure = nil;
        [[LMCatalogClient sharedClient] albumTracksForID:@"22" completion:^(id result, NSError *error) { failure = error; }];
        CHECK(failure != nil, "malformed album/volume shape rejects");
    }
    Reset(); NSMutableArray *oversized = [NSMutableArray array]; for (int i = 0; i < 10001; ++i) [oversized addObject:Track(@1)];
    [fixtures addObject:[NSDictionary dictionaryWithObject:[NSArray arrayWithObject:oversized] forKey:@"volumes"]];
    [[LMCatalogClient sharedClient] albumTracksForID:@"22" completion:^(id result, NSError *error) { failure = error; }];
    CHECK(failure != nil, "oversized album rejected with bounded validation");
}

static void PlaylistTests(void) {
    Reset(); [fixtures addObject:[NSDictionary dictionaryWithObject:[NSArray arrayWithObjects:Wrap(Track(@1)), Wrap(Track(@1)), Track(@2), Wrap([NSNull null]), nil] forKey:@"tracks"]];
    __block id output = nil; __block NSError *failure = nil;
    [[LMCatalogClient sharedClient] playlistTracksForUserID:@"3&x" kind:@"4/x" completion:^(id result, NSError *error) { output = result; failure = error; }];
    CHECK(!failure && [output count] == 2, "playlist unwraps track and preserves intentional duplicates");
    CHECK(Contains(URL(), @"/users/3%26x/playlists/4%2Fx"), "playlist owner/kind escaped"); CheckOrigin();
    Reset(); [fixtures addObject:[NSArray arrayWithObjects:[NSDictionary dictionaryWithObject:@1 forKey:@"kind"],
        [NSDictionary dictionaryWithObject:@"2" forKey:@"kind"], @"bad", [NSDictionary dictionaryWithObject:[NSNull null] forKey:@"kind"], nil]];
    [[LMCatalogClient sharedClient] playlistsForUserID:@"3" completion:^(id result, NSError *error) { output = result; failure = error; }];
    CHECK(!failure && [output count] == 2 && Contains(URL(), @"/users/3/playlists/list"), "playlist list normalizes kinds");
    Reset(); [fixtures addObject:[NSDictionary dictionary]]; failure = nil;
    [[LMCatalogClient sharedClient] playlistsForUserID:@"3" completion:^(id result, NSError *error) { failure = error; }];
    CHECK(failure != nil, "playlist list shape rejects");
}

static void WaveTests(void) {
    __block id output = nil; __block NSError *failure = nil;
    for (int after = 0; after < 2; ++after) {
        Reset(); [fixtures addObject:[NSDictionary dictionaryWithObject:[NSArray arrayWithObjects:Wrap(Track(@1)), Wrap([NSNull null]), Wrap(Track(@2)), nil] forKey:@"sequence"]];
        [[LMCatalogClient sharedClient] waveTracksAfterID:after ? @"1&queue=x" : nil completion:^(id result, NSError *error) { output = result; failure = error; }];
        CHECK(!failure && [output count] == 2, "wave unwraps validated sequence tracks");
        CHECK(Contains(URL(), @"/rotor/station/user%3Aonyourwave/tracks?settings2=true"), "wave uses exact original station GET fallback");
        CHECK(after ? Contains(URL(), @"&queue=1%26queue%3Dx") : !Contains(URL(), @"&queue="), "wave queue escaped and optional"); CheckOrigin();
    }
    Reset(); [fixtures addObject:[NSDictionary dictionaryWithObject:@"bad" forKey:@"sequence"]];
    [[LMCatalogClient sharedClient] waveTracksAfterID:nil completion:^(id result, NSError *error) { failure = error; }];
    CHECK(failure != nil, "malformed wave rejects instead of silently returning empty");
}

static void InvalidInputs(void) {
    LMCatalogClient *catalog = [LMCatalogClient sharedClient];
    __block NSUInteger rejected = 0;
    LMAPICompletion callback = ^(id result, NSError *error) { if (!result && error) ++rejected; };
    Reset();
    [catalog artistTracksForID:nil completion:callback]; [catalog albumTracksForID:(id)[NSNull null] completion:callback];
    [catalog playlistTracksForUserID:@"3" kind:@"" completion:callback]; [catalog playlistsForUserID:@"" completion:callback];
    [catalog waveTracksAfterID:(id)[NSNull null] completion:callback];
    CHECK(rejected == 5 && requests.count == 0, "invalid catalog inputs reject before network");
    Reset(); token = nil; rejected = 0;
    [catalog artistTracksForID:@"12" completion:callback];
    CHECK(rejected == 1 && requests.count == 0, "catalog cannot bypass missing Keychain token");
}

int main(void) {
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init]; fixtures = [[NSMutableArray alloc] init]; requests = [[NSMutableArray alloc] init];
    ArtistTests(); AlbumTests(); PlaylistTests(); WaveTests(); InvalidInputs();
    printf("Catalog contracts: %d checks, %d failures\n", checks, failures);
    [fixtures release]; [requests release]; [pool drain]; return failures ? 1 : 0;
}
