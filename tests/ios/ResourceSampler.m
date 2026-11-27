/* Test instrumentation linked ONLY by explicit --profile builds.
 * No application content, account data, URLs or credentials are sampled. */
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#include <mach/mach.h>
#include <mach/mach_time.h>
#include <sys/resource.h>
#include <sys/sysctl.h>
#include <math.h>
#include <string.h>

static const NSUInteger LMResourceMaximumSamples = 3600;
static const unsigned long long LMResourceMaximumCSVBytes = 2 * 1024 * 1024;

@interface LMResourceSampler : NSObject {
    NSTimer *_timer;
    NSFileHandle *_file;
    NSString *_directory;
    NSUInteger _samples;
    uint64_t _startTicks, _previousTicks, _memorySize;
    mach_timebase_info_data_t _timebase;
    double _previousCPU, _cpuDeltaSum, _wallDeltaSum;
    BOOL _haveCPU, _started, _stopped;
    natural_t _previousSystemTicks[CPU_STATE_MAX];
    BOOL _haveSystemTicks;
    int _cpuCount;
    unsigned long long _rssFirst, _rssLast, _rssMin, _rssPeak;
    NSUInteger _rssSamples, _cpuSamples;
    NSMutableDictionary *_phaseCounts;
    NSString *_writeError;
}
- (void)didLaunch:(NSNotification *)notification;
- (void)start;
- (void)sample;
- (void)writeSummary;
- (void)summaryNotification:(NSNotification *)notification;
@end

static NSArray *LMResourcePhases(void) {
    return [NSArray arrayWithObjects:@"unmarked", @"idle", @"play", @"seek", @"coverslyrics",
        @"download", @"switchoffline", @"background", nil];
}
static double LMResourceCPUTime(struct timeval value) { return value.tv_sec + value.tv_usec / 1000000.0; }
static NSString *LMResourceNumber(double value, BOOL valid) { return valid && isfinite(value) ? [NSString stringWithFormat:@"%.6f", value] : @""; }

@implementation LMResourceSampler
- (id)init {
    if ((self = [super init])) {
        [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(didLaunch:) name:UIApplicationDidFinishLaunchingNotification object:nil];
    }
    return self;
}
- (void)didLaunch:(NSNotification *)notification {
    (void)notification;
    if ([NSThread isMainThread]) [self start];
    else [self performSelectorOnMainThread:@selector(start) withObject:nil waitUntilDone:NO];
}
- (void)start {
    if (_started) return;
    _started = YES;
    _directory = [[NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES) objectAtIndex:0] copy];
    [[NSFileManager defaultManager] createDirectoryAtPath:_directory withIntermediateDirectories:YES attributes:nil error:NULL];
    NSString *csvPath = [_directory stringByAppendingPathComponent:@"resource.csv"];
    NSString *header = @"sample,monotonic_ticks,elapsed_seconds,wall_delta_seconds,clock_ok,user_cpu_seconds,system_cpu_seconds,rusage_ok,cpu_percent,cpu_valid,rss_bytes,virtual_bytes,task_info_ok,threads,threads_ok,hw_memsize_bytes,free_pages,inactive_pages,page_size,vm_info_ok,system_user_ticks,system_kernel_ticks,system_idle_ticks,system_nice_ticks,system_cpu_percent,system_cpu_valid,system_info_ok,phase,app_state\n";
    if (![[header dataUsingEncoding:NSUTF8StringEncoding] writeToFile:csvPath atomically:YES]) {
        _writeError = [@"Could not create resource.csv" copy]; [self writeSummary]; return;
    }
    _file = [[NSFileHandle fileHandleForWritingAtPath:csvPath] retain];
    if (!_file) { _writeError = [@"Could not open resource.csv" copy]; [self writeSummary]; return; }
    [_file seekToEndOfFile];
    _phaseCounts = [[NSMutableDictionary alloc] init];
    _cpuCount = 1; size_t cpuSize = sizeof(_cpuCount);
    if (sysctlbyname("hw.ncpu", &_cpuCount, &cpuSize, NULL, 0) || _cpuCount < 1) _cpuCount = 1;
    size_t memorySize = sizeof(_memorySize);
    if (sysctlbyname("hw.memsize", &_memorySize, &memorySize, NULL, 0)) _memorySize = 0;
    if (mach_timebase_info(&_timebase) != KERN_SUCCESS || !_timebase.denom) { _timebase.numer = 0; _timebase.denom = 1; }
    _startTicks = mach_absolute_time();
    [self sample];
    [self writeSummary];
    if (_stopped) return;
    _timer = [[NSTimer timerWithTimeInterval:1.0 target:self selector:@selector(sample) userInfo:nil repeats:YES] retain];
    [[NSRunLoop mainRunLoop] addTimer:_timer forMode:NSRunLoopCommonModes];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(summaryNotification:) name:UIApplicationDidEnterBackgroundNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(summaryNotification:) name:UIApplicationWillTerminateNotification object:nil];
}
- (void)summaryNotification:(NSNotification *)notification { (void)notification; [self writeSummary]; }
- (NSString *)phase {
    NSString *path = [_directory stringByAppendingPathComponent:@"resource-phase.txt"];
    NSFileHandle *marker = [NSFileHandle fileHandleForReadingAtPath:path];
    if (!marker) return @"unmarked";
    NSData *data = nil;
    @try { data = [marker readDataOfLength:65]; }
    @catch (NSException *exception) { (void)exception; return @"unmarked"; }
    @finally { @try { [marker closeFile]; } @catch (NSException *exception) { (void)exception; } }
    if (data.length > 64) return @"unmarked";
    NSString *phase = [[[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] autorelease] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (!phase) return @"unmarked";
    return [LMResourcePhases() containsObject:phase] ? phase : @"unmarked";
}
- (void)sample {
    if (_stopped || !_file) return;
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    uint64_t ticks = mach_absolute_time();
    BOOL clockOK = _timebase.numer && ticks >= _startTicks && (!_samples || ticks > _previousTicks);
    double factor = (double)_timebase.numer / _timebase.denom / 1000000000.0;
    double elapsed = clockOK ? (ticks - _startTicks) * factor : 0;
    double wallDelta = clockOK && _samples ? (ticks - _previousTicks) * factor : 0;
    struct rusage usage; memset(&usage, 0, sizeof(usage));
    BOOL usageOK = getrusage(RUSAGE_SELF, &usage) == 0;
    double userCPU = LMResourceCPUTime(usage.ru_utime), systemCPU = LMResourceCPUTime(usage.ru_stime);
    double totalCPU = userCPU + systemCPU, cpuDelta = totalCPU - _previousCPU;
    BOOL cpuValid = usageOK && _haveCPU && clockOK && wallDelta > 0 && isfinite(cpuDelta) &&
        cpuDelta >= 0 && cpuDelta <= wallDelta * _cpuCount * 4.0 + 1.0;
    double cpuPercent = cpuValid ? 100.0 * cpuDelta / wallDelta : 0;
    if (cpuValid) { _cpuDeltaSum += cpuDelta; _wallDeltaSum += wallDelta; ++_cpuSamples; }
    if (usageOK) { _previousCPU = totalCPU; _haveCPU = YES; } else _haveCPU = NO;

    task_basic_info_data_t task; memset(&task, 0, sizeof(task));
    mach_msg_type_number_t taskCount = TASK_BASIC_INFO_COUNT;
    BOOL taskOK = task_info(mach_task_self(), TASK_BASIC_INFO, (task_info_t)&task, &taskCount) == KERN_SUCCESS;
    if (taskOK) {
        unsigned long long rss = task.resident_size;
        if (!_rssSamples) _rssFirst = _rssMin = rss;
        _rssLast = rss; _rssMin = MIN(_rssMin, rss); _rssPeak = MAX(_rssPeak, rss); ++_rssSamples;
    }
    thread_act_array_t threads = NULL; mach_msg_type_number_t threadCount = 0;
    BOOL threadsOK = task_threads(mach_task_self(), &threads, &threadCount) == KERN_SUCCESS;
    if (threadsOK && threads) {
        for (mach_msg_type_number_t i = 0; i < threadCount; i++) mach_port_deallocate(mach_task_self(), threads[i]);
        vm_deallocate(mach_task_self(), (vm_address_t)threads, threadCount * sizeof(thread_t));
    }
    host_t host = mach_host_self(); vm_size_t pageSize = 0;
    vm_statistics_data_t vm; memset(&vm, 0, sizeof(vm));
    mach_msg_type_number_t vmCount = HOST_VM_INFO_COUNT;
    BOOL vmOK = host != MACH_PORT_NULL && host_page_size(host, &pageSize) == KERN_SUCCESS &&
        host_statistics(host, HOST_VM_INFO, (host_info_t)&vm, &vmCount) == KERN_SUCCESS;
    host_cpu_load_info_data_t system; memset(&system, 0, sizeof(system));
    mach_msg_type_number_t systemCount = HOST_CPU_LOAD_INFO_COUNT;
    BOOL systemOK = host != MACH_PORT_NULL && host_statistics(host, HOST_CPU_LOAD_INFO, (host_info_t)&system, &systemCount) == KERN_SUCCESS;
    unsigned long long systemDelta = 0, idleDelta = 0;
    if (systemOK && _haveSystemTicks) for (NSUInteger i = 0; i < CPU_STATE_MAX; i++) {
        uint32_t delta = (uint32_t)(system.cpu_ticks[i] - _previousSystemTicks[i]);
        systemDelta += delta; if (i == CPU_STATE_IDLE) idleDelta = delta;
    }
    BOOL systemValid = systemOK && _haveSystemTicks && systemDelta > 0;
    double guestCPU = systemValid ? 100.0 * (systemDelta - idleDelta) / systemDelta : 0;
    if (systemOK) { memcpy(_previousSystemTicks, system.cpu_ticks, sizeof(_previousSystemTicks)); _haveSystemTicks = YES; }
    else _haveSystemTicks = NO;
    if (host != MACH_PORT_NULL) mach_port_deallocate(mach_task_self(), host);

    NSString *phase = [self phase];
    [_phaseCounts setObject:[NSNumber numberWithUnsignedInteger:[[_phaseCounts objectForKey:phase] unsignedIntegerValue] + 1] forKey:phase];
    NSMutableArray *values = [NSMutableArray arrayWithObjects:
        [NSString stringWithFormat:@"%lu", (unsigned long)_samples], [NSString stringWithFormat:@"%llu", ticks],
        LMResourceNumber(elapsed, clockOK), LMResourceNumber(wallDelta, clockOK && _samples), clockOK ? @"1" : @"0",
        LMResourceNumber(userCPU, usageOK), LMResourceNumber(systemCPU, usageOK), usageOK ? @"1" : @"0",
        LMResourceNumber(cpuPercent, cpuValid), cpuValid ? @"1" : @"0",
        taskOK ? [NSString stringWithFormat:@"%llu", (unsigned long long)task.resident_size] : @"",
        taskOK ? [NSString stringWithFormat:@"%llu", (unsigned long long)task.virtual_size] : @"", taskOK ? @"1" : @"0",
        threadsOK ? [NSString stringWithFormat:@"%u", threadCount] : @"", threadsOK ? @"1" : @"0",
        [NSString stringWithFormat:@"%llu", _memorySize],
        vmOK ? [NSString stringWithFormat:@"%u", vm.free_count] : @"",
        vmOK ? [NSString stringWithFormat:@"%u", vm.inactive_count] : @"",
        vmOK ? [NSString stringWithFormat:@"%llu", (unsigned long long)pageSize] : @"", vmOK ? @"1" : @"0",
        systemOK ? [NSString stringWithFormat:@"%u", system.cpu_ticks[CPU_STATE_USER]] : @"",
        systemOK ? [NSString stringWithFormat:@"%u", system.cpu_ticks[CPU_STATE_SYSTEM]] : @"",
        systemOK ? [NSString stringWithFormat:@"%u", system.cpu_ticks[CPU_STATE_IDLE]] : @"",
        systemOK ? [NSString stringWithFormat:@"%u", system.cpu_ticks[CPU_STATE_NICE]] : @"",
        LMResourceNumber(guestCPU, systemValid), systemValid ? @"1" : @"0", systemOK ? @"1" : @"0",
        phase, [NSString stringWithFormat:@"%ld", (long)[UIApplication sharedApplication].applicationState], nil];
    NSData *line = [[[values componentsJoinedByString:@","] stringByAppendingString:@"\n"] dataUsingEncoding:NSUTF8StringEncoding];
    @try {
        if ([_file offsetInFile] + line.length > LMResourceMaximumCSVBytes) _stopped = YES;
        else { [_file writeData:line]; ++_samples; }
    } @catch (NSException *exception) {
        (void)exception; _writeError = [@"Could not append resource.csv" copy]; _stopped = YES;
    }
    _previousTicks = ticks;
    if (_samples >= LMResourceMaximumSamples) _stopped = YES;
    if (_samples % 5 == 0 || _stopped) [self writeSummary];
    if (_stopped) {
        [_timer invalidate];
        @try { [_file closeFile]; } @catch (NSException *exception) { (void)exception; }
        [_file release]; _file = nil;
    }
    [pool drain];
}
- (void)writeSummary {
    if (!_directory) return;
    NSMutableDictionary *summary = [NSMutableDictionary dictionaryWithObjectsAndKeys:
        @"Guest app process and guest system counters; not host QEMU", @"scope",
        @"mach_absolute_time guest clock; getrusage app CPU; HOST_CPU_LOAD_INFO whole-guest ticks", @"timing_source",
        [NSNumber numberWithInt:1], @"schema_version", [NSNumber numberWithUnsignedInteger:_samples], @"samples",
        [NSNumber numberWithUnsignedInteger:LMResourceMaximumSamples], @"sample_limit",
        [NSNumber numberWithBool:_stopped], @"sampling_stopped", [NSNumber numberWithInt:_cpuCount], @"guest_logical_cpus",
        [NSNumber numberWithUnsignedLongLong:_memorySize], @"guest_ram_bytes",
        [NSNumber numberWithUnsignedInteger:_rssSamples], @"valid_rss_samples",
        _rssSamples ? [NSNumber numberWithUnsignedLongLong:_rssFirst] : (id)[NSNull null], @"rss_first_bytes",
        _rssSamples ? [NSNumber numberWithUnsignedLongLong:_rssLast] : (id)[NSNull null], @"rss_last_bytes",
        _rssSamples ? [NSNumber numberWithUnsignedLongLong:_rssMin] : (id)[NSNull null], @"rss_min_bytes",
        _rssSamples ? [NSNumber numberWithUnsignedLongLong:_rssPeak] : (id)[NSNull null], @"rss_peak_bytes",
        _wallDeltaSum > 0 ? [NSNumber numberWithDouble:100.0 * _cpuDeltaSum / _wallDeltaSum] : (id)[NSNull null], @"app_cpu_time_weighted_percent",
        [NSNumber numberWithUnsignedInteger:_cpuSamples], @"valid_app_cpu_intervals",
        _phaseCounts ?: [NSDictionary dictionary], @"phase_counts",
        @"Sampling adds overhead. No battery or real-hardware performance verdict is inferred.", @"limitations", nil];
    if (_writeError) [summary setObject:_writeError forKey:@"write_error"];
    NSData *json = [NSJSONSerialization dataWithJSONObject:summary options:NSJSONWritingPrettyPrinted error:NULL];
    [json writeToFile:[_directory stringByAppendingPathComponent:@"resource-summary.json"] atomically:YES];
}
- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [_timer invalidate]; [_timer release]; [_file closeFile]; [_file release];
    [_directory release]; [_phaseCounts release]; [_writeError release]; [super dealloc];
}
@end

static LMResourceSampler *LMProcessResourceSampler;
__attribute__((constructor)) static void LMInstallResourceSampler(void) {
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    LMProcessResourceSampler = [[LMResourceSampler alloc] init];
    [pool drain];
}
