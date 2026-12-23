#import "LMDiskCache.h"
#include <unistd.h>
#include <sys/stat.h>
#include <utime.h>
static unsigned checks,failures;
#define CHECK(x) do{checks++;if(!(x)){failures++;fprintf(stderr,"FAIL %d\n",__LINE__);}}while(0)
static NSString *K(NSString *s){return [LMDiskCache keyForKind:@"audio" identifier:s accountToken:@"synthetic-private-token"];}
int main(void){NSAutoreleasePool *pool=[NSAutoreleasePool new];char pattern[]="/tmp/localmusic-disk-XXXXXX";char *dir=mkdtemp(pattern);CHECK(dir!=NULL);NSString *path=[NSString stringWithUTF8String:dir];
LMDiskCache *cache=[[LMDiskCache alloc] initWithDirectory:path byteLimit:12];CHECK(cache!=nil);
NSString *a=K(@"a"),*b=K(@"b"),*c=K(@"c");NSData *six=[@"123456" dataUsingEncoding:NSUTF8StringEncoding];
CHECK(a.length==68 && [a hasSuffix:@".mp3"] && ![a isEqual:[LMDiskCache keyForKind:@"audio" identifier:@"a" accountToken:@"other"]]);
CHECK(![a isEqual:[LMDiskCache keyForKind:@"cover" identifier:@"a" accountToken:@"synthetic-private-token"]]);
CHECK([cache storeData:six forKey:a generation:cache.generation]);CHECK([[cache dataForKey:a maxBytes:6] isEqual:six]);CHECK(![cache dataForKey:a maxBytes:5]);
struct stat st;CHECK(!stat([[path stringByAppendingPathComponent:a] fileSystemRepresentation],&st) && (st.st_mode&0777)==0600);
CHECK([cache storeData:six forKey:b generation:cache.generation]);struct utimbuf old={1,1};utime([[path stringByAppendingPathComponent:b] fileSystemRepresentation],&old);[cache dataForKey:a maxBytes:6];
CHECK([cache storeData:six forKey:c generation:cache.generation]);CHECK([cache fileURLForKey:a] && ![cache fileURLForKey:b] && [cache fileURLForKey:c]);
[cache pinKey:a];NSURL *playing=[cache fileURLForKey:a];NSUInteger before=cache.generation;[cache clear];CHECK(cache.generation!=before);CHECK(![cache fileURLForKey:a] && [[NSFileManager defaultManager] fileExistsAtPath:playing.path]);
CHECK(![cache storeData:six forKey:b generation:before]);[cache unpinKey:a];CHECK(![[NSFileManager defaultManager] fileExistsAtPath:playing.path]);
LMDiskCacheWriter *writer=[[cache writerForKey:a] retain];CHECK([writer appendData:six]);[cache clear];CHECK(![writer finish]);[writer release];CHECK(![cache fileURLForKey:a]);
writer=[[cache writerForKey:a] retain];CHECK([writer appendData:six] && [writer appendData:six] && [writer finish]);[writer release];CHECK([cache dataForKey:a maxBytes:12].length==12);
[cache pinKey:a];cache.byteLimit=4;CHECK([[NSFileManager defaultManager] fileExistsAtPath:[path stringByAppendingPathComponent:a]]);CHECK(![cache storeData:six forKey:b generation:cache.generation]);[cache unpinKey:a];CHECK(![cache fileURLForKey:a]);
cache.byteLimit=12;LMDiskCacheWriter *one=[[cache writerForKey:a] retain],*two=[[cache writerForKey:b] retain];CHECK([one appendData:six]);CHECK(![two appendData:[NSMutableData dataWithLength:7]]);CHECK([one finish]);[one release];[two release];
CHECK(![cache writerForKey:@"../unsafe"] && ![cache fileURLForKey:@"../unsafe"]);CHECK(![cache storeData:[NSData data] forKey:c generation:cache.generation]);
[cache clear];NSString *foreign=[path stringByAppendingPathComponent:@"foreign"];[six writeToFile:foreign atomically:YES];symlink(foreign.fileSystemRepresentation,[[path stringByAppendingPathComponent:a] fileSystemRepresentation]);CHECK(![cache fileURLForKey:a]);CHECK(![cache storeData:six forKey:a generation:cache.generation]);CHECK([[NSData dataWithContentsOfFile:foreign] isEqual:six]);[cache clear];
CHECK([cache storeData:six forKey:b generation:cache.generation]);[cache release];cache=[[LMDiskCache alloc] initWithDirectory:path byteLimit:12];CHECK([[cache dataForKey:b maxBytes:6] isEqual:six]);cache.byteLimit=0;CHECK(![cache writerForKey:c] && ![cache fileURLForKey:b]);
cache.byteLimit=12;NSMutableArray *writers=[NSMutableArray array];for(int i=0;i<4;i++){LMDiskCacheWriter *w=[cache writerForKey:K([NSString stringWithFormat:@"pending%d",i])];CHECK(w!=nil);[writers addObject:w];}CHECK(![cache writerForKey:K(@"fifth")]);for(LMDiskCacheWriter *w in writers)[w cancel];
cache.byteLimit=1024;NSData *tiny=[@"x" dataUsingEncoding:NSUTF8StringEncoding];for(int i=0;i<513;i++)CHECK([cache storeData:tiny forKey:K([NSString stringWithFormat:@"entry%d",i]) generation:cache.generation]);NSUInteger count=0;for(NSString *name in [[NSFileManager defaultManager] contentsOfDirectoryAtPath:path error:NULL])if(name.length==68)count++;CHECK(count==512);
// Plain opaque metadata keys remain valid; audio keys retain a media extension.
[cache clear];NSString *cover=[LMDiskCache keyForKind:@"cover" identifier:@"cover" accountToken:nil];CHECK(cover.length==64);CHECK([cache storeData:six forKey:cover generation:cache.generation]);CHECK([[cache dataForKey:cover maxBytes:6] isEqual:six]);
CHECK(![cache writerForKey:[a stringByAppendingString:@".mp3"]]);
// Completed and in-flight bytes share the same capacity. Cancellation frees reservations.
[cache clear];cache.byteLimit=12;CHECK([cache storeData:six forKey:a generation:cache.generation]);
writer=[[cache writerForKey:b] retain];CHECK([writer appendData:six]);CHECK(![cache fileURLForKey:b]);
LMDiskCacheWriter *other=[[cache writerForKey:c] retain];CHECK([other appendData:six]);CHECK(![cache fileURLForKey:a]);
CHECK(![writer appendData:[@"x" dataUsingEncoding:NSUTF8StringEncoding]]);CHECK([other appendData:six]);CHECK([other finish]);[writer release];[other release];
CHECK([cache dataForKey:c maxBytes:12].length==12);
// Clear keeps stale open writer slots/bytes reserved until their descriptors close.
[cache clear];writer=[[cache writerForKey:a] retain];CHECK([writer appendData:six]);[cache clear];
other=[[cache writerForKey:b] retain];CHECK([other appendData:six]);CHECK(![other appendData:six]);CHECK(![writer finish]);[writer release];[other release];
CHECK([cache storeData:six forKey:a generation:cache.generation]);
// Exercise the streamed append path with 16 KiB chunks and existing entries.
[cache clear];cache.byteLimit=4*1024*1024;NSData *chunk=[NSMutableData dataWithLength:16384];
for(int i=0;i<32;i++)CHECK([cache storeData:six forKey:K([NSString stringWithFormat:@"warm%d",i]) generation:cache.generation]);
writer=[[cache writerForKey:a] retain];BOOL streamed=YES;for(int i=0;i<128;i++)if(![writer appendData:chunk])streamed=NO;
CHECK(streamed);CHECK([writer finish]);[writer release];CHECK([cache dataForKey:a maxBytes:2*1024*1024].length==2*1024*1024);
// Replacing an entry must release its previous accounted bytes.
CHECK([cache storeData:six forKey:a generation:cache.generation]);cache.byteLimit=12;CHECK([cache storeData:six forKey:b generation:cache.generation]);CHECK([cache fileURLForKey:a] && [cache fileURLForKey:b]);
[cache release];[[NSFileManager defaultManager] removeItemAtPath:path error:NULL];printf("Disk cache contracts: %u checks, %u failures\n",checks,failures);[pool drain];return failures?1:0;}
