/* Read-only VM diagnostic. No signals, files, account data or private APIs.
 * Darwin KERN_PROC_ALL and kinfo_proc use the supplied iPhoneOS 6.1 headers.
 * Validate our own PID/name before interpreting another process's record. */
#include <sys/types.h>
#include <sys/sysctl.h>
#include <sys/proc.h>
#include <unistd.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <errno.h>

int main(void) {
    int mib[] = { CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0 };
    size_t bytes = 0;
    if (sysctl(mib, 4, NULL, &bytes, NULL, 0) || bytes > 4 * 1024 * 1024) {
        printf("{\"supported\":false,\"error\":\"process_size_query\",\"errno\":%d}\n", errno); return 2;
    }
    size_t capacity = bytes + 128 * sizeof(struct kinfo_proc);
    struct kinfo_proc *records = malloc(capacity);
    if (!records) return 3;
    bytes = capacity;
    if (sysctl(mib, 4, records, &bytes, NULL, 0) || bytes % sizeof(*records)) {
        printf("{\"supported\":false,\"error\":\"process_query_or_layout\",\"errno\":%d}\n", errno); free(records); return 4;
    }
    size_t count = bytes / sizeof(*records);
    int own = 0;
    for (size_t i = 0; i < count; i++) {
        if (records[i].kp_proc.p_pid == getpid() && !strncmp(records[i].kp_proc.p_comm, "LocalMusic", 10)) own = 1;
    }
    if (!own) {
        puts("{\"supported\":false,\"error\":\"own_process_layout_not_verified\"}"); free(records); return 5;
    }
    printf("{\"supported\":true,\"self_pid\":%d,\"matching_processes\":[", getpid());
    int first = 1, seal = 0;
    for (size_t i = 0; i < count; i++) {
        char name[MAXCOMLEN + 2];
        memcpy(name, records[i].kp_proc.p_comm, MAXCOMLEN + 1); name[MAXCOMLEN + 1] = 0;
        if (strcmp(name, "it_seal") && strcmp(name, "it_agent") && strcmp(name, "launchctl")) continue;
        printf("%s{\"pid\":%d,\"name\":\"%s\",\"started_seconds\":%ld,\"started_microseconds\":%d}",
            first ? "" : ",", records[i].kp_proc.p_pid, name,
            (long)records[i].kp_proc.p_starttime.tv_sec, (int)records[i].kp_proc.p_starttime.tv_usec);
        first = 0; if (!strcmp(name, "it_seal")) seal++;
    }
    printf("],\"it_seal_count\":%d}\n", seal);
    free(records); return 0;
}
