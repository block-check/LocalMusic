#ifndef _GNU_SOURCE
#define _GNU_SOURCE 1
#endif
#import "LMSearchJSON.h"
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <math.h>
#include <errno.h>
#include <limits.h>
#include <locale.h>
#ifdef __APPLE__
#include <xlocale.h>
#endif

typedef struct {
    const unsigned char *bytes;
    NSUInteger size, position, depth, tokens, containers, units;
    NSInteger failure;
    const char *detail;
    NSUInteger exceptionKind;
    locale_t locale;
} LMJSON;
static void FailReason(LMJSON *p, NSInteger code, const char *detail) {
    if (!p->failure) { p->failure=code; p->detail=detail; }
}
static void Fail(LMJSON *p, NSInteger code) {
    const char *reason=code==1?"input-limit":code==2?"invalid-syntax":code==3?"resource-limit":code==4?"invalid-unicode":code==5?"number-range":"foundation-exception";
    FailReason(p,code,reason);
}
static void Space(LMJSON *p) {
    while (p->position<p->size) {
        unsigned char c=p->bytes[p->position];
        if (c!=' ' && c!='\t' && c!='\r' && c!='\n') break;
        p->position++;
    }
}
static BOOL Token(LMJSON *p) { if (++p->tokens>32768) { FailReason(p,3,"token-limit");return NO; } return YES; }
static int Hex(unsigned char c) {
    if(c>='0'&&c<='9') return c-'0'; if(c>='a'&&c<='f') return c-'a'+10; if(c>='A'&&c<='F') return c-'A'+10;return -1;
}
static BOOL Hex4(LMJSON *p,uint32_t *value) {
    if(p->size-p->position<4) { Fail(p,2);return NO; }
    uint32_t n=0;for(unsigned i=0;i<4;i++){int h=Hex(p->bytes[p->position++]);if(h<0){Fail(p,2);return NO;}n=(n<<4)|(unsigned)h;}
    *value=n;return YES;
}
static BOOL Append(LMJSON *p,unichar **buffer,NSUInteger *length,NSUInteger *capacity,uint32_t scalar) {
    NSUInteger count=scalar>0xffff ? 2:1;
    if(*length+count>131072) { FailReason(p,3,"string-limit");return NO; }
    if(p->units+count>524288) { FailReason(p,3,"decoded-text-limit");return NO; }
    if(*length+count>*capacity) {
        NSUInteger next=*capacity ? *capacity*2:64;
        unichar *grown=realloc(*buffer,next*sizeof(unichar));
        if(!grown){FailReason(p,3,"allocation-failed");return NO;}*buffer=grown;*capacity=next;
    }
    if(count==2){scalar-=0x10000;(*buffer)[(*length)++]=(unichar)(0xd800+(scalar>>10));(*buffer)[(*length)++]=(unichar)(0xdc00+(scalar&1023));}
    else (*buffer)[(*length)++]=(unichar)scalar;
    p->units+=count;return YES;
}
/* All parse helpers return owned (+1) objects; their callers release them. */
static NSString *String(LMJSON *p) {
    if(p->position>=p->size || p->bytes[p->position++]!='"'){Fail(p,2);return nil;}
    unichar *buffer=NULL;NSUInteger length=0,capacity=0;BOOL closed=NO;
    @try {
        while(p->position<p->size && !p->failure) {
            uint32_t c=p->bytes[p->position++];
            if(c=='"'){closed=YES;break;}
            if(c<0x20){Fail(p,2);break;}
            if(c=='\\') {
                if(p->position>=p->size){Fail(p,2);break;}
                c=p->bytes[p->position++];
                switch(c){
                    case '"':case '\\':case '/':break;
                    case 'b':c=8;break;case 'f':c=12;break;case 'n':c=10;break;case 'r':c=13;break;case 't':c=9;break;
                    case 'u': {
                        if(!Hex4(p,&c)) break;
                        if(c>=0xd800 && c<=0xdbff) {
                            if(p->size-p->position<2 || p->bytes[p->position]!='\\' || p->bytes[p->position+1]!='u'){Fail(p,4);break;}
                            p->position+=2;uint32_t low=0;
                            if(!Hex4(p,&low))break;
                            if(low<0xdc00 || low>0xdfff){Fail(p,4);break;}
                            c=0x10000+((c-0xd800)<<10)+(low-0xdc00);
                        } else if(c>=0xdc00 && c<=0xdfff) Fail(p,4);
                        break;
                    }
                    default:Fail(p,2);break;
                }
            } else if(c>=0x80) {
                unsigned continuation=0;uint32_t minimum=0;
                if(c>=0xc2 && c<=0xdf){continuation=1;minimum=0x80;c&=31;}
                else if(c>=0xe0 && c<=0xef){continuation=2;minimum=0x800;c&=15;}
                else if(c>=0xf0 && c<=0xf4){continuation=3;minimum=0x10000;c&=7;}
                else {Fail(p,4);break;}
                if(p->size-p->position<continuation){Fail(p,4);break;}
                for(unsigned i=0;i<continuation;i++){unsigned next=p->bytes[p->position++];if((next&0xc0)!=0x80){Fail(p,4);break;}c=(c<<6)|(next&63);}
                if(c<minimum || c>0x10ffff || (c>=0xd800 && c<=0xdfff))Fail(p,4);
            }
            if(p->failure || !Append(p,&buffer,&length,&capacity,c))break;
        }
        if(!closed && !p->failure)Fail(p,2);
        unichar empty=0;
        return p->failure ? nil : [[NSString alloc] initWithCharacters:buffer ? buffer : &empty length:length];
    } @finally { free(buffer); }
}
static id Value(LMJSON *p);
static id Container(LMJSON *p,BOOL object) {
    if(++p->depth>64){FailReason(p,3,"depth-limit");p->depth--;return nil;}
    if(++p->containers>4096){FailReason(p,3,"container-limit");p->depth--;return nil;}
    p->position++;Space(p);NSUInteger entries=0;
    id mutable=object ? (id)[[NSMutableDictionary alloc] init] : (id)[[NSMutableArray alloc] init];
    @try {
        unsigned char close=object ? '}':']';
        if(p->position<p->size && p->bytes[p->position]==close){p->position++;return [mutable copy];}
        while(!p->failure) {
            if(++entries>8192){FailReason(p,3,"entry-limit");break;}
            NSString *key=nil;id value=nil;
            @try {
                if(object) {
                    if(!Token(p))break;key=String(p);if(!key)break;Space(p);
                    if(p->position>=p->size || p->bytes[p->position++]!=':'){Fail(p,2);break;}
                    /* The provider emits repeated albums members. Decode every
                     * member and count its resources; the last value replaces
                     * earlier values, matching ordinary JSON decoder behavior. */
                }
                value=Value(p);if(!value)break;
                if(object)[mutable setObject:value forKey:key];else[mutable addObject:value];
            } @finally { [key release];[value release]; }
            Space(p);
            if(p->position>=p->size){Fail(p,2);break;}
            unsigned char separator=p->bytes[p->position++];
            if(separator==close)return [mutable copy];
            if(separator!=','){Fail(p,2);break;}
            Space(p);
        }
        return nil;
    } @finally { [mutable release];p->depth--; }
}
static BOOL Digit(unsigned char c){return c>='0'&&c<='9';}
static NSNumber *Number(LMJSON *p) {
    NSUInteger start=p->position;BOOL negative=NO,floating=NO;
    if(p->bytes[p->position]=='-'){negative=YES;if(++p->position>=p->size){Fail(p,2);return nil;}}
    if(p->bytes[p->position]=='0')p->position++;
    else {
        if(p->bytes[p->position]<'1'||p->bytes[p->position]>'9'){Fail(p,2);return nil;}
        while(p->position<p->size && Digit(p->bytes[p->position]))p->position++;
    }
    if(p->position<p->size && p->bytes[p->position]=='.') {
        floating=YES;p->position++;NSUInteger first=p->position;
        while(p->position<p->size && Digit(p->bytes[p->position]))p->position++;
        if(p->position==first){Fail(p,2);return nil;}
    }
    if(p->position<p->size && (p->bytes[p->position]=='e'||p->bytes[p->position]=='E')) {
        floating=YES;p->position++;
        if(p->position<p->size && (p->bytes[p->position]=='+'||p->bytes[p->position]=='-'))p->position++;
        NSUInteger first=p->position;while(p->position<p->size && Digit(p->bytes[p->position]))p->position++;
        if(p->position==first){Fail(p,2);return nil;}
    }
    NSUInteger count=p->position-start;if(count>128){FailReason(p,3,"number-length-limit");return nil;}
    if(!floating) {
        uint64_t n=0;BOOL overflow=NO;
        for(NSUInteger i=start+(negative?1:0);i<p->position;i++) {
            unsigned digit=p->bytes[i]-'0';if(n>(UINT64_MAX-digit)/10){overflow=YES;break;}n=n*10+digit;
        }
        if(!overflow) {
            if(!negative)return [[NSNumber alloc] initWithUnsignedLongLong:n];
            if(!n)return [[NSNumber alloc] initWithDouble:-0.0];
            if(n<=(uint64_t)LLONG_MAX)return [[NSNumber alloc] initWithLongLong:-(long long)n];
            if(n==(uint64_t)LLONG_MAX+1)return [[NSNumber alloc] initWithLongLong:LLONG_MIN];
        }
        FailReason(p,5,"integer-range");return nil; /* Never round integer identifiers through double. */
    }
    char buffer[129];memcpy(buffer,p->bytes+start,count);buffer[count]=0;char *end=NULL;errno=0;
    double number=strtod_l(buffer,&end,p->locale);
    if(end!=buffer+count || !isfinite(number) || (errno==ERANGE && number==0)){FailReason(p,5,"float-range");return nil;}
    return [[NSNumber alloc] initWithDouble:number];
}
static id Value(LMJSON *p) {
    Space(p);if(p->position>=p->size || !Token(p)){Fail(p,2);return nil;}
    unsigned char c=p->bytes[p->position];
    if(c=='{')return Container(p,YES);if(c=='[')return Container(p,NO);if(c=='"')return String(p);
    if(c=='-'||Digit(c))return Number(p);
    const char *literal=c=='t'?"true":c=='f'?"false":c=='n'?"null":NULL;
    if(literal) {
        size_t count=strlen(literal);
        if(p->size-p->position>=count && !memcmp(p->bytes+p->position,literal,count)) {
            p->position+=count;
            return c=='n'?[[NSNull null] retain]:[[NSNumber alloc] initWithBool:c=='t'];
        }
    }
    Fail(p,2);return nil;
}
@implementation LMSearchJSON
+ (id)parseData:(NSData *)data error:(NSError **)error {
    if(error)*error=nil;LMJSON p;memset(&p,0,sizeof(p));id result=nil;
    @try {
        if(![data isKindOfClass:[NSData class]] || !data.length || data.length>1024*1024)Fail(&p,1);
        else {
            p.bytes=data.bytes;p.size=data.length;p.locale=newlocale(LC_NUMERIC_MASK,"C",(locale_t)0);
            if(!p.locale)FailReason(&p,5,"locale-init");
            if(!p.failure)result=Value(&p);Space(&p);
            if(p.position!=p.size)Fail(&p,2);
        }
    } @catch(NSException *exception) {
        NSString *name=[exception name];
        p.exceptionKind=[name isEqualToString:NSInvalidArgumentException]?1:[name isEqualToString:NSRangeException]?2:[name isEqualToString:NSMallocException]?3:4;
        FailReason(&p,6,p.exceptionKind==1?"foundation-invalid-argument":p.exceptionKind==2?"foundation-range":p.exceptionKind==3?"foundation-allocation":"foundation-exception");
    } @finally { if(p.locale)freelocale(p.locale); }
    if(p.failure || !result) {
        [result release];
        if(!p.failure)Fail(&p,2);
        if(error) {
            NSString *reason=[NSString stringWithUTF8String:p.detail?:"invalid-syntax"];
            NSString *description=[NSString stringWithFormat:@"Search decoding failed: %@ (code %ld, byte %lu; tokens %lu, containers %lu, text %lu).",reason,(long)p.failure,(unsigned long)p.position,(unsigned long)p.tokens,(unsigned long)p.containers,(unsigned long)p.units];
            *error=[NSError errorWithDomain:@"LocalMusic.SearchJSON" code:p.failure userInfo:[NSDictionary dictionaryWithObjectsAndKeys:description,NSLocalizedDescriptionKey,reason,@"reason",[NSNumber numberWithUnsignedInteger:p.position],@"offset",[NSNumber numberWithUnsignedInteger:p.tokens],@"tokens",[NSNumber numberWithUnsignedInteger:p.containers],@"containers",[NSNumber numberWithUnsignedInteger:p.units],@"decodedUnits",nil]];
        }
        return nil;
    }
    return [result autorelease];
}
@end
