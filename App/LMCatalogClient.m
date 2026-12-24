#import "LMCatalogClient.h"
#import <dispatch/dispatch.h>
#include <string.h>

/* Reuse the existing authenticated exact-host request and JSON envelope reader.
 * This internal declaration adds no alternate credential or transport path. */
@interface LMAPIClient (LMCatalogRequest)
- (void)requestPath:(NSString *)path completion:(LMAPICompletion)completion;
@end

static NSError *LMCatalogError(NSString *message) {
    return [NSError errorWithDomain:@"LocalMusic.Catalog" code:1 userInfo:
        [NSDictionary dictionaryWithObject:message forKey:NSLocalizedDescriptionKey]];
}
static NSString *LMCatalogID(id value) {
    if ([value isKindOfClass:[NSNumber class]]) value = [value stringValue];
    return [value isKindOfClass:[NSString class]] && [value length] && [value length] <= 128 ? value : nil;
}
static NSString *LMCatalogRadioTrackID(id value) {
    if ([value isKindOfClass:[NSNumber class]]) {
        const char *type = [value objCType];
        if (!type || strchr("fd", type[0]) || value == [NSNumber numberWithBool:YES] || value == [NSNumber numberWithBool:NO]) return nil;
        value = [value stringValue];
    }
    if (![value isKindOfClass:[NSString class]] || ![value length] || [value length] > 39) return nil;
    NSArray *parts = [value componentsSeparatedByString:@":"];
    if ([parts count] > 2) return nil;
    NSString *number = nil;
    for (NSString *part in parts) {
        if (![part length] || [part length] > 19) return nil;
        unsigned long long parsed = 0;
        for (NSUInteger i = 0; i < [part length]; ++i) {
            unichar c = [part characterAtIndex:i];
            if (c < '0' || c > '9' || parsed > (0x7fffffffffffffffULL - (c - '0')) / 10) return nil;
            parsed = parsed * 10 + c - '0';
        }
        if (!parsed) return nil;
        if (!number) number = [NSString stringWithFormat:@"%llu", parsed];
    }
    return number;
}
static NSString *LMCatalogEscape(NSString *value) {
    NSData *data = [value dataUsingEncoding:NSUTF8StringEncoding];
    const unsigned char *bytes = [data bytes];
    NSMutableString *escaped = [NSMutableString string];
    for (NSUInteger i = 0; i < [data length]; ++i) {
        unsigned char c = bytes[i];
        if ((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
            (c >= '0' && c <= '9') || c == '-' || c == '.' || c == '_' || c == '~') [escaped appendFormat:@"%c", c];
        else [escaped appendFormat:@"%%%02X", c];
    }
    return escaped;
}
static void LMCatalogReject(LMAPICompletion completion, NSString *message) {
    dispatch_async(dispatch_get_main_queue(), ^{ if (completion) completion(nil, LMCatalogError(message)); });
}
static NSArray *LMCatalogTracks(id records, BOOL wrappers) {
    if (![records isKindOfClass:[NSArray class]] || [records count] > 10000) return nil;
    NSMutableArray *tracks = [NSMutableArray array];
    for (id record in records) {
        if (![record isKindOfClass:[NSDictionary class]]) continue;
        id track = wrappers ? [record objectForKey:@"track"] : record;
        if (![track isKindOfClass:[NSDictionary class]] || !LMCatalogID([track objectForKey:@"id"])) continue;
        [tracks addObject:track];
    }
    return tracks;
}

@interface LMCatalogClient ()
- (void)artistID:(NSString *)artistID page:(NSUInteger)page seen:(NSUInteger)seen accumulated:(NSMutableArray *)tracks completion:(LMAPICompletion)completion;
@end

@implementation LMCatalogClient
+ (LMCatalogClient *)sharedClient {
    static LMCatalogClient *client = nil;
    @synchronized(self) { if (!client) client = [[self alloc] init]; }
    return client;
}
- (void)artistTracksForID:(NSString *)artistID completion:(LMAPICompletion)completion {
    artistID = LMCatalogID(artistID);
    if (!artistID) { LMCatalogReject(completion, @"No artist specified."); return; }
    [self artistID:artistID page:0 seen:0 accumulated:[NSMutableArray array] completion:completion];
}
- (void)artistID:(NSString *)artistID page:(NSUInteger)page seen:(NSUInteger)seen accumulated:(NSMutableArray *)tracks completion:(LMAPICompletion)completion {
    NSString *path = [NSString stringWithFormat:@"/artists/%@/tracks?page=%lu&page-size=50", LMCatalogEscape(artistID), (unsigned long)page];
    [[LMAPIClient sharedClient] requestPath:path completion:^(id result, NSError *error) {
        if (error) { if (completion) completion(nil, error); return; }
        id records = [result isKindOfClass:[NSDictionary class]] ? [result objectForKey:@"tracks"] : nil;
        NSArray *batch = LMCatalogTracks(records, NO);
        if (!batch || [records count] > 50) { if (completion) completion(nil, LMCatalogError(@"Invalid artist track list.")); return; }
        [tracks addObjectsFromArray:batch];
        id pager = [result objectForKey:@"pager"];
        id total = [pager isKindOfClass:[NSDictionary class]] ? [pager objectForKey:@"total"] : nil;
        if ((pager && ![pager isKindOfClass:[NSDictionary class]]) ||
            (total && (![total isKindOfClass:[NSNumber class]] || [total longLongValue] < 0))) {
            if (completion) completion(nil, LMCatalogError(@"Invalid artist pagination.")); return;
        }
        NSUInteger nextSeen = seen + [records count];
        BOOL more = [total isKindOfClass:[NSNumber class]] && [total unsignedLongLongValue] > nextSeen && [records count] > 0;
        if (more && page >= 19) { if (completion) completion(nil, LMCatalogError(@"This discography is too large to load at once. Use search to find a track.")); return; }
        if (more) [self artistID:artistID page:page + 1 seen:nextSeen accumulated:tracks completion:completion];
        else if (completion) completion([[tracks copy] autorelease], nil);
    }];
}
- (void)albumTracksForID:(NSString *)albumID completion:(LMAPICompletion)completion {
    albumID = LMCatalogID(albumID);
    if (!albumID) { LMCatalogReject(completion, @"No album specified."); return; }
    NSString *path = [NSString stringWithFormat:@"/albums/%@/with-tracks", LMCatalogEscape(albumID)];
    [[LMAPIClient sharedClient] requestPath:path completion:^(id result, NSError *error) {
        if (error) { if (completion) completion(nil, error); return; }
        id volumes = [result isKindOfClass:[NSDictionary class]] ? [result objectForKey:@"volumes"] : nil;
        if (![volumes isKindOfClass:[NSArray class]] || [volumes count] > 1000) {
            if (completion) completion(nil, LMCatalogError(@"Invalid album disc list.")); return;
        }
        NSMutableArray *flattened = [NSMutableArray array];
        NSUInteger scanned = 0;
        for (id volume in volumes) {
            NSArray *tracks = LMCatalogTracks(volume, NO);
            if (!tracks || [volume count] > 10000 - scanned) {
                if (completion) completion(nil, LMCatalogError(@"The album is invalid or too large.")); return;
            }
            scanned += [volume count];
            [flattened addObjectsFromArray:tracks];
        }
        if (completion) completion(flattened, nil);
    }];
}
- (void)playlistTracksForUserID:(NSString *)userID kind:(NSString *)kind completion:(LMAPICompletion)completion {
    userID = LMCatalogID(userID); kind = LMCatalogID(kind);
    if (!userID || !kind) { LMCatalogReject(completion, @"No playlist or owner specified."); return; }
    NSString *path = [NSString stringWithFormat:@"/users/%@/playlists/%@", LMCatalogEscape(userID), LMCatalogEscape(kind)];
    [[LMAPIClient sharedClient] requestPath:path completion:^(id result, NSError *error) {
        if (error) { if (completion) completion(nil, error); return; }
        NSArray *tracks = LMCatalogTracks([result isKindOfClass:[NSDictionary class]] ? [result objectForKey:@"tracks"] : nil, YES);
        if (completion) completion(tracks, tracks ? nil : LMCatalogError(@"Invalid playlist contents."));
    }];
}
- (void)playlistsForUserID:(NSString *)userID completion:(LMAPICompletion)completion {
    userID = LMCatalogID(userID);
    if (!userID) { LMCatalogReject(completion, @"No account specified."); return; }
    NSString *path = [NSString stringWithFormat:@"/users/%@/playlists/list", LMCatalogEscape(userID)];
    [[LMAPIClient sharedClient] requestPath:path completion:^(id result, NSError *error) {
        if (error) { if (completion) completion(nil, error); return; }
        if (![result isKindOfClass:[NSArray class]] || [result count] > 10000) {
            if (completion) completion(nil, LMCatalogError(@"Invalid playlist list.")); return;
        }
        NSMutableArray *playlists = [NSMutableArray array];
        for (id playlist in result) if ([playlist isKindOfClass:[NSDictionary class]] && LMCatalogID([playlist objectForKey:@"kind"])) [playlists addObject:playlist];
        if (completion) completion(playlists, nil);
    }];
}
- (void)waveTracksAfterID:(NSString *)trackID completion:(LMAPICompletion)completion {
    if (trackID && !LMCatalogID(trackID)) { LMCatalogReject(completion, @"Invalid previous Wave track."); return; }
    /* Original verified station GET fallback (0x64ace, 0x64b02), without
     * inventing POST session/feedback semantics or copying OAuth app secrets. */
    NSString *path = @"/rotor/station/user%3Aonyourwave/tracks?settings2=true";
    if (trackID) path = [path stringByAppendingFormat:@"&queue=%@", LMCatalogEscape(LMCatalogID(trackID))];
    [[LMAPIClient sharedClient] requestPath:path completion:^(id result, NSError *error) {
        if (error) { if (completion) completion(nil, error); return; }
        NSArray *tracks = LMCatalogTracks([result isKindOfClass:[NSDictionary class]] ? [result objectForKey:@"sequence"] : nil, YES);
        if (completion) completion(tracks, tracks ? nil : LMCatalogError(@"Yandex returned an unsupported Wave response."));
    }];
}
- (void)stationTracksForTrackID:(NSString *)trackID afterID:(NSString *)afterID completion:(LMAPICompletion)completion {
    NSString *seed = LMCatalogRadioTrackID(trackID);
    NSString *cursor = afterID ? LMCatalogRadioTrackID(afterID) : nil;
    if (!seed || (afterID && !cursor)) { LMCatalogReject(completion, @"Invalid track radio seed or previous track."); return; }
    /* Read-only legacy station protocol. queue advances the same track station;
     * passing the seed only in queue would still request the user's My Wave. */
    NSString *station = [@"track:" stringByAppendingString:seed];
    NSString *path = [NSString stringWithFormat:@"/rotor/station/%@/tracks?settings2=true", LMCatalogEscape(station)];
    if (cursor) path = [path stringByAppendingFormat:@"&queue=%@", LMCatalogEscape(cursor)];
    [[LMAPIClient sharedClient] requestPath:path completion:^(id result, NSError *error) {
        if (error) { if (completion) completion(nil, error); return; }
        NSArray *tracks = LMCatalogTracks([result isKindOfClass:[NSDictionary class]] ? [result objectForKey:@"sequence"] : nil, YES);
        if (completion) completion(tracks, tracks ? nil : LMCatalogError(@"Yandex returned an unsupported track radio response."));
    }];
}
@end
