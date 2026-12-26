#include <time.h>
#include <stdint.h>

// Shared timer. Ignore time descheduled by macOS, and other threads' work.
uint64_t thread_cpu_ns(void) {
    return clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID);
}
