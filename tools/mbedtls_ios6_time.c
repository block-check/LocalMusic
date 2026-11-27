/* Independent iOS 6 platform adapter. SPDX-License-Identifier: MIT */
#include <mbedtls/platform_time.h>
#include <mach/mach_time.h>
#include <time.h>

/* Monotonic milliseconds; wall-clock certificate validation still uses time(). */
mbedtls_ms_time_t mbedtls_ms_time(void)
{
    mach_timebase_info_data_t scale;
    if (mach_timebase_info(&scale) != 0 || scale.denom == 0) {
        return (mbedtls_ms_time_t)time(NULL) * 1000;
    }
    /* Double avoids intermediate overflow and retains millisecond precision
       for boot durations far beyond the expected lifetime of this device. */
    return (mbedtls_ms_time_t)((double)mach_absolute_time() *
                               (double)scale.numer / (double)scale.denom / 1000000.0);
}
