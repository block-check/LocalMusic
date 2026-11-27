/* VM-only diagnostic. ABI reference: akemin-dayo/AppSync appinst/appinst.m
 * (iOS 5-7 four-argument MobileInstallationInstall), and
 * davidmurray/ios-reversed-headers MobileInstallation/MobileInstallation.h.
 * Independent implementation: no cache edits, injection or signature bypass.
 */
#import <Foundation/Foundation.h>
#import <CoreFoundation/CoreFoundation.h>
#include <dlfcn.h>
#include <fcntl.h>
#include <signal.h>
#include <stdio.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

typedef void (*LMInstallCallback)(CFDictionaryRef);
typedef int (*LMInstallFunction)(CFStringRef, CFDictionaryRef, LMInstallCallback, CFStringRef);
static volatile sig_atomic_t callbackError = 0;
static volatile sig_atomic_t callbackComplete = 0;
static void timedOut(int signalNumber) {
    (void)signalNumber;
    static const char message[] = "{\"event\":\"timeout\",\"installed_verified\":false}\n";
    write(STDOUT_FILENO, message, sizeof(message)-1);
    _exit(124);
}
static void progress(CFDictionaryRef info) {
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    if (info && CFGetTypeID(info) == CFDictionaryGetTypeID()) {
        NSDictionary *dictionary = (NSDictionary *)info;
        id status = [dictionary objectForKey:@"Status"];
        id error = [dictionary objectForKey:@"Error"];
        if (error) callbackError = 1;
        if ([status isKindOfClass:[NSString class]] && [status isEqualToString:@"Complete"])
            callbackComplete = 1;
        NSMutableDictionary *report = [NSMutableDictionary dictionaryWithObject:@"progress" forKey:@"event"];
        if ([status isKindOfClass:[NSString class]] && [status length] <= 128)
            [report setObject:status forKey:@"status"];
        if (error) [report setObject:[NSNumber numberWithBool:YES] forKey:@"error_present"];
        id percent = [dictionary objectForKey:@"PercentComplete"];
        if ([percent isKindOfClass:[NSNumber class]]) [report setObject:percent forKey:@"percent"];
        NSData *json = [NSJSONSerialization dataWithJSONObject:report options:0 error:NULL];
        if (json) { fwrite([json bytes], 1, [json length], stdout); fputc('\n', stdout); }
    }
    [pool drain];
}
static BOOL allowedPath(const char *path) {
    if (!path || strncmp(path, "/var/tmp/", 9)) return NO;
    const char *name = path + 9;
    size_t length = strlen(name);
    if (length < 5 || length > 100 || strcmp(name+length-4, ".ipa")) return NO;
    for (size_t i=0; i<length-4; ++i) {
        char c=name[i];
        if (!((c>='a'&&c<='z')||(c>='A'&&c<='Z')||(c>='0'&&c<='9')||c=='_'||c=='-')) return NO;
    }
    return YES;
}
int main(int argc, const char **argv) {
    setbuf(stdout, NULL);
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    if (argc != 2 || !allowedPath(argv[1])) {
        puts("{\"event\":\"invalid_path\",\"installed_verified\":false}");
        [pool drain]; return 2;
    }
    struct stat st;
    if (lstat(argv[1], &st) || !S_ISREG(st.st_mode) || st.st_nlink != 1 ||
        st.st_size < 22 || st.st_size > 16*1024*1024) {
        puts("{\"event\":\"invalid_file\",\"installed_verified\":false}");
        [pool drain]; return 3;
    }
    int descriptor = open(argv[1], O_RDONLY | O_NOFOLLOW);
    unsigned char signature[4];
    ssize_t count = descriptor < 0 ? -1 : read(descriptor, signature, sizeof(signature));
    struct stat opened;
    BOOL same = descriptor >= 0 && fstat(descriptor, &opened)==0 &&
        opened.st_dev==st.st_dev && opened.st_ino==st.st_ino;
    if (descriptor >= 0) close(descriptor);
    if (!same || count!=4 || memcmp(signature,"PK\003\004",4)) {
        puts("{\"event\":\"invalid_zip_header\",\"installed_verified\":false}");
        [pool drain]; return 3;
    }
    void *image = dlopen("/System/Library/PrivateFrameworks/MobileInstallation.framework/MobileInstallation", RTLD_NOW);
    if (!image) {
        puts("{\"event\":\"framework_unavailable\",\"installed_verified\":false}");
        [pool drain]; return 4;
    }
    LMInstallFunction install = (LMInstallFunction)dlsym(image,"MobileInstallationInstall");
    if (!install) {
        puts("{\"event\":\"symbol_unavailable\",\"installed_verified\":false}");
        [pool drain]; return 5;
    }
    signal(SIGALRM,timedOut); alarm(45);
    NSString *path = [NSString stringWithUTF8String:argv[1]];
    NSDictionary *options = [NSDictionary dictionaryWithObject:@"User" forKey:@"ApplicationType"];
    puts("{\"event\":\"begin\",\"installed_verified\":false,\"timeout_seconds\":45}");
    int result = install((CFStringRef)path,(CFDictionaryRef)options,progress,(CFStringRef)path);
    alarm(0);
    printf("{\"event\":\"returned\",\"api_result\":%d,\"callback_error\":%s,\"callback_complete\":%s,\"installed_verified\":false}\n",
           result,callbackError?"true":"false",callbackComplete?"true":"false");
    /* Do not dlclose: a private implementation could retain asynchronous callbacks.
       The driver must independently verify the bundle/cache/binary, then launch. */
    [pool drain];
    return result==0 && !callbackError ? 0 : 6;
}
