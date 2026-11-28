#import "ReadOnlyChecks.h"
#import "LiveSupport.h"
#import "LMAPIClient.h"
#import "LMCatalogClient.h"
#import "LMContentClient.h"
#import "LMHTTPTransport.h"
#include <math.h>
#include <string.h>

static NSError *ReadError(NSInteger code) { return [NSError errorWithDomain:@"LocalMusic.LiveReadOnly" code:code userInfo:nil]; }
static NSString *Identifier(id value) {
    if([value isKindOfClass:[NSNumber class]] && (value==[NSNumber numberWithBool:YES] || value==[NSNumber numberWithBool:NO]))return nil;
    NSString *text=[value isKindOfClass:[NSString class]]?value:[value isKindOfClass:[NSNumber class]]?[value stringValue]:nil;
    if(!text.length || text.length>19)return nil;
    unsigned long long n=0;
    for(NSUInteger i=0;i<text.length;i++){unichar c=[text characterAtIndex:i];if(c<'0'||c>'9'||n>(0x7fffffffffffffffULL-(c-'0'))/10)return nil;n=n*10+c-'0';}
    return n?[NSString stringWithFormat:@"%llu",n]:nil;
}
static id Field(id object,NSString *key) { return [object isKindOfClass:[NSDictionary class]]?[object objectForKey:key]:nil; }
static NSArray *Array(id object) { return [object isKindOfClass:[NSArray class]]?object:nil; }
static NSDictionary *Report(NSString *name,BOOL valid,NSUInteger count,NSError *error) {
    NSMutableDictionary *report=[NSMutableDictionary dictionaryWithObjectsAndKeys:name,@"case",valid?@"PASS":@"FAIL",@"status",[NSNumber numberWithUnsignedInteger:count],@"count",nil];
    if(!valid)[report setObject:LMLiveSafeError(error?:ReadError(1)) forKey:@"safeError"];
    return report;
}
static NSDictionary *Skip(NSString *name,NSString *reason) { return [NSDictionary dictionaryWithObjectsAndKeys:name,@"case",@"SKIP",@"status",reason,@"reason",nil]; }
static NSString *FirstID(NSArray *objects,NSString *key) {
    for(id object in Array(objects)){NSString *value=Identifier(Field(object,key));if(value)return value;}return nil;
}

/* The only media transfer is a bounded Range GET, with no authentication or
 * client marker. The actual production synchronous TLS parser runs on a worker.
 * At most 64KiB is counted, four prefix bytes are retained, and the stream is
 * intentionally stopped once the requested sample has arrived. */
@interface LMLiveRangeProbe : NSObject {
    NSURL *_url; NSLock *_lock;
    BOOL _finished,_cancelled,_intentionalStop,_transportOK,_audioType;
    NSInteger _status; NSUInteger _bytes,_prefixLength; unsigned char _prefix[4];
    NSError *_error;
}
- (id)initWithURL:(NSURL *)url;
- (void)run;
- (BOOL)finished;
- (void)cancel;
- (NSDictionary *)report;
@end
@implementation LMLiveRangeProbe
- (id)initWithURL:(NSURL *)url { if((self=[super init])){_url=[url retain];_lock=[[NSLock alloc] init];}return self; }
- (void)dealloc {[_url release];[_lock release];[_error release];[super dealloc];}
- (BOOL)finished {[_lock lock];BOOL result=_finished;[_lock unlock];return result;}
- (void)cancel {[_lock lock];_cancelled=YES;[_lock unlock];}
- (void)run {
    NSAutoreleasePool *pool=[NSAutoreleasePool new];
    @try {
        NSMutableURLRequest *request=[NSMutableURLRequest requestWithURL:_url cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:30];
        [request setValue:@"bytes=0-65535" forHTTPHeaderField:@"Range"];
        [request setValue:@"audio/mpeg,application/octet-stream" forHTTPHeaderField:@"Accept"];
        NSError *error=nil;
        BOOL valid=[LMAPIClient isAllowedMediaURL:_url] && ![request valueForHTTPHeaderField:@"Authorization"] && ![request valueForHTTPHeaderField:@"X-Yandex-Music-Client"];
        BOOL success=valid && [LMHTTPTransport streamRequest:request response:^BOOL(NSHTTPURLResponse *response){
            NSString *type=nil;
            for(id key in response.allHeaderFields)if([key isKindOfClass:[NSString class]] && [key caseInsensitiveCompare:@"Content-Type"]==NSOrderedSame){id raw=[response.allHeaderFields objectForKey:key];if([raw isKindOfClass:[NSString class]])type=[[[raw componentsSeparatedByString:@";"] objectAtIndex:0] lowercaseString];break;}
            type=[type stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
            BOOL audio=!type.length || [type hasPrefix:@"audio/"] || [type isEqual:@"application/octet-stream"];
            [_lock lock];_status=response.statusCode;_audioType=audio;[_lock unlock];
            return audio && (response.statusCode==200 || response.statusCode==206);
        } data:^BOOL(NSData *chunk){
            [_lock lock];NSUInteger take=MIN(chunk.length,65536-_bytes);
            NSUInteger prefixTake=MIN(take,4-_prefixLength);
            if(prefixTake){memcpy(_prefix+_prefixLength,chunk.bytes,prefixTake);_prefixLength+=prefixTake;}
            _bytes+=take;BOOL more=_bytes<65536 && !_cancelled;
            if(_bytes==65536)_intentionalStop=YES;[_lock unlock];return more;
        } cancelled:^BOOL{[_lock lock];BOOL cancelled=_cancelled;[_lock unlock];return cancelled;} error:&error];
        [_lock lock];_transportOK=success;_error=[(error?:(!valid?ReadError(2):nil)) retain];[_lock unlock];
    } @catch(NSException *exception){(void)exception;[_lock lock];_error=[ReadError(3) retain];[_lock unlock];}
    [_lock lock];_finished=YES;[_lock unlock];[pool drain];
}
- (NSDictionary *)report {
    [_lock lock];
    BOOL magic=(_prefixLength>=3 && _prefix[0]=='I' && _prefix[1]=='D' && _prefix[2]=='3') || (_prefixLength>=2 && _prefix[0]==0xff && (_prefix[1]&0xe0)==0xe0);
    BOOL valid=_finished && !_cancelled && _audioType && (_status==200 || _status==206) && magic && _bytes>0 && (_transportOK || (_intentionalStop && _bytes==65536));
    NSMutableDictionary *report=[NSMutableDictionary dictionaryWithObjectsAndKeys:@"media-range-sample",@"case",valid?@"PASS":@"FAIL",@"status",[NSNumber numberWithUnsignedInteger:_bytes],@"byteLength",nil];
    if(!valid)[report setObject:LMLiveSafeError(_error?:ReadError(_cancelled?4:5)) forKey:@"safeError"];
    [_lock unlock];return report;
}
@end

NSArray *LMLiveReadOnlyChecks(NSDictionary *selectedTrack) {
    NSMutableArray *reports=[NSMutableArray array];LMAPIClient *api=[LMAPIClient sharedClient];LMCatalogClient *catalog=[LMCatalogClient sharedClient];NSError *error=nil;
    id account=LMLiveAwait(^(LMAPICompletion done){[api accountStatusWithCompletion:done];},&error);
    NSString *uid=Identifier(Field(Field(account,@"account"),@"uid"));
    [reports addObject:Report(@"account-status",uid.length>0 && !error,uid?1:0,error)];
    NSArray *albums=nil,*playlists=nil;
    if(uid) {
        error=nil;id likes=LMLiveAwait(^(LMAPICompletion done){[api likedTracksForUserID:uid completion:done];},&error);
        NSArray *refs=Array(Field(Field(likes,@"library"),@"tracks"));
        [reports addObject:Report(@"liked-tracks",refs!=nil && !error,refs.count,error)];
        NSMutableArray *ids=[NSMutableArray array];for(id ref in refs){NSString *identifier=Identifier(Field(ref,@"id"));if(identifier)[ids addObject:identifier];if(ids.count==20)break;}
        if(ids.count){error=nil;id hydrated=LMLiveAwait(^(LMAPICompletion done){[api tracksForIDs:ids completion:done];},&error);[reports addObject:Report(@"liked-track-content",Array(hydrated)!=nil && !error,[Array(hydrated) count],error)];}
        else if(refs.count)[reports addObject:Report(@"liked-track-content",NO,0,ReadError(6))];
        else [reports addObject:Skip(@"liked-track-content",refs?@"empty-collection":@"collection-unavailable")];
        error=nil;id albumResult=LMLiveAwait(^(LMAPICompletion done){[api likedAlbumsForUserID:uid completion:done];},&error);albums=Array(albumResult);
        [reports addObject:Report(@"liked-albums",albums!=nil && !error,albums.count,error)];
        error=nil;id list=LMLiveAwait(^(LMAPICompletion done){[catalog playlistsForUserID:uid completion:done];},&error);playlists=Array(list);
        [reports addObject:Report(@"playlists",playlists!=nil && !error,playlists.count,error)];
    } else for(NSString *name in [NSArray arrayWithObjects:@"liked-tracks",@"liked-track-content",@"liked-albums",@"playlists",nil])[reports addObject:Skip(name,@"account-unavailable")];
    NSString *albumID=FirstID(albums,@"id")?:FirstID(Array(Field(selectedTrack,@"albums")),@"id");
    if(albumID){error=nil;id tracks=LMLiveAwait(^(LMAPICompletion done){[catalog albumTracksForID:albumID completion:done];},&error);[reports addObject:Report(@"album-content",Array(tracks)!=nil && !error,[Array(tracks) count],error)];}
    else [reports addObject:Skip(@"album-content",@"no-discovered-album")];
    NSString *artistID=FirstID(Array(Field(selectedTrack,@"artists")),@"id");
    if(artistID){error=nil;id tracks=LMLiveAwait(^(LMAPICompletion done){[catalog artistTracksForID:artistID completion:done];},&error);[reports addObject:Report(@"artist-content",Array(tracks)!=nil && !error,[Array(tracks) count],error)];}
    else [reports addObject:Skip(@"artist-content",@"no-discovered-artist")];
    NSDictionary *playlist=nil;for(id candidate in playlists)if(Identifier(Field(candidate,@"kind"))){playlist=candidate;break;}
    NSString *kind=Identifier(Field(playlist,@"kind")),*owner=Identifier(Field(playlist,@"uid"))?:Identifier(Field(Field(playlist,@"owner"),@"uid"))?:uid;
    if(kind && owner){error=nil;id tracks=LMLiveAwait(^(LMAPICompletion done){[catalog playlistTracksForUserID:owner kind:kind completion:done];},&error);[reports addObject:Report(@"playlist-content",Array(tracks)!=nil && !error,[Array(tracks) count],error)];}
    else [reports addObject:Skip(@"playlist-content",@"empty-or-unavailable-collection")];
    NSString *cover=Field(selectedTrack,@"coverUri");if(![cover isKindOfClass:[NSString class]])cover=nil;if(!cover)for(id album in Array(Field(selectedTrack,@"albums"))){id value=Field(album,@"coverUri");if([value isKindOfClass:[NSString class]]){cover=value;break;}}
    if(cover.length){error=nil;id data=LMLiveAwait(^(LMAPICompletion done){[[LMContentClient sharedClient] coverForURI:cover completion:done];},&error);BOOL valid=[data isKindOfClass:[NSData class]] && [data length]>0 && !error;NSMutableDictionary *report=[NSMutableDictionary dictionaryWithDictionary:Report(@"cover-download",valid,valid?1:0,error)];if([data isKindOfClass:[NSData class]])[report setObject:[NSNumber numberWithUnsignedInteger:[data length]] forKey:@"byteLength"];[reports addObject:report];}
    else [reports addObject:Skip(@"cover-download",@"no-discovered-cover")];
    NSString *trackID=Identifier(Field(selectedTrack,@"id"));
    if(trackID){error=nil;id url=LMLiveAwait(^(LMAPICompletion done){[api streamURLForTrackID:trackID completion:done];},&error);BOOL valid=[url isKindOfClass:[NSURL class]] && [LMAPIClient isAllowedMediaURL:url] && !error;[reports addObject:Report(@"stream-resolution",valid,valid?1:0,error)];
        if(valid){LMLiveRangeProbe *probe=[[[LMLiveRangeProbe alloc] initWithURL:url] autorelease];[NSThread detachNewThreadSelector:@selector(run) toTarget:probe withObject:nil];NSDate *limit=[NSDate dateWithTimeIntervalSinceNow:45];while(!probe.finished && [limit timeIntervalSinceNow]>0){LMLivePumpOnce();[[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];}if(!probe.finished)[probe cancel];[reports addObject:[probe report]];}
        else [reports addObject:Skip(@"media-range-sample",@"stream-unavailable")];
    } else {[reports addObject:Skip(@"stream-resolution",@"no-selected-track")];[reports addObject:Skip(@"media-range-sample",@"no-selected-track")];}
    return [[reports copy] autorelease];
}
