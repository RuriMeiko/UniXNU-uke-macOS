// SPDX-License-Identifier: BSD-2-Clause-Patent
// What the disk does, what it costs the processors, and whether it returns what was written.
//   cc -O2 -Wall -Wextra -o diskbench diskbench.c
//   diskbench read DEVICE SECONDS          random reads with 1, 8 and 32 threads and long reads with 1 and 4, past the cache; DEVICE is only read
//   diskbench write FILE MIB SEED SECONDS  the same for writes, inside FILE, which "fill" has made
//   diskbench fill FILE MIB SEED           every 64 KiB block gets a pattern of its own from SEED, 8 threads in random order, then a full flush
//   diskbench check FILE MIB SEED          reads them back past the cache and compares; status 1 on a difference
#include <errno.h>
#include <fcntl.h>
#include <mach/mach.h>
#include <mach/mach_time.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/disk.h>
#include <sys/ioctl.h>
#include <sys/resource.h>
#include <sys/stat.h>
#include <unistd.h>

enum {kBlock = 65536, kThreads = 32, kBuckets = 400};
static int gFd;
static uint64_t gBytes, gSeed;
static uint32_t gSize;
static bool gWriting, gRandom;
static atomic_bool gStop;
static atomic_ullong gCursor, gErrors;
static mach_timebase_info_data_t gBase;

typedef struct {pthread_t thread; uint64_t rng, count, worst; uint32_t bucket[kBuckets]; char pad[64];} Worker;
static Worker gWorkers[kThreads];

static uint64_t nowNs(void) {return mach_absolute_time() * gBase.numer / gBase.denom;}
static uint64_t next(uint64_t *s) {*s ^= *s << 13; *s ^= *s >> 7; *s ^= *s << 17; return *s;}
static void die(const char *what) {fprintf(stderr, "diskbench: %s: %s\n", what, strerror(errno)); exit(2);}

static void pattern(uint64_t *to, uint64_t offset, uint32_t bytes) {
    for (uint32_t i = 0; i < bytes / 8; ++i) to[i] = (gSeed ^ (offset + i * 8ull)) * 0x9E3779B97F4A7C15ull;
}
// Buckets of 5% from 1 us
static unsigned bucketOf(uint64_t ns) {
    double us = (double)ns / 1000.0, edge = 1.0;
    unsigned b = 0;
    while (edge < us && b < kBuckets - 1) {edge *= 1.05; ++b;}
    return b;
}

static void *work(void *p) {
    Worker *w = p;
    void *buf = NULL;
    if (posix_memalign(&buf, 16384, gSize > kBlock ? gSize : kBlock)) die("memory");
    memset(buf, 1, gSize);
    const uint64_t blocks = gBytes / gSize;
    while (!atomic_load_explicit(&gStop, memory_order_relaxed)) {
        const uint64_t at = (gRandom ? next(&w->rng) % blocks : atomic_fetch_add(&gCursor, 1) % blocks) * gSize;
        if (gWriting) pattern(buf, at, gSize);
        const uint64_t t0 = nowNs();
        const ssize_t n = gWriting ? pwrite(gFd, buf, gSize, (off_t)at) : pread(gFd, buf, gSize, (off_t)at);
        const uint64_t took = nowNs() - t0;
        if (n != (ssize_t)gSize) {atomic_fetch_add(&gErrors, 1); break;}
        ++w->count;
        ++w->bucket[bucketOf(took)];
        if (took > w->worst) w->worst = took;
    }
    free(buf);
    return NULL;
}

static void cpuTicks(uint64_t *busy, uint64_t *all) {
    host_cpu_load_info_data_t c;
    mach_msg_type_number_t n = HOST_CPU_LOAD_INFO_COUNT;
    if (host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, (host_info_t)&c, &n) != KERN_SUCCESS) die("processor load");
    *busy = (uint64_t)c.cpu_ticks[CPU_STATE_USER] + c.cpu_ticks[CPU_STATE_SYSTEM] + c.cpu_ticks[CPU_STATE_NICE];
    *all = *busy + c.cpu_ticks[CPU_STATE_IDLE];
}

// Processor time of this program alone, the time its threads spend in the disk driver included, in microseconds
static double ownCpu(void) {
    struct rusage u;
    getrusage(RUSAGE_SELF, &u);
    return (double)(u.ru_utime.tv_sec + u.ru_stime.tv_sec) * 1e6 + (double)(u.ru_utime.tv_usec + u.ru_stime.tv_usec);
}

static void phase(unsigned threads, uint32_t size, bool random, double seconds) {
    uint64_t busy0, all0, busy1, all1;
    gSize = size; gRandom = random;
    atomic_store(&gStop, false);
    memset(gWorkers, 0, sizeof gWorkers);
    cpuTicks(&busy0, &all0);
    const double own0 = ownCpu();
    const uint64_t t0 = nowNs();
    for (unsigned i = 0; i < threads; ++i) {
        gWorkers[i].rng = 0x1234567ull * (i + 1) + t0;
        if (pthread_create(&gWorkers[i].thread, NULL, work, &gWorkers[i])) die("thread");
    }
    usleep((useconds_t)(seconds * 1e6));
    atomic_store(&gStop, true);
    uint64_t count = 0, worst = 0;
    static uint64_t sum[kBuckets];
    memset(sum, 0, sizeof sum);
    for (unsigned i = 0; i < threads; ++i) {
        pthread_join(gWorkers[i].thread, NULL);
        count += gWorkers[i].count;
        if (gWorkers[i].worst > worst) worst = gWorkers[i].worst;
        for (unsigned b = 0; b < kBuckets; ++b) sum[b] += gWorkers[i].bucket[b];
    }
    const double took = (double)(nowNs() - t0) / 1e9, own = ownCpu() - own0;
    cpuTicks(&busy1, &all1);
    double p50 = 0, p99 = 0, edge = 1.0;
    uint64_t seen = 0;
    for (unsigned b = 0; b < kBuckets; ++b, edge *= 1.05) {
        seen += sum[b];
        if (!p50 && seen * 2 >= count) p50 = edge;
        if (!p99 && seen * 100 >= count * 99) p99 = edge;
    }
    const double mib = (double)count * size / 1048576.0;
    const double cores = all1 > all0 ? 8.0 * (double)(busy1 - busy0) / (double)(all1 - all0) : 0;
    printf("%-5s %-6s %4uK x%-2u %8.0f/s %7.0f MiB/s  p50 %6.0f us  p99 %6.0f us  worst %6.1f ms  cpu %6.1f us each, %4.2f cores of %4.2f busy\n",
           gWriting ? "write" : "read", random ? "random" : "long", size / 1024, threads, (double)count / took, mib / took, p50, p99,
           (double)worst / 1e6, count ? own / (double)count : 0, own / took / 1e6, cores);
    fflush(stdout);
}

static void *fillOrCheck(void *checking) {
    uint64_t *buf = NULL, *want = NULL;
    if (posix_memalign((void **)&buf, 16384, kBlock) || posix_memalign((void **)&want, 16384, kBlock)) die("memory");
    const uint64_t blocks = gBytes / kBlock;
    for (;;) {
        const uint64_t i = atomic_fetch_add(&gCursor, 1);
        if (i >= blocks) break;
        const uint64_t at = (i * 7919u) % blocks * kBlock;   // every block once, scattered (7919 is prime and blocks a power of two)
        pattern(want, at, kBlock);
        if (!checking) {
            if (pwrite(gFd, want, kBlock, (off_t)at) != kBlock) die("write");
        } else {
            memset(buf, 0xA5, kBlock);   // lines a transfer could leave behind
            if (pread(gFd, buf, kBlock, (off_t)at) != kBlock) die("read");
            for (uint32_t w = 0; w < kBlock / 8; ++w) if (buf[w] != want[w]) {
                if (atomic_fetch_add(&gErrors, 1) < 5) fprintf(stderr, "differs at %llu: %016llx, not %016llx\n", (unsigned long long)(at + w * 8ull), (unsigned long long)buf[w], (unsigned long long)want[w]);
                break;
            }
        }
    }
    free(buf); free(want);
    return NULL;
}

int main(int argc, char **argv) {
    mach_timebase_info(&gBase);
    const char *what = argc > 2 ? argv[1] : "";
    const bool reading = !strcmp(what, "read"), writing = !strcmp(what, "write"), fill = !strcmp(what, "fill"), check = !strcmp(what, "check");
    if (!(reading && argc == 4) && !(writing && argc == 6) && !((fill || check) && argc == 5)) {
        fprintf(stderr, "usage: diskbench read DEVICE SECONDS | write FILE MIB SEED SECONDS | fill FILE MIB SEED | check FILE MIB SEED\n");
        return 2;
    }
    struct stat st;
    if ((writing || fill) && !stat(argv[2], &st) && !S_ISREG(st.st_mode)) {fprintf(stderr, "diskbench: writes only to a regular file\n"); return 2;}
    gFd = open(argv[2], fill ? O_RDWR | O_CREAT : writing ? O_RDWR : O_RDONLY, 0600);
    if (gFd < 0) die(argv[2]);
    fcntl(gFd, F_NOCACHE, 1);
    fcntl(gFd, F_RDAHEAD, 0);
    if (reading) {
        uint32_t size = 0;
        uint64_t count = 0;
        if (ioctl(gFd, DKIOCGETBLOCKSIZE, &size) == 0 && ioctl(gFd, DKIOCGETBLOCKCOUNT, &count) == 0) gBytes = size * count;
        else if (!fstat(gFd, &st)) gBytes = (uint64_t)st.st_size;
        const double seconds = atof(argv[3]);
        phase(1, 4096, true, seconds); phase(8, 4096, true, seconds); phase(32, 4096, true, seconds);
        phase(1, 1u << 20, false, seconds); phase(4, 1u << 20, false, seconds);
        return atomic_load(&gErrors) ? 1 : 0;
    }
    gBytes = strtoull(argv[3], NULL, 0) << 20;
    gSeed = strtoull(argv[4], NULL, 0);
    if (!gBytes || (gBytes & (gBytes - 1))) {fprintf(stderr, "diskbench: MIB must be a power of two\n"); return 2;}
    if (writing) {
        gWriting = true;
        const double seconds = atof(argv[5]);
        phase(1, 16384, true, seconds); phase(8, 16384, true, seconds); phase(32, 16384, true, seconds);
        phase(1, 1u << 20, false, seconds); phase(4, 1u << 20, false, seconds);
        fcntl(gFd, F_FULLFSYNC);
        return atomic_load(&gErrors) ? 1 : 0;
    }
    if (fill && ftruncate(gFd, (off_t)gBytes)) die("size");
    const uint64_t t0 = nowNs();
    pthread_t threads[8];
    for (unsigned i = 0; i < 8; ++i) pthread_create(&threads[i], NULL, fillOrCheck, check ? &gCursor : NULL);
    for (unsigned i = 0; i < 8; ++i) pthread_join(threads[i], NULL);
    if (fill && fcntl(gFd, F_FULLFSYNC)) die("flush");
    const unsigned long long bad = atomic_load(&gErrors);
    printf("%s %llu MiB in %.2f s%s\n", what, (unsigned long long)(gBytes >> 20), (double)(nowNs() - t0) / 1e9, check ? bad ? ": BLOCKS DIFFER" : ": every block as written" : "");
    return bad ? 1 : 0;
}
