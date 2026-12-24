#import "LMPlaybackSession.h"
#import "LMPlaybackQueue.h"
#import "LMCredentials.h"
#import <CommonCrypto/CommonHMAC.h>
#include <sys/stat.h>
#include <fcntl.h>
#include <unistd.h>
#include <errno.h>
#include <math.h>
#include <string.h>
#include <stdlib.h>
#include <stdio.h>

#define LM_SESSION_LIMIT (2 * 1024 * 1024)
static NSError *LMSessionError(void) {
    return [NSError errorWithDomain:@"LocalMusic.PlaybackSession" code:1 userInfo:
        [NSDictionary dictionaryWithObject:@"The saved playback session is unavailable or invalid." forKey:NSLocalizedDescriptionKey]];
}
static NSData *LMSessionAccount(void) {
    NSString *token = [LMCredentials token];
    if (![token isKindOfClass:[NSString class]] || ![token length]) return nil;
    const char *label = "LocalMusic playback session version 1";
    NSData *bytes = [token dataUsingEncoding:NSUTF8StringEncoding]; unsigned char digest[32];
    CCHmac(kCCHmacAlgSHA256, label, strlen(label), [bytes bytes], [bytes length], digest);
    return [NSData dataWithBytes:digest length:sizeof(digest)];
}
static NSString *LMSessionText(id value, NSUInteger limit) {
    return [value isKindOfClass:[NSString class]] && [value length] <= limit ? value : nil;
}
static NSString *LMSessionID(id value, BOOL albumSuffix) {
    if ([value isKindOfClass:[NSNumber class]]) {
        const char *type = [value objCType];
        if (!type || strchr("fd", type[0])) return nil;
        value = [value stringValue];
    }
    if (![value isKindOfClass:[NSString class]] || ![value length] || [value length] > 40) return nil;
    NSArray *parts = [value componentsSeparatedByString:@":"];
    if ([parts count] > (albumSuffix ? 2u : 1u)) return nil;
    for (NSString *part in parts) {
        if (![part length] || [part length] > 19) return nil;
        unsigned long long number = 0;
        for (NSUInteger i = 0; i < [part length]; i++) {
            unichar c = [part characterAtIndex:i];
            if (c < '0' || c > '9' || number > (0x7fffffffffffffffULL - (c - '0')) / 10) return nil;
            number = number * 10 + c - '0';
        }
        if (!number) return nil;
    }
    return value;
}
static NSString *LMSessionCover(id value) {
    NSString *text = LMSessionText(value, 2048); if (![text length]) return nil;
    NSString *address = text;
    if ([address hasPrefix:@"//"]) address = [@"https:" stringByAppendingString:address];
    else if ([address rangeOfString:@"://"].location == NSNotFound) address = [@"https://" stringByAppendingString:address];
    address = [address stringByReplacingOccurrencesOfString:@"%%" withString:@"200x200"];
    NSURL *url = [NSURL URLWithString:address];
    if (![[url scheme] isEqual:@"https"] || ![[url host] isEqual:@"avatars.yandex.net"] || [url user] || [url password] || [url port] || [url query] || [url fragment]) return nil;
    return text;
}
static NSArray *LMSessionArtists(id value) {
    if (![value isKindOfClass:[NSArray class]] || [value count] > 16) return nil;
    NSMutableArray *result = [NSMutableArray array];
    for (id item in value) {
        if (![item isKindOfClass:[NSDictionary class]]) return nil;
        NSMutableDictionary *artist = [NSMutableDictionary dictionary];
        NSString *identifier = LMSessionID([item objectForKey:@"id"], NO), *name = LMSessionText([item objectForKey:@"name"], 512);
        if (identifier) [artist setObject:identifier forKey:@"id"];
        if (name) [artist setObject:name forKey:@"name"];
        [result addObject:artist];
    }
    return result;
}
static NSDictionary *LMSessionTrack(id raw) {
    if (![raw isKindOfClass:[NSDictionary class]]) return nil;
    NSString *identifier = LMSessionID([raw objectForKey:@"id"], YES); if (!identifier) return nil;
    NSMutableDictionary *track = [NSMutableDictionary dictionaryWithObject:identifier forKey:@"id"];
    NSString *title = LMSessionText([raw objectForKey:@"title"], 1024), *cover = LMSessionCover([raw objectForKey:@"coverUri"]);
    if (title) [track setObject:title forKey:@"title"];
    if (cover) [track setObject:cover forKey:@"coverUri"];
    id duration = [raw objectForKey:@"durationMs"];
    if ([duration isKindOfClass:[NSNumber class]] && duration != [NSNumber numberWithBool:YES] && duration != [NSNumber numberWithBool:NO]) {
        const char *type = [duration objCType];
        /* Optional API metadata is integral milliseconds, not a boolean or
         * floating value. Drop malformed duration without losing the queue. */
        if (type && strchr("cCsSiIlLqQ", type[0]) && [duration longLongValue] > 0 &&
            [duration unsignedLongLongValue] <= 7ULL * 86400 * 1000)
            [track setObject:[NSNumber numberWithLongLong:[duration longLongValue]] forKey:@"durationMs"];
    }
    id hints=[raw objectForKey:@"lyricsInfo"];
    if ([hints isKindOfClass:[NSDictionary class]]) {
        NSMutableDictionary *clean=[NSMutableDictionary dictionary];
        for (NSString *key in [NSArray arrayWithObjects:@"hasAvailableSyncLyrics",@"hasAvailableTextLyrics",nil]) {
            id flag=[hints objectForKey:key];
            if (flag==[NSNumber numberWithBool:YES] || flag==[NSNumber numberWithBool:NO]) [clean setObject:[NSNumber numberWithBool:[flag boolValue]] forKey:key];
        }
        if ([clean count]) [track setObject:clean forKey:@"lyricsInfo"];
    }
    id artists = [raw objectForKey:@"artists"];
    if (artists) { NSArray *clean = LMSessionArtists(artists); if (!clean) return nil; [track setObject:clean forKey:@"artists"]; }
    id albums = [raw objectForKey:@"albums"];
    if (albums) {
        if (![albums isKindOfClass:[NSArray class]] || [albums count] > 16) return nil;
        NSMutableArray *clean = [NSMutableArray array];
        for (id item in albums) {
            if (![item isKindOfClass:[NSDictionary class]]) return nil;
            NSMutableDictionary *album = [NSMutableDictionary dictionary];
            NSString *aid = LMSessionID([item objectForKey:@"id"], NO), *atitle = LMSessionText([item objectForKey:@"title"], 1024), *acover = LMSessionCover([item objectForKey:@"coverUri"]);
            if (aid) [album setObject:aid forKey:@"id"];
            if (atitle) [album setObject:atitle forKey:@"title"];
            if (acover) [album setObject:acover forKey:@"coverUri"];
            if ([item objectForKey:@"artists"]) { NSArray *a = LMSessionArtists([item objectForKey:@"artists"]); if (!a) return nil; [album setObject:a forKey:@"artists"]; }
            [clean addObject:album];
        }
        [track setObject:clean forKey:@"albums"];
    }
    return track;
}
static NSDictionary *LMSessionValidate(id raw, NSData *account) {
    if (![raw isKindOfClass:[NSDictionary class]] || !account || ![[raw objectForKey:@"account"] isEqual:account]) return nil;
    id version = [raw objectForKey:@"version"], tracks = [raw objectForKey:@"tracks"], time = [raw objectForKey:@"time"], wave = [raw objectForKey:@"wave"];
    NSString *origin = LMSessionText([raw objectForKey:@"origin"], 128);
    if (![version isKindOfClass:[NSNumber class]] || [version doubleValue] != 1 || ![tracks isKindOfClass:[NSArray class]] || ![tracks count] || [tracks count] > 1000 || ![time isKindOfClass:[NSNumber class]] || !isfinite([time doubleValue]) || [time doubleValue] < 0 || [time doubleValue] > 7*86400 || ![wave isKindOfClass:[NSNumber class]] || ([wave doubleValue] != 0 && [wave doubleValue] != 1) || !origin || [origin rangeOfString:@"://"].location != NSNotFound) return nil;
    id seed = [raw objectForKey:@"waveSeedTrackID"];
    if (seed && (![wave boolValue] || ![seed isKindOfClass:[NSString class]] ||
        !LMSessionID(seed,NO) || [seed hasPrefix:@"0"])) return nil;
    NSUInteger metadataRecords = [tracks count];
    for (id track in tracks) {
        if (![track isKindOfClass:[NSDictionary class]]) return nil;
        id artists = [track objectForKey:@"artists"], albums = [track objectForKey:@"albums"];
        if (artists && (![artists isKindOfClass:[NSArray class]] || [artists count] > 16)) return nil;
        if (albums && (![albums isKindOfClass:[NSArray class]] || [albums count] > 16)) return nil;
        metadataRecords += [artists count] + [albums count];
        for (id album in albums) {
            if (![album isKindOfClass:[NSDictionary class]]) return nil;
            id members = [album objectForKey:@"artists"];
            if (members && (![members isKindOfClass:[NSArray class]] || [members count] > 16)) return nil;
            metadataRecords += [members count];
        }
        if (metadataRecords > 20000) return nil;
    }
    NSMutableArray *clean = [NSMutableArray arrayWithCapacity:[tracks count]];
    for (id track in tracks) { NSDictionary *item = LMSessionTrack(track); if (!item) return nil; [clean addObject:item]; }
    LMPlaybackQueue *queue = [[[LMPlaybackQueue alloc] initWithTracks:clean sessionState:[raw objectForKey:@"queue"]] autorelease];
    if (!queue) return nil;
    NSMutableDictionary *snapshot = [NSMutableDictionary dictionaryWithObjectsAndKeys:@1,@"version",clean,@"tracks",[queue sessionState],@"queue",time,@"time",origin,@"origin",[NSNumber numberWithBool:[wave boolValue]],@"wave",nil];
    if (seed) [snapshot setObject:seed forKey:@"waveSeedTrackID"];
    return snapshot;
}
static NSString *LMSessionPath(NSString *directory, BOOL create) {
    if (![directory isKindOfClass:[NSString class]] || ![directory isAbsolutePath]) return nil;
    if (create && ![[NSFileManager defaultManager] createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:[NSDictionary dictionaryWithObject:@0700 forKey:NSFilePosixPermissions] error:NULL]) return nil;
    struct stat info;
    if (lstat([directory fileSystemRepresentation], &info) || !S_ISDIR(info.st_mode) || info.st_uid != geteuid()) return nil;
    return [directory stringByAppendingPathComponent:@"playback-session.plist"];
}
/* Inspect the binary-plist object graph before Foundation allocates it.
 * Depth/reference budgets reject cycles, nesting bombs and malformed offsets. */
static BOOL LMSessionUInt(const unsigned char *bytes, NSUInteger limit, NSUInteger at, unsigned width, unsigned long long *result) {
    if (!width || width > 8 || at > limit || width > limit-at) return NO;
    unsigned long long value=0; for(unsigned i=0;i<width;i++) value=(value<<8)|bytes[at+i]; *result=value; return YES;
}
static BOOL LMSessionObject(const unsigned char *bytes, NSUInteger table, unsigned offsetWidth, unsigned refWidth, unsigned long long count, unsigned long long object, unsigned depth, NSUInteger *budget) {
    if (depth > 8 || object >= count || !*budget) return NO; --*budget;
    unsigned long long offset=0; if (!LMSessionUInt(bytes,table+count*offsetWidth,table+object*offsetWidth,offsetWidth,&offset) || offset < 8 || offset >= table) return NO;
    unsigned tag=bytes[offset], type=tag>>4; unsigned long long length=tag&15; NSUInteger payload=(NSUInteger)offset+1;
    if (type==0) return tag==8 || tag==9;
    if (type==1 || type==2) { unsigned exponent=tag&15; return exponent <= 3 && ((NSUInteger)1<<exponent) <= table-payload; }
    if (type!=4 && type!=5 && type!=6 && type!=10 && type!=13) return NO;
    if (length==15) {
        if (payload>=table || (bytes[payload]>>4)!=1 || (bytes[payload]&15)>3) return NO;
        unsigned width=1u<<(bytes[payload]&15); ++payload;
        if (!LMSessionUInt(bytes,table,payload,width,&length)) return NO; payload+=width;
    }
    if (type==4 || type==5 || type==6) return length <= (table-payload)/(type==6?2:1);
    unsigned factor=type==13?2:1;
    if (length > (table-payload)/(refWidth*factor)) return NO;
    for(unsigned long long i=0;i<length*factor;i++) {
        unsigned long long child=0;
        if (!LMSessionUInt(bytes,table,payload+i*refWidth,refWidth,&child) || !LMSessionObject(bytes,table,offsetWidth,refWidth,count,child,depth+1,budget)) return NO;
    }
    return YES;
}
static BOOL LMSessionBinarySafe(NSData *data) {
    NSUInteger length=[data length]; if (length<40 || length>LM_SESSION_LIMIT) return NO;
    const unsigned char *bytes=[data bytes]; if (memcmp(bytes,"bplist00",8)) return NO;
    NSUInteger trailer=length-32; unsigned ow=bytes[trailer+6],rw=bytes[trailer+7];
    unsigned long long count=0,root=0,table=0;
    if (!ow || ow>8 || !rw || rw>8 || !LMSessionUInt(bytes,length,trailer+8,8,&count) || !LMSessionUInt(bytes,length,trailer+16,8,&root) || !LMSessionUInt(bytes,length,trailer+24,8,&table) || !count || count>100000 || table<8 || table>trailer || count>(trailer-table)/ow) return NO;
    NSUInteger budget=200000; return LMSessionObject(bytes,(NSUInteger)table,ow,rw,count,root,0,&budget);
}
@implementation LMPlaybackSession
+ (NSString *)defaultDirectory {
    NSArray *paths = NSSearchPathForDirectoriesInDomains(NSLibraryDirectory, NSUserDomainMask, YES);
    return [paths count] ? [[paths objectAtIndex:0] stringByAppendingPathComponent:@"Application Support/LocalMusic"] : nil;
}
+ (BOOL)saveTracks:(NSArray *)tracks queue:(LMPlaybackQueue *)queue time:(NSTimeInterval)time origin:(NSString *)origin wave:(BOOL)wave directory:(NSString *)directory error:(NSError **)error {
    return [self saveTracks:tracks queue:queue time:time origin:origin wave:wave waveSeedTrackID:nil directory:directory error:error];
}
+ (BOOL)saveTracks:(NSArray *)tracks queue:(LMPlaybackQueue *)queue time:(NSTimeInterval)time origin:(NSString *)origin wave:(BOOL)wave waveSeedTrackID:(NSString *)seed directory:(NSString *)directory error:(NSError **)error {
    NSData *account = LMSessionAccount();
    if (!account || !queue) { if (error) *error = LMSessionError(); return NO; }
    NSMutableDictionary *raw = [NSMutableDictionary dictionaryWithObjectsAndKeys:@1,@"version",account,@"account",tracks ?: [NSArray array],@"tracks",[queue sessionState],@"queue",[NSNumber numberWithDouble:time],@"time",origin ?: @"",@"origin",[NSNumber numberWithBool:wave],@"wave",nil];
    if (seed) [raw setObject:seed forKey:@"waveSeedTrackID"];
    NSDictionary *clean = LMSessionValidate(raw,account);
    if (!clean) { if (error) *error = LMSessionError(); return NO; }
    NSMutableDictionary *stored = [NSMutableDictionary dictionaryWithDictionary:clean]; [stored setObject:account forKey:@"account"];
    NSData *data = [NSPropertyListSerialization dataWithPropertyList:stored format:NSPropertyListBinaryFormat_v1_0 options:0 error:NULL];
    NSString *path = [data length] <= LM_SESSION_LIMIT ? LMSessionPath(directory,YES) : nil;
    if (!path || ![data length] || !LMSessionBinarySafe(data)) { if (error) *error = LMSessionError(); return NO; }
    char *temporary = strdup([[directory stringByAppendingPathComponent:@".playback-session.XXXXXX"] fileSystemRepresentation]);
    int fd = temporary ? mkstemp(temporary) : -1; BOOL ok = fd >= 0;
    if (ok) ok = fchmod(fd,0600) == 0;
    NSUInteger offset = 0;
    while (ok && offset < [data length]) { ssize_t n = write(fd, (const char *)[data bytes]+offset,[data length]-offset); if (n < 0 && errno == EINTR) continue; if (n <= 0) ok = NO; else offset += (NSUInteger)n; }
    if (ok) ok = fsync(fd) == 0;
    if (fd >= 0 && close(fd)) ok = NO;
    if (ok && ![account isEqual:LMSessionAccount()]) ok = NO;
    if (ok) ok = rename(temporary,[path fileSystemRepresentation]) == 0;
    if (!ok && temporary) unlink(temporary);
    free(temporary);
    if (!ok && error) *error = LMSessionError(); return ok;
}
+ (NSDictionary *)loadFromDirectory:(NSString *)directory error:(NSError **)error {
    NSString *path = LMSessionPath(directory,NO); if (!path) { if (error) *error = LMSessionError(); return nil; }
    int fd = open([path fileSystemRepresentation],O_RDONLY|O_NOFOLLOW); if (fd < 0) { if (errno != ENOENT && error) *error = LMSessionError(); return nil; }
    struct stat info; BOOL ok = fstat(fd,&info) == 0 && S_ISREG(info.st_mode) && info.st_uid == geteuid() && info.st_nlink == 1 && info.st_size > 0 && info.st_size <= LM_SESSION_LIMIT;
    NSMutableData *data = ok ? [NSMutableData dataWithLength:(NSUInteger)info.st_size] : nil; NSUInteger offset = 0;
    while (ok && offset < [data length]) { ssize_t n = read(fd,(char *)[data mutableBytes]+offset,[data length]-offset); if (n < 0 && errno == EINTR) continue; if (n <= 0) ok = NO; else offset += (NSUInteger)n; }
    char extra; if (ok && read(fd,&extra,1) != 0) ok = NO; close(fd);
    id raw = ok && LMSessionBinarySafe(data) ? [NSPropertyListSerialization propertyListWithData:data options:NSPropertyListImmutable format:NULL error:NULL] : nil;
    NSDictionary *result = LMSessionValidate(raw,LMSessionAccount());
    if (!result && error) *error = LMSessionError(); return result;
}
+ (BOOL)deleteFromDirectory:(NSString *)directory error:(NSError **)error {
    NSString *path = LMSessionPath(directory,NO); if (!path) { if (error) *error = LMSessionError(); return NO; }
    BOOL ok = unlink([path fileSystemRepresentation]) == 0 || errno == ENOENT;
    if (!ok && error) *error = LMSessionError(); return ok;
}
@end
