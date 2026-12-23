#import "LMDiskCache.h"
#import <CommonCrypto/CommonDigest.h>
#include <sys/stat.h>
#include <fcntl.h>
#include <unistd.h>
#include <errno.h>
#include <utime.h>
#include <sys/time.h>
#include <stdlib.h>
#include <string.h>
#include <stdio.h>
static BOOL Key(NSString *s) {
    return [s isKindOfClass:[NSString class]] && (s.length==64 || (s.length==68 && [s hasSuffix:@".mp3"])) && [[s substringToIndex:64] rangeOfCharacterFromSet:[[NSCharacterSet characterSetWithCharactersInString:@"0123456789abcdef"] invertedSet]].location==NSNotFound;
}
static BOOL Regular(NSString *p,struct stat *s) { return !lstat(p.fileSystemRepresentation,s) && S_ISREG(s->st_mode) && s->st_uid==geteuid() && s->st_nlink==1 && !(s->st_mode&0077); }
@interface LMDiskCache ()
- (NSString *)path:(NSString *)key;
- (void)trim;
- (BOOL)makeRoom:(unsigned long long)extra;
- (BOOL)commit:(NSString *)temporary key:(NSString *)key generation:(NSUInteger)generation;
- (NSString *)directory;
- (void)removeTemporary:(NSString *)temporary;
- (void)registerTemporary:(NSString *)temporary;
- (BOOL)reserve:(NSUInteger)bytes temporary:(NSString *)temporary generation:(NSUInteger)generation;
- (void)removeEntry:(NSString *)key;
@end
@interface LMDiskCacheWriter ()
- (id)initWithCache:(LMDiskCache *)cache key:(NSString *)key;
@end
@implementation LMDiskCache
+ (LMDiskCache *)sharedCache {
    static LMDiskCache *cache;
    @synchronized(self) { if(!cache) {
        NSString *base=[NSSearchPathForDirectoriesInDomains(NSCachesDirectory,NSUserDomainMask,YES) objectAtIndex:0];
        cache=[[self alloc] initWithDirectory:[base stringByAppendingPathComponent:@"Media"] byteLimit:128ULL*1024*1024];
    } } return cache;
}
+ (NSString *)keyForKind:(NSString *)kind identifier:(NSString *)identifier accountToken:(NSString *)token {
    if(![kind isKindOfClass:[NSString class]] || ![identifier isKindOfClass:[NSString class]] || (token && ![token isKindOfClass:[NSString class]]))return nil;
    if(kind.length>64 || identifier.length>16384 || token.length>8192)return nil;
    NSMutableData *input=[NSMutableData data];
    for(NSString *part in [NSArray arrayWithObjects:kind,identifier,token?:@"",nil]) {
        NSData *bytes=[part dataUsingEncoding:NSUTF8StringEncoding]; if(!bytes)return nil;uint64_t size=[bytes length];
        unsigned char length[8];for(unsigned i=0;i<8;i++)length[i]=(unsigned char)(size>>(i*8));
        [input appendBytes:length length:8];[input appendData:bytes];
    }
    unsigned char digest[32];CC_SHA256(input.bytes,(CC_LONG)input.length,digest);NSMutableString *key=[NSMutableString string];
    for(unsigned i=0;i<32;i++)[key appendFormat:@"%02x",digest[i]];if([kind isEqual:@"audio"])[key appendString:@".mp3"];return key;
}
- (id)initWithDirectory:(NSString *)directory byteLimit:(unsigned long long)limit {
    if((self=[super init])) {
        if(![directory isKindOfClass:[NSString class]] || !directory.isAbsolutePath){[self release];return nil;}
        struct stat st;
        if(lstat(directory.fileSystemRepresentation,&st)) {
            if(![[NSFileManager defaultManager] createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:[NSDictionary dictionaryWithObject:@0700 forKey:NSFilePosixPermissions] error:NULL]){[self release];return nil;}
        }
        if(lstat(directory.fileSystemRepresentation,&st)||!S_ISDIR(st.st_mode)||st.st_uid!=geteuid()||(st.st_mode&0022)||(st.st_mode&0700)!=0700){[self release];return nil;}
        _directory=[directory copy];_pins=[NSMutableDictionary new];_hidden=[NSMutableSet new];_entries=[NSMutableDictionary new];_temporaries=[NSMutableDictionary new];_byteLimit=MIN(limit,256ULL*1024*1024);
        for(NSString *name in [[NSFileManager defaultManager] contentsOfDirectoryAtPath:_directory error:NULL])if([name hasPrefix:@".partial-"]){NSString *path=[_directory stringByAppendingPathComponent:name];struct stat old;if(Regular(path,&old))unlink(path.fileSystemRepresentation);}
        for(NSString *name in [[NSFileManager defaultManager] contentsOfDirectoryAtPath:_directory error:NULL]) {
            struct stat entry;NSString *path=[self path:name];
            if(path && Regular(path,&entry)) {
                unsigned long long size=(unsigned long long)entry.st_size;
                [_entries setObject:[NSMutableDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithUnsignedLongLong:size],@"size",[NSDate dateWithTimeIntervalSince1970:entry.st_mtime],@"time",nil] forKey:name];_totalBytes+=size;
            }
        }
        [self trim];
    }return self;
}
- (NSString *)directory { return _directory; }
- (NSString *)path:(NSString *)key {return Key(key)?[_directory stringByAppendingPathComponent:key]:nil;}
- (NSUInteger)generation {@synchronized(self){return _generation;}}
- (unsigned long long)byteLimit {@synchronized(self){return _byteLimit;}}
- (void)setByteLimit:(unsigned long long)value {@synchronized(self){_byteLimit=MIN(value,256ULL*1024*1024);[self trim];}}
- (NSArray *)entries {return [_entries allKeys];}
- (void)removeEntry:(NSString *)key {
    NSDictionary *entry=[_entries objectForKey:key];if(!entry)return;
    _totalBytes-=[[entry objectForKey:@"size"] unsignedLongLongValue];[_entries removeObjectForKey:key];[_hidden removeObject:key];
}
- (void)removeTemporary:(NSString *)temporary {
    if(!temporary)return;
    _totalBytes-=[[_temporaries objectForKey:temporary] unsignedLongLongValue];[_temporaries removeObjectForKey:temporary];
}
- (void)registerTemporary:(NSString *)temporary {[_temporaries setObject:@0 forKey:temporary];}
- (BOOL)reserve:(NSUInteger)bytes temporary:(NSString *)temporary generation:(NSUInteger)generation {
    if(generation!=_generation || ![_temporaries objectForKey:temporary] || ![self makeRoom:bytes])return NO;
    unsigned long long size=[[_temporaries objectForKey:temporary] unsignedLongLongValue];
    [_temporaries setObject:[NSNumber numberWithUnsignedLongLong:size+bytes] forKey:temporary];_totalBytes+=bytes;return YES;
}
- (BOOL)makeRoom:(unsigned long long)extra {
    // Appends below capacity only consult counters. Sort metadata on eviction pressure.
    if(extra<=_byteLimit && _totalBytes<=_byteLimit-extra && _entries.count<=512)return YES;
    NSArray *keys=[[_entries allKeys] sortedArrayUsingComparator:^NSComparisonResult(NSString *a,NSString *b){
        return [[[_entries objectForKey:a] objectForKey:@"time"] compare:[[_entries objectForKey:b] objectForKey:@"time"]];
    }];
    for(NSString *key in keys) {
        if(extra<=_byteLimit && _totalBytes<=_byteLimit-extra && _entries.count<=512)break;
        if([_pins objectForKey:key])continue;
        NSString *path=[self path:key];
        if(!unlink(path.fileSystemRepresentation) || errno==ENOENT)[self removeEntry:key];
    }
    return extra<=_byteLimit && _totalBytes<=_byteLimit-extra && _entries.count<=512;
}
- (void)trim { [self makeRoom:0]; }
- (NSURL *)fileURLForKey:(NSString *)key {@synchronized(self){
    NSString *path=[self path:key];struct stat st;if(!_byteLimit || !path || [_hidden containsObject:key] || !Regular(path,&st) || st.st_size<=0)return nil;
    utimes(path.fileSystemRepresentation,NULL);[[_entries objectForKey:key] setObject:[NSDate date] forKey:@"time"];return [NSURL fileURLWithPath:path];
}}
- (NSData *)dataForKey:(NSString *)key maxBytes:(NSUInteger)maximum {@synchronized(self){
    NSURL *url=[self fileURLForKey:key];if(!url)return nil;
    int fd=open(url.path.fileSystemRepresentation,O_RDONLY|O_NOFOLLOW|O_NONBLOCK);if(fd<0)return nil;
    struct stat st;BOOL ok=!fstat(fd,&st)&&S_ISREG(st.st_mode)&&st.st_uid==geteuid()&&st.st_nlink==1&&!(st.st_mode&0077)&&st.st_size>=0&&(unsigned long long)st.st_size<=maximum;
    NSMutableData *data=ok?[NSMutableData dataWithLength:(NSUInteger)st.st_size]:nil;NSUInteger offset=0;
    while(ok&&offset<data.length){ssize_t n=read(fd,(char *)data.mutableBytes+offset,data.length-offset);if(n<0&&errno==EINTR)continue;if(n<=0)ok=NO;else offset+=(NSUInteger)n;}
    close(fd);return ok?data:nil;
}}
- (LMDiskCacheWriter *)writerForKey:(NSString *)key {@synchronized(self){if(!Key(key)||!_byteLimit || _temporaries.count>=4)return nil;return [[[LMDiskCacheWriter alloc] initWithCache:self key:key] autorelease];}}
- (BOOL)storeData:(NSData *)data forKey:(NSString *)key generation:(NSUInteger)generation {
    @synchronized(self){if(generation!=_generation || ![data isKindOfClass:[NSData class]])return NO;
        LMDiskCacheWriter *writer=[self writerForKey:key];return writer && [writer appendData:data] && [writer finish];}
}
- (BOOL)commit:(NSString *)temporary key:(NSString *)key generation:(NSUInteger)generation {@synchronized(self){
    struct stat st;if(generation!=_generation || !_byteLimit || !Regular(temporary,&st) || st.st_size<=0 || (unsigned long long)st.st_size>_byteLimit || [_pins objectForKey:key] || [_hidden containsObject:key])return NO;
    NSString *destination=[self path:key];struct stat old;if(!lstat(destination.fileSystemRepresentation,&old)&&!Regular(destination,&old))return NO;
    if(rename(temporary.fileSystemRepresentation,destination.fileSystemRepresentation))return NO;
    [self removeEntry:key];[self removeTemporary:temporary];
    unsigned long long size=(unsigned long long)st.st_size;
    [_entries setObject:[NSMutableDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithUnsignedLongLong:size],@"size",[NSDate date],@"time",nil] forKey:key];_totalBytes+=size;
    [self trim];return [_entries objectForKey:key]!=nil;
}}
- (void)clear {@synchronized(self){
    ++_generation;
    for(NSString *key in [[NSFileManager defaultManager] contentsOfDirectoryAtPath:_directory error:NULL]) {
        if(!Key(key))continue;
        if([_pins objectForKey:key])[_hidden addObject:key];
        else if(!unlink([self path:key].fileSystemRepresentation)||errno==ENOENT)[self removeEntry:key];
    }
    // Unlinked writers retain physical bytes until their descriptors close.
    // Keep their reservations and writer slots until finish/cancel releases them.
    for(NSString *temporary in [_temporaries allKeys])unlink(temporary.fileSystemRepresentation);
}}
- (void)pinKey:(NSString *)key {@synchronized(self){if([self fileURLForKey:key])[_pins setObject:[NSNumber numberWithUnsignedInteger:[[_pins objectForKey:key] unsignedIntegerValue]+1] forKey:key];}}
- (void)unpinKey:(NSString *)key {@synchronized(self){if(!Key(key))return;NSUInteger count=[[_pins objectForKey:key] unsignedIntegerValue];if(count>1)[_pins setObject:[NSNumber numberWithUnsignedInteger:count-1] forKey:key];else{[_pins removeObjectForKey:key];if([_hidden containsObject:key]){if(!unlink([self path:key].fileSystemRepresentation)||errno==ENOENT)[self removeEntry:key];}[self trim];}}}
- (void)dealloc {[_directory release];[_pins release];[_hidden release];[_entries release];[_temporaries release];[super dealloc];}
@end
@implementation LMDiskCacheWriter
- (id)initWithCache:(LMDiskCache *)cache key:(NSString *)key {
    if((self=[super init])){_fd=-1;_cache=[cache retain];_key=[key copy];_generation=cache.generation;
        NSString *pattern=[[cache directory] stringByAppendingPathComponent:@".partial-XXXXXX"];char *path=strdup(pattern.fileSystemRepresentation);if(!path){[self release];return nil;}_fd=mkstemp(path);
        if(_fd>=0 && fchmod(_fd,0600)){close(_fd);unlink(path);_fd=-1;}
        if(_fd>=0){_temporary=[[NSString stringWithUTF8String:path] copy];[cache registerTemporary:_temporary];}free(path);
        if(_fd<0){[self release];return nil;}}
    return self;
}
- (BOOL)appendData:(NSData *)data {@synchronized(self){
    if(_fd<0 || ![data isKindOfClass:[NSData class]] || _cache.generation!=_generation || (unsigned long long)data.length>_cache.byteLimit || _bytes>_cache.byteLimit-(unsigned long long)data.length){[self cancel];return NO;}
    @synchronized(_cache){if(![_cache reserve:data.length temporary:_temporary generation:_generation]){[self cancel];return NO;}
    NSUInteger at=0;while(at<data.length){ssize_t n=write(_fd,(const char *)data.bytes+at,data.length-at);if(n<0&&errno==EINTR)continue;if(n<=0){[self cancel];return NO;}at+=(NSUInteger)n;}_bytes+=data.length;return YES;}
}}
- (BOOL)finish {@synchronized(self){@synchronized(_cache){if(_fd<0)return NO;BOOL ok=fsync(_fd)==0;if(close(_fd))ok=NO;_fd=-1;if(ok)ok=[_cache commit:_temporary key:_key generation:_generation];if(!ok)unlink(_temporary.fileSystemRepresentation);[_cache removeTemporary:_temporary];[_temporary release];_temporary=nil;return ok;}}}
- (void)cancel {@synchronized(self){@synchronized(_cache){if(_fd>=0)close(_fd);_fd=-1;if(_temporary)unlink(_temporary.fileSystemRepresentation);[_cache removeTemporary:_temporary];[_temporary release];_temporary=nil;}}}
- (void)dealloc {[self cancel];[_cache release];[_key release];[super dealloc];}
@end
