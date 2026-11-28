#import "LMSearchResults.h"
static NSString *Identifier(id value) {
    if([value isKindOfClass:[NSNumber class]] && (value==[NSNumber numberWithBool:YES] || value==[NSNumber numberWithBool:NO]))return nil;
    NSString *text=[value isKindOfClass:[NSString class]]?value:[value isKindOfClass:[NSNumber class]]?[value stringValue]:nil;
    if(!text.length || text.length>20)return nil;
    for(NSUInteger i=0;i<text.length;i++){unichar c=[text characterAtIndex:i];if(c<'0'||c>'9')return nil;}
    NSUInteger start=0;while(start+1<text.length && [text characterAtIndex:start]=='0')start++;
    NSString *number=[text substringFromIndex:start];return [number isEqual:@"0"]?nil:number;
}
static BOOL Text(id value) { return [value isKindOfClass:[NSString class]] && [value length]>0 && [value length]<=4096; }
static NSError *Invalid(void) { return [NSError errorWithDomain:@"LocalMusic.SearchResults" code:1 userInfo:[NSDictionary dictionaryWithObject:@"The search response has an unsupported result structure." forKey:NSLocalizedDescriptionKey]]; }
@implementation LMSearchResults
+ (NSDictionary *)normalizedResult:(id)result type:(NSString *)type error:(NSError **)error {
    if(error)*error=nil;
    NSArray *types=[NSArray arrayWithObjects:@"tracks",@"artists",@"albums",@"playlists",nil];
    if(![result isKindOfClass:[NSDictionary class]] || ![types containsObject:type]){if(error)*error=Invalid();return nil;}
    id bucket=[result objectForKey:type];
    if(!bucket || bucket==[NSNull null]) {
        BOOL known=Text([result objectForKey:@"text"]) || Text([result objectForKey:@"searchRequestId"]) || Text([result objectForKey:@"type"]);
        if(!known){if(error)*error=Invalid();return nil;}
        bucket=[NSDictionary dictionaryWithObject:[NSArray array] forKey:@"results"];
    }
    id rows=[bucket isKindOfClass:[NSDictionary class]]?[bucket objectForKey:@"results"]:nil;
    if(![rows isKindOfClass:[NSArray class]] || [rows count]>1000){if(error)*error=Invalid();return nil;}
    NSMutableArray *valid=[NSMutableArray array];NSMutableSet *seen=[NSMutableSet set];
    for(id row in rows) {
        if(![row isKindOfClass:[NSDictionary class]])continue;
        BOOL playlist=[type isEqual:@"playlists"];
        NSString *identifier=Identifier([row objectForKey:playlist?@"kind":@"id"]);
        if(!identifier || !Text([row objectForKey:[type isEqual:@"artists"]?@"name":@"title"]))continue;
        NSString *key=identifier,*uid=nil;
        if(playlist) {
            id owner=[row objectForKey:@"owner"];
            uid=Identifier([row objectForKey:@"uid"]);
            if(!uid && [owner isKindOfClass:[NSDictionary class]])uid=Identifier([owner objectForKey:@"uid"]);
            if(!uid)continue;key=[NSString stringWithFormat:@"%@:%@",uid,identifier];
        }
        if([seen containsObject:key])continue;[seen addObject:key];
        NSMutableDictionary *copy=[[row mutableCopy] autorelease];
        [copy setObject:identifier forKey:playlist?@"kind":@"id"];
        if(playlist)[copy setObject:uid forKey:@"uid"];
        /* Keep coverUri/artists/albums/duration and other API metadata. Existing
         * views type-check these optional fields before accessing them. */
        [valid addObject:[[copy copy] autorelease]];
    }
    NSMutableDictionary *normalizedBucket=[[bucket mutableCopy] autorelease];
    [normalizedBucket setObject:[[valid copy] autorelease] forKey:@"results"];
    NSMutableDictionary *normalized=[[result mutableCopy] autorelease];
    [normalized setObject:[[normalizedBucket copy] autorelease] forKey:type];
    return [[normalized copy] autorelease];
}
@end
