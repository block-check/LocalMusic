#import <Foundation/Foundation.h>
#import "LMPlaybackSession.h"
#import "LMPlaybackQueue.h"
#import "LMCredentials.h"
#include <sys/stat.h>
#include <unistd.h>
#include <math.h>
static NSString *token = @"fixture-account-A";
static int checks, failures;
#define CHECK(x,message) do { ++checks; if (!(x)) { ++failures; fprintf(stderr,"FAIL: %s\n",message); } } while(0)
@implementation LMCredentials
+ (NSString *)token { return token; }
+ (BOOL)setToken:(NSString *)value error:(NSError **)error { (void)error; token=value; return YES; }
+ (void)deleteToken { token=nil; }
@end
static NSArray *Tracks(NSUInteger count) {
    NSMutableArray *tracks = [NSMutableArray array];
    for (NSUInteger i=0; i<count; i++) [tracks addObject:[NSDictionary dictionaryWithObjectsAndKeys:[NSString stringWithFormat:@"%lu",(unsigned long)(i+1)],@"id",@"Title / Юникод",@"title",@"avatars.yandex.net/cover/%%",@"coverUri",[NSArray arrayWithObject:[NSDictionary dictionaryWithObjectsAndKeys:@1,@"id",@"Artist",@"name",@"OAuth unsafe",@"Authorization",nil]],@"artists",[NSArray arrayWithObject:[NSDictionary dictionaryWithObjectsAndKeys:@2,@"id",@"Album",@"title",nil]],@"albums",@"OAuth unsafe",@"Authorization",@"https://cdn.test/signed?token=unsafe",@"streamURL",nil]];
    return tracks;
}
static void Write(NSString *path,id value) { [[NSPropertyListSerialization dataWithPropertyList:value format:NSPropertyListBinaryFormat_v1_0 options:0 error:NULL] writeToFile:path atomically:YES]; }
static void AppendedWaveSession(NSString *directory) {
    NSMutableArray *history=[NSMutableArray arrayWithArray:Tracks(5)];
    LMPlaybackQueue *queue=[[[LMPlaybackQueue alloc] initWithTracks:history startIndex:2] autorelease];queue.shuffled=YES;queue.repeatMode=LMRepeatAll;
    for(NSUInteger count=10;count<=15;count+=5){NSArray *fresh=[LMPlaybackQueue tracksFromBatch:Tracks(count) excludingTracks:history];CHECK(fresh.count==5 && [queue appendTracks:fresh],"Wave append builds three retained five-track batches");[history addObjectsFromArray:fresh];}
    [queue nextIndexAutomatically:NO];NSDictionary *state=queue.sessionState;
    CHECK([LMPlaybackSession saveTracks:history queue:queue time:9 origin:@"My Wave" wave:YES directory:directory error:NULL],"complete appended Wave session saves through production persistence");
    NSDictionary *loaded=[LMPlaybackSession loadFromDirectory:directory error:NULL];
    CHECK([[loaded objectForKey:@"tracks"] count]==15 && [[loaded objectForKey:@"queue"] isEqual:state] && [[loaded objectForKey:@"wave"] boolValue],"fifteen-track Wave metadata, permutation, cursor, repeat and origin roundtrip");
    LMPlaybackQueue *restored=[[[LMPlaybackQueue alloc] initWithTracks:[loaded objectForKey:@"tracks"] sessionState:[loaded objectForKey:@"queue"]] autorelease];
    for(int i=0;i<15;i++)CHECK([queue previousIndex]==[restored previousIndex],"restored previous traverses complete appended shuffle history identically");
}
static void DurationSession(NSString *directory) {
    NSArray *values=@[@215678,@604800000,@1000,@0,@(-1),@604800001,@215.5,@215000.0,
        [NSNumber numberWithBool:YES],[NSNumber numberWithDouble:NAN],[NSNumber numberWithDouble:INFINITY],@"215000",[NSNull null]];
    NSMutableArray *tracks=[NSMutableArray arrayWithArray:Tracks(values.count)];
    for(NSUInteger i=0;i<values.count;i++) {
        NSMutableDictionary *track=[NSMutableDictionary dictionaryWithDictionary:[tracks objectAtIndex:i]];
        [track setObject:[values objectAtIndex:i] forKey:@"durationMs"];[tracks replaceObjectAtIndex:i withObject:track];
    }
    LMPlaybackQueue *queue=[[[LMPlaybackQueue alloc] initWithTracks:tracks startIndex:0] autorelease];
    CHECK([LMPlaybackSession saveTracks:tracks queue:queue time:42 origin:@"Tracks" wave:NO directory:directory error:NULL],"optional duration metadata does not invalidate queue persistence");
    NSDictionary *loaded=[LMPlaybackSession loadFromDirectory:directory error:NULL];NSArray *restored=[loaded objectForKey:@"tracks"];
    CHECK(restored.count==values.count,"all tracks survive malformed optional duration metadata");
    for(NSUInteger i=0;i<values.count;i++) {
        id duration=[[restored objectAtIndex:i] objectForKey:@"durationMs"];
        CHECK(i<3 ? [duration isEqual:[values objectAtIndex:i]] : !duration,"positive bounded integer duration roundtrips; malformed duration is dropped");
    }
}
static void TrackRadioSession(NSString *directory) {
    NSString *path=[directory stringByAppendingPathComponent:@"playback-session.plist"];
    NSArray *tracks=Tracks(5);
    LMPlaybackQueue *queue=[[[LMPlaybackQueue alloc] initWithTracks:tracks startIndex:2] autorelease];
    CHECK([LMPlaybackSession saveTracks:tracks queue:queue time:17 origin:@"My Wave" wave:YES waveSeedTrackID:@"97332925" directory:directory error:NULL],"track-seeded radio saves the fixed station identity");
    NSDictionary *loaded=[LMPlaybackSession loadFromDirectory:directory error:NULL];
    CHECK([[loaded objectForKey:@"waveSeedTrackID"] isEqual:@"97332925"] && [[loaded objectForKey:@"wave"] boolValue],"radio seed survives account-bound snapshot roundtrip");
    [queue nextIndexAutomatically:NO];
    CHECK([LMPlaybackSession saveTracks:tracks queue:queue time:29 origin:@"My Wave" wave:YES waveSeedTrackID:@"97332925" directory:directory error:NULL],"radio save after next track retains original seed");
    loaded=[LMPlaybackSession loadFromDirectory:directory error:NULL];
    CHECK([[loaded objectForKey:@"waveSeedTrackID"] isEqual:@"97332925"] && [[loaded objectForKey:@"queue"] isEqual:queue.sessionState],"queue cursor and immutable radio seed are independent");
    NSData *bytes=[NSData dataWithContentsOfFile:path];
    NSDictionary *raw=[NSPropertyListSerialization propertyListWithData:bytes options:0 format:NULL error:NULL];
    NSArray *invalid=@[@"",@"0",@"00123",@"-1",@"123:456",@"123&queue=9",@"9223372036854775808",@42,[NSNull null]];
    for(id seed in invalid) {
        CHECK(![LMPlaybackSession saveTracks:tracks queue:queue time:1 origin:@"My Wave" wave:YES waveSeedTrackID:seed directory:directory error:NULL],"noncanonical or malformed saved radio seed rejected");
        CHECK([LMPlaybackSession loadFromDirectory:directory error:NULL]!=nil,"invalid radio seed write preserves previous snapshot");
        NSMutableDictionary *bad=[NSMutableDictionary dictionaryWithDictionary:raw];[bad setObject:seed forKey:@"waveSeedTrackID"];Write(path,bad);
        CHECK(![LMPlaybackSession loadFromDirectory:directory error:NULL],"malformed persisted radio seed rejected on load");
        [bytes writeToFile:path atomically:YES];
    }
    CHECK(![LMPlaybackSession saveTracks:tracks queue:queue time:0 origin:@"Tracks" wave:NO waveSeedTrackID:@"123" directory:directory error:NULL],"non-Wave queue cannot save a radio seed");
    NSMutableDictionary *bad=[NSMutableDictionary dictionaryWithDictionary:raw];[bad setObject:[NSNumber numberWithBool:NO] forKey:@"wave"];Write(path,bad);
    CHECK(![LMPlaybackSession loadFromDirectory:directory error:NULL],"non-Wave persisted seed rejected rather than changing queue semantics");
    CHECK([LMPlaybackSession saveTracks:tracks queue:queue time:0 origin:@"My Wave" wave:YES directory:directory error:NULL],"legacy save selector remains compatible");
    loaded=[LMPlaybackSession loadFromDirectory:directory error:NULL];
    CHECK(loaded && ![loaded objectForKey:@"waveSeedTrackID"] && [[loaded objectForKey:@"wave"] boolValue],"legacy snapshot without seed remains user My Wave");
}
int main(void) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new]; char pattern[]="/tmp/localmusic-session-XXXXXX";char *folder=mkdtemp(pattern);CHECK(folder!=NULL,"temporary test directory created");
    NSString *directory=[NSString stringWithUTF8String:folder],*path=[directory stringByAppendingPathComponent:@"playback-session.plist"];
    NSMutableArray *hinted=[NSMutableArray arrayWithArray:Tracks(8)];
    NSMutableDictionary *first=[NSMutableDictionary dictionaryWithDictionary:[hinted objectAtIndex:0]];
    [first setObject:[NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithBool:NO],@"hasAvailableSyncLyrics",[NSNumber numberWithBool:YES],@"hasAvailableTextLyrics",@"PRIVATE-HINT",@"unknown",nil] forKey:@"lyricsInfo"];[hinted replaceObjectAtIndex:0 withObject:first];
    NSMutableDictionary *second=[NSMutableDictionary dictionaryWithDictionary:[hinted objectAtIndex:1]];
    [second setObject:[NSNull null] forKey:@"lyricsInfo"];[hinted replaceObjectAtIndex:1 withObject:second];
    NSMutableDictionary *third=[NSMutableDictionary dictionaryWithDictionary:[hinted objectAtIndex:2]];
    [third setObject:[NSDictionary dictionaryWithObjectsAndKeys:@"false",@"hasAvailableSyncLyrics",[NSNumber numberWithBool:YES],@"hasAvailableTextLyrics",nil] forKey:@"lyricsInfo"];[hinted replaceObjectAtIndex:2 withObject:third];
    NSArray *tracks=hinted;LMPlaybackQueue *queue=[[[LMPlaybackQueue alloc] initWithTracks:tracks startIndex:3] autorelease];queue.shuffled=YES;queue.repeatMode=LMRepeatAll;[queue nextIndexAutomatically:NO];[queue nextIndexAutomatically:NO];
    NSDictionary *before=[queue sessionState];NSError *error=nil;
    CHECK([LMPlaybackSession saveTracks:tracks queue:queue time:123.75 origin:@"Liked tracks" wave:YES directory:directory error:&error] && !error,"session saves valid queue and metadata atomically");
    struct stat info;CHECK(!stat([path fileSystemRepresentation],&info) && (info.st_mode&0777)==0600,"saved file owner-readable only");
    NSData *bytes=[NSData dataWithContentsOfFile:path];CHECK([bytes length]<=2*1024*1024 && !memcmp([bytes bytes],"bplist00",8),"bounded binary plist written");
    id raw=[NSPropertyListSerialization propertyListWithData:bytes options:NSPropertyListMutableContainersAndLeaves format:NULL error:NULL];
    CHECK([[raw objectForKey:@"account"] isKindOfClass:[NSData class]] && [[raw objectForKey:@"account"] length]==32,"account discriminator contains only 32 digest bytes");
    NSString *description=[raw description];CHECK([description rangeOfString:@"fixture-account-A"].location==NSNotFound && [description rangeOfString:@"OAuth unsafe"].location==NSNotFound && [description rangeOfString:@"signed?token"].location==NSNotFound,"token, auth fields and signed URLs absent from snapshot");
    NSDictionary *loaded=[LMPlaybackSession loadFromDirectory:directory error:NULL];CHECK(loaded && [[loaded objectForKey:@"tracks"] count]==8 && [[loaded objectForKey:@"time"] doubleValue]==123.75,"roundtrip preserves tracks and exact position");
    NSDictionary *restoredHints=[[[loaded objectForKey:@"tracks"] objectAtIndex:0] objectForKey:@"lyricsInfo"];
    CHECK(restoredHints.count==2 && [restoredHints objectForKey:@"hasAvailableSyncLyrics"]==[NSNumber numberWithBool:NO] && [restoredHints objectForKey:@"hasAvailableTextLyrics"]==[NSNumber numberWithBool:YES],"text-only boolean lyrics metadata survives binary plist roundtrip");
    CHECK(![[[loaded objectForKey:@"tracks"] objectAtIndex:1] objectForKey:@"lyricsInfo"],"malformed optional hints do not invalidate or contaminate track");
    NSDictionary *partial=[[[loaded objectForKey:@"tracks"] objectAtIndex:2] objectForKey:@"lyricsInfo"];
    CHECK(![partial objectForKey:@"hasAvailableSyncLyrics"] && [partial objectForKey:@"hasAvailableTextLyrics"]==[NSNumber numberWithBool:YES],"malformed flag ignored independently while valid boolean retained");
    CHECK([[raw description] rangeOfString:@"PRIVATE-HINT"].location==NSNotFound,"unknown lyrics metadata never persists");
    CHECK([[loaded objectForKey:@"origin"] isEqual:@"Liked tracks"] && [[loaded objectForKey:@"wave"] boolValue],"origin and wave mode preserved");
    CHECK([[loaded objectForKey:@"queue"] isEqual:before],"shuffle traversal, current index, position and repeat preserved exactly");
    LMPlaybackQueue *restored=[[[LMPlaybackQueue alloc] initWithTracks:[loaded objectForKey:@"tracks"] sessionState:[loaded objectForKey:@"queue"]] autorelease];
    for(int i=0;i<12;i++) CHECK([queue nextIndexAutomatically:NO]==[restored nextIndexAutomatically:NO],"restored shuffle next traversal matches original");
    CHECK([queue previousIndex]==[restored previousIndex],"restored previous traversal matches original");
    CHECK([queue nextIndexAutomatically:YES]==[restored nextIndexAutomatically:YES],"restored repeat all wraps identically");
    token=@"fixture-account-B";CHECK(![LMPlaybackSession loadFromDirectory:directory error:NULL],"different account cannot restore session");token=nil;CHECK(![LMPlaybackSession loadFromDirectory:directory error:NULL],"no account cannot restore session");
    CHECK(![LMPlaybackSession saveTracks:tracks queue:queue time:1 origin:@"x" wave:NO directory:directory error:NULL],"no account cannot save session");token=@"fixture-account-A";
    CHECK([LMPlaybackSession loadFromDirectory:directory error:NULL]!=nil,"original account can restore its snapshot");
    NSArray *badTimes=[NSArray arrayWithObjects:@(-1),[NSNumber numberWithDouble:NAN],[NSNumber numberWithDouble:INFINITY],@(604801),nil];
    for(NSNumber *time in badTimes) CHECK(![LMPlaybackSession saveTracks:tracks queue:queue time:[time doubleValue] origin:@"x" wave:NO directory:directory error:NULL],"negative, nonfinite or excessive playback time rejected");
    CHECK(![LMPlaybackSession saveTracks:Tracks(1001) queue:queue time:0 origin:@"x" wave:NO directory:directory error:NULL],"over 1000 tracks rejected");
    CHECK(![LMPlaybackSession saveTracks:[NSArray arrayWithObject:[NSDictionary dictionaryWithObject:@"../bad" forKey:@"id"]] queue:queue time:0 origin:@"x" wave:NO directory:directory error:NULL],"invalid track identifier rejected");
    CHECK(![LMPlaybackSession saveTracks:tracks queue:queue time:0 origin:@"https://cdn.test/token" wave:NO directory:directory error:NULL],"origin cannot persist a URL");
    CHECK([LMPlaybackSession loadFromDirectory:directory error:NULL]!=nil,"failed writes preserve previous complete session");
    for(NSString *key in [NSArray arrayWithObjects:@"version",@"tracks",@"queue",@"time",@"wave",@"origin",nil]) { NSMutableDictionary *bad=[NSMutableDictionary dictionaryWithDictionary:raw];[bad setObject:[key isEqual:@"origin"] ? (id)[NSArray array] : (id)@"bad-type" forKey:key];Write(path,bad);CHECK(![LMPlaybackSession loadFromDirectory:directory error:NULL],"corrupt field types rejected without crash"); }
    NSMutableDictionary *bad=[NSMutableDictionary dictionaryWithDictionary:raw], *state=[NSMutableDictionary dictionaryWithDictionary:[raw objectForKey:@"queue"]];
    NSMutableArray *order=[NSMutableArray arrayWithArray:[state objectForKey:@"order"]];[order replaceObjectAtIndex:1 withObject:[order objectAtIndex:0]];[state setObject:order forKey:@"order"];[bad setObject:state forKey:@"queue"];Write(path,bad);CHECK(![LMPlaybackSession loadFromDirectory:directory error:NULL],"duplicate permutation indices rejected");
    state=[NSMutableDictionary dictionaryWithDictionary:[raw objectForKey:@"queue"]];[state setObject:@9999 forKey:@"index"];[bad setObject:state forKey:@"queue"];Write(path,bad);CHECK(![LMPlaybackSession loadFromDirectory:directory error:NULL],"out of range index rejected");
    [[bytes subdataWithRange:NSMakeRange(0,8)] writeToFile:path atomically:YES];CHECK(![LMPlaybackSession loadFromDirectory:directory error:NULL],"truncated binary plist rejected");
    [[NSMutableData dataWithLength:2*1024*1024+1] writeToFile:path atomically:YES];CHECK(![LMPlaybackSession loadFromDirectory:directory error:NULL],"oversized stored file rejected before parsing");
    id nested=@"leaf";for(int depth=0;depth<16;depth++) nested=[NSArray arrayWithObject:nested];
    bad=[NSMutableDictionary dictionaryWithDictionary:raw];[bad setObject:nested forKey:@"unknown"];Write(path,bad);CHECK(![LMPlaybackSession loadFromDirectory:directory error:NULL],"excessive binary plist depth rejected before Foundation parse");
    NSMutableData *broken=[NSMutableData dataWithData:bytes];((unsigned char *)[broken mutableBytes])[[broken length]-26]=255;[broken writeToFile:path atomically:YES];CHECK(![LMPlaybackSession loadFromDirectory:directory error:NULL],"malformed binary plist offset width rejected");
    state=[NSMutableDictionary dictionaryWithDictionary:[raw objectForKey:@"queue"]];[state setObject:[NSNumber numberWithBool:NO] forKey:@"shuffle"];[bad setObject:state forKey:@"queue"];[bad removeObjectForKey:@"unknown"];Write(path,bad);CHECK(![LMPlaybackSession loadFromDirectory:directory error:NULL],"nonidentity traversal rejected with shuffle disabled");
    unlink([path fileSystemRepresentation]);NSString *target=[directory stringByAppendingPathComponent:@"target"];[bytes writeToFile:target atomically:YES];symlink([target fileSystemRepresentation],[path fileSystemRepresentation]);CHECK(![LMPlaybackSession loadFromDirectory:directory error:NULL],"file symlink rejected via O_NOFOLLOW");
    CHECK([LMPlaybackSession deleteFromDirectory:directory error:NULL] && [[NSFileManager defaultManager] fileExistsAtPath:target],"delete removes only symlink entry without following target");
    CHECK([LMPlaybackSession deleteFromDirectory:directory error:NULL],"delete absent snapshot is idempotent");
    NSString *linkdir=[directory stringByAppendingPathComponent:@"linkdir"];symlink([directory fileSystemRepresentation],[linkdir fileSystemRepresentation]);CHECK(![LMPlaybackSession saveTracks:tracks queue:queue time:0 origin:@"x" wave:NO directory:linkdir error:NULL],"symlink destination directory rejected");
    CHECK(![LMPlaybackSession loadFromDirectory:@"relative" error:NULL],"relative directory rejected");
    DurationSession(directory);TrackRadioSession(directory);AppendedWaveSession(directory);
    [[NSFileManager defaultManager] removeItemAtPath:directory error:NULL];printf("Playback session contracts: %d checks, %d failures\n",checks,failures);[pool drain];return failures?1:0;
}
