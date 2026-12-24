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
#import "LMStreamProxy.h"
#include <sys/socket.h>
#include <netinet/in.h>
#include <arpa/inet.h>
#include <sys/time.h>
#include <unistd.h>
@interface LMLiveProxyProbe:NSObject { NSURL *_url;LMStreamProxy *_proxy;NSArray *_results;BOOL _done; }
- (id)initWithProxy:(LMStreamProxy *)proxy;
- (void)run;
- (BOOL)done;
- (NSArray *)results;
@end
@implementation LMLiveProxyProbe
- (id)initWithProxy:(LMStreamProxy *)proxy{if((self=[super init])){_proxy=[proxy retain];_url=[proxy.localURL retain];}return self;}
- (BOOL)done{@synchronized(self){return _done;}}
- (NSArray *)results{@synchronized(self){return [[_results retain]autorelease];}}
- (void)run{
 NSAutoreleasePool *pool=[NSAutoreleasePool new];NSMutableArray *reports=[NSMutableArray array];
 NSArray *cases=@[@[@"GET",@"bytes=0-1",@2],@[@"HEAD",@"bytes=0-1",@2],@[@"GET",@"bytes=0-65535",@65536],@[@"GET",@"bytes=-32",@32]];
 for(NSArray *test in cases){
  int fd=socket(AF_INET,SOCK_STREAM,0);NSMutableData *wire=[NSMutableData data];BOOL connected=NO;
  if(fd>=0){struct timeval timeout={20,0};setsockopt(fd,SOL_SOCKET,SO_RCVTIMEO,&timeout,sizeof(timeout));setsockopt(fd,SOL_SOCKET,SO_SNDTIMEO,&timeout,sizeof(timeout));struct sockaddr_in peer;memset(&peer,0,sizeof(peer));peer.sin_family=AF_INET;peer.sin_port=htons((unsigned short)[_url.port unsignedIntValue]);inet_pton(AF_INET,"127.0.0.1",&peer.sin_addr);connected=connect(fd,(struct sockaddr *)&peer,sizeof(peer))==0;}
  if(connected){NSString *request=[NSString stringWithFormat:@"%@ %@ HTTP/1.1\r\nHost: 127.0.0.1:%@\r\nRange: %@\r\nConnection: close\r\n\r\n",[test objectAtIndex:0],_url.path,_url.port,[test objectAtIndex:1]];NSData *bytes=[request dataUsingEncoding:NSASCIIStringEncoding];NSUInteger at=0;while(at<bytes.length){ssize_t n=send(fd,(const char *)bytes.bytes+at,bytes.length-at,MSG_NOSIGNAL);if(n<=0)break;at+=(NSUInteger)n;}unsigned char buffer[4096];while(wire.length<100000){ssize_t n=recv(fd,buffer,MIN(sizeof(buffer),100000-wire.length),0);if(n<=0)break;[wire appendBytes:buffer length:(NSUInteger)n];}}
  if(fd>=0)close(fd);
  NSRange end=[wire rangeOfData:[@"\r\n\r\n"dataUsingEncoding:NSASCIIStringEncoding]options:0 range:NSMakeRange(0,wire.length)];NSInteger status=0;NSUInteger body=0;NSString *length=nil,*range=nil;BOOL framing=NO;
  if(end.location!=NSNotFound&&end.location<16384){NSString *headers=[[[NSString alloc]initWithData:[wire subdataWithRange:NSMakeRange(0,end.location)]encoding:NSISOLatin1StringEncoding]autorelease];NSArray *lines=[headers componentsSeparatedByString:@"\r\n"];NSArray *parts=[[lines objectAtIndex:0]componentsSeparatedByString:@" "];if(parts.count>=2)status=[[parts objectAtIndex:1]integerValue];for(NSString *line in lines){NSRange colon=[line rangeOfString:@":"];if(colon.location==NSNotFound)continue;NSString *key=[[line substringToIndex:colon.location]lowercaseString],*value=[[line substringFromIndex:colon.location+1]stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];if([key isEqual:@"content-length"])length=value;if([key isEqual:@"content-range"])range=value;}body=wire.length-end.location-4;framing=length!=nil&&([[test objectAtIndex:0]isEqual:@"HEAD"]?body==0:body==[length longLongValue]);}
  unsigned long long first=0,last=0,total=0;char extra=0;BOOL contentRange=range && sscanf(range.UTF8String,"bytes %llu-%llu/%llu%c",&first,&last,&total,&extra)==3 && total>0 && last>=first && last<total && last-first+1==[[test objectAtIndex:2]unsignedIntegerValue] && ([[test objectAtIndex:1]isEqual:@"bytes=-32"]?last+1==total:first==0);
  BOOL valid=connected&&status==206&&framing&&contentRange&&([[test objectAtIndex:0]isEqual:@"HEAD"]?[length integerValue]==[[test objectAtIndex:2]integerValue]:body==[[test objectAtIndex:2]unsignedIntegerValue]);
  NSMutableDictionary *report=[NSMutableDictionary dictionaryWithDictionary:@{@"case":@"production-loopback-proxy",@"method":[test objectAtIndex:0],@"range":[test objectAtIndex:1],@"status":valid?@"PASS":@"FAIL",@"httpStatus":@(status),@"byteLength":@(body),@"framingConsistent":@(framing),@"contentRangeConsistent":@(contentRange)}];
  if(!valid){NSError *failure=_proxy.lastError;[report setObject:LMLiveSafeError(failure)forKey:@"safeError"];id cause=[failure.userInfo objectForKey:NSUnderlyingErrorKey];if([cause isKindOfClass:[NSError class]])[report setObject:LMLiveSafeError(cause)forKey:@"safeCause"];}
  [reports addObject:report];
 }
 @synchronized(self){_results=[reports copy];_done=YES;}[pool drain];
}
- (void)dealloc{[_url release];[_proxy release];[_results release];[super dealloc];}
@end
static NSArray *LiveProxyChecks(NSURL *remote){
 NSError *error=nil;LMStreamProxy *proxy=[[LMStreamProxy alloc]initWithURL:remote error:&error];if(!proxy)return @[@{@"case":@"production-loopback-proxy",@"status":@"FAIL",@"safeError":LMLiveSafeError(error)}];
 LMLiveProxyProbe *probe=[[[LMLiveProxyProbe alloc]initWithProxy:proxy]autorelease];[NSThread detachNewThreadSelector:@selector(run)toTarget:probe withObject:nil];NSDate *deadline=[NSDate dateWithTimeIntervalSinceNow:100];while(!probe.done&&deadline.timeIntervalSinceNow>0)LMLivePumpOnce();[proxy stop];NSArray *result=probe.done?[probe results]:@[@{@"case":@"production-loopback-proxy",@"status":@"FAIL",@"reason":@"timeout"}];[proxy release];return result;
}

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
        SEL mediaPolicy=NSSelectorFromString(@"allowMediaRedirectsForRequest:");
        if([LMHTTPTransport respondsToSelector:mediaPolicy])((void(*)(id,SEL,NSMutableURLRequest *))[LMHTTPTransport methodForSelector:mediaPolicy])([LMHTTPTransport class],mediaPolicy,request);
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
    if(trackID){
        error=nil;id station=LMLiveAwait(^(LMAPICompletion done){[catalog stationTracksForTrackID:trackID afterID:nil completion:done];},&error);
        NSArray *radio=Array(station);[reports addObject:Report(@"track-radio",radio.count>0 && !error,radio.count,error)];
        NSString *cursor=radio.count?Identifier(Field([radio lastObject],@"id")):nil;
        if(cursor){error=nil;id continuation=LMLiveAwait(^(LMAPICompletion done){[catalog stationTracksForTrackID:trackID afterID:cursor completion:done];},&error);NSArray *next=Array(continuation);[reports addObject:Report(@"track-radio-continuation",next.count>0 && !error,next.count,error)];}
        else [reports addObject:Skip(@"track-radio-continuation",@"station-unavailable")];
    }else [reports addObject:Skip(@"track-radio",@"no-selected-track")];
    if(trackID){error=nil;id url=LMLiveAwait(^(LMAPICompletion done){[api streamURLForTrackID:trackID completion:done];},&error);BOOL valid=[url isKindOfClass:[NSURL class]] && [LMAPIClient isAllowedMediaURL:url] && !error;[reports addObject:Report(@"stream-resolution",valid,valid?1:0,error)];
        if(valid){[reports addObjectsFromArray:LiveProxyChecks(url)];LMLiveRangeProbe *probe=[[[LMLiveRangeProbe alloc] initWithURL:url] autorelease];[NSThread detachNewThreadSelector:@selector(run) toTarget:probe withObject:nil];NSDate *limit=[NSDate dateWithTimeIntervalSinceNow:45];while(!probe.finished && [limit timeIntervalSinceNow]>0){LMLivePumpOnce();[[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];}if(!probe.finished)[probe cancel];[reports addObject:[probe report]];}
        else [reports addObject:Skip(@"media-range-sample",@"stream-unavailable")];
    } else {[reports addObject:Skip(@"stream-resolution",@"no-selected-track")];[reports addObject:Skip(@"media-range-sample",@"no-selected-track")];}
    return [[reports copy] autorelease];
}
