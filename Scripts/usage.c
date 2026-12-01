#include <libproc.h>
#include <mach/mach_time.h>
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>

// External observer. Measure deltas over the same monotonic interval.
int main(int argc, char **argv) {
    if (argc != 3) return 2;
    int pid = atoi(argv[1]), seconds = atoi(argv[2]);
    struct rusage_info_v2 a, b;
    mach_timebase_info_data_t timebase;
    mach_timebase_info(&timebase);
    uint64_t start = mach_absolute_time();
    if (proc_pid_rusage(pid, RUSAGE_INFO_V2, (rusage_info_t *)&a)) return 1;
    sleep(seconds);
    if (proc_pid_rusage(pid, RUSAGE_INFO_V2, (rusage_info_t *)&b)) return 1;
    uint64_t elapsed = mach_absolute_time() - start;
    double duration = (double)elapsed * timebase.numer / timebase.denom / 1e9;
    printf("%.2fs RSS %.2f MB CPU %.3f%% package idle wakeups %.3f/s\n", duration,
           b.ri_resident_size / 1e6, 100.0 * (b.ri_user_time - a.ri_user_time + b.ri_system_time - a.ri_system_time) / elapsed,
           (b.ri_pkg_idle_wkups - a.ri_pkg_idle_wkups) / duration);
}
