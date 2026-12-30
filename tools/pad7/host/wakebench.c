// SPDX-License-Identifier: BSD-2-Clause-Patent
// How long a thread that slept takes to run again, which every hand-over between two threads, a frame's included, pays.
//   cc -O2 -Wall -Wextra -o wakebench wakebench.c
//   wakebench ROUNDS [GAP_US]    hands a token back and forth between two threads with GAP_US (default 0) of rest before each round,
//                                then sleeps 1 ms at a time and shows how late it woke; each as an interactive and as a real-time thread
#include <mach/mach.h>
#include <mach/mach_time.h>
#include <mach/semaphore.h>
#include <pthread.h>
#include <pthread/qos.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

static semaphore_t gThere, gBack;
static mach_timebase_info_data_t gBase;
static unsigned gRounds, gGapUs;
static bool gRealTime;
static volatile bool gStop;

static double us(uint64_t ticks) {return (double)ticks * gBase.numer / gBase.denom / 1000.0;}
static uint64_t ticks(double micros) {return (uint64_t)(micros * 1000.0 * gBase.denom / gBase.numer);}
static int order(const void *a, const void *b) {const double x = *(const double *)a, y = *(const double *)b; return (x > y) - (x < y);}

static void rank(void) {
    if (!gRealTime) {pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0); return;}
    thread_time_constraint_policy_data_t t = {.period = (uint32_t)ticks(6900), .computation = (uint32_t)ticks(500), .constraint = (uint32_t)ticks(3000), .preemptible = 1};
    if (thread_policy_set(mach_thread_self(), THREAD_TIME_CONSTRAINT_POLICY, (thread_policy_t)&t, THREAD_TIME_CONSTRAINT_POLICY_COUNT)) puts("(not made real-time)");
}
static void *answer(void *unused) {
    (void)unused;
    rank();
    for (;;) {
        semaphore_wait(gThere);
        if (gStop) return NULL;
        semaphore_signal(gBack);
    }
}
static void show(const char *what, double *v, unsigned n) {
    qsort(v, n, sizeof *v, order);
    printf("%-11s %-20s p10 %6.1f  p50 %6.1f  p90 %6.1f  p99 %7.1f  worst %8.1f us\n", gRealTime ? "real-time" : "interactive", what,
           v[n / 10], v[n / 2], v[n * 9 / 10], v[n * 99 / 100], v[n - 1]);
}
static void *measure(void *unused) {
    (void)unused;
    rank();
    double *v = calloc(gRounds, sizeof *v);
    for (unsigned i = 0; i < gRounds; ++i) {
        if (gGapUs) mach_wait_until(mach_absolute_time() + ticks(gGapUs));
        const uint64_t t0 = mach_absolute_time();
        semaphore_signal(gThere);
        semaphore_wait(gBack);
        v[i] = us(mach_absolute_time() - t0) / 2;
    }
    show("hand-over, one way", v, gRounds);
    const unsigned naps = gRounds < 1000 ? gRounds : 1000;
    for (unsigned i = 0; i < naps; ++i) {
        const uint64_t until = mach_absolute_time() + ticks(1000);
        mach_wait_until(until);
        v[i] = us(mach_absolute_time() - until);
    }
    show("late after 1 ms", v, naps);
    free(v);
    gStop = true;
    semaphore_signal(gThere);
    return NULL;
}
int main(int argc, char **argv) {
    gRounds = argc > 1 ? (unsigned)atoi(argv[1]) : 0;
    gGapUs = argc > 2 ? (unsigned)atoi(argv[2]) : 0;
    if (gRounds < 100) {fprintf(stderr, "usage: wakebench ROUNDS [GAP_US]\n"); return 2;}
    mach_timebase_info(&gBase);
    semaphore_create(mach_task_self(), &gThere, SYNC_POLICY_FIFO, 0);
    semaphore_create(mach_task_self(), &gBack, SYNC_POLICY_FIFO, 0);
    for (int rt = 0; rt < 2; ++rt) {
        pthread_t a, m;
        gRealTime = rt; gStop = false;
        pthread_create(&a, NULL, answer, NULL);
        pthread_create(&m, NULL, measure, NULL);
        pthread_join(m, NULL); pthread_join(a, NULL);
    }
    return 0;
}
