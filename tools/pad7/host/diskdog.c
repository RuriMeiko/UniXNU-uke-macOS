// SPDX-License-Identifier: BSD-2-Clause-Patent
// Guard for tests of the disk driver: while it runs, a disk that stops answering restarts the machine at once, which brings back the
// settings of the boot arguments. Nothing is written or flushed on that way out, so what the disk had not stored yet is lost.
//   cc -O2 -Wall -Wextra -o diskdog diskdog.c
//   sudo diskdog DEVICE LIMIT_S SECONDS [dry]   reads one block of DEVICE past the cache four times a second; no answer for LIMIT_S
//                                               seconds: restart; ends by itself after SECONDS. "dry" only says that it would restart
// The way out uses only this program's own pages, which every round touches so that they stay in memory (code cannot be wired), and system
// calls made in place, since nothing could be paged in from a disk that hangs.
#include <errno.h>
#include <fcntl.h>
#include <mach-o/getsect.h>
#include <mach-o/ldsyms.h>
#include <mach/mach_time.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/reboot.h>
#include <sys/syscall.h>
#include <unistd.h>

static _Alignas(16384) uint8_t gBlock[16384];
static atomic_ullong gAnswered;
static int gFd;
static uint64_t gLast;

static inline long call(long number, long a, long b, long c) {
    register long x16 __asm__("x16") = number, x0 __asm__("x0") = a, x1 __asm__("x1") = b, x2 __asm__("x2") = c;
    __asm__ volatile("svc #0x80" : "+r"(x0), "+r"(x1) : "r"(x16), "r"(x2) : "cc", "memory", "x3", "x4", "x5", "x6", "x7", "x17");
    return x0;
}
static inline uint64_t rate(void) {uint64_t f; __asm__ volatile("mrs %0, cntfrq_el0" : "=r"(f)); return f;}

static void *ask(void *unused) {
    (void)unused;
    uint64_t at = 1;
    for (;;) {
        at = at * 6364136223846793005ull + 1442695040888963407ull;
        if (pread(gFd, gBlock, 4096, (off_t)((at >> 20) % (gLast / 4096) * 4096)) == 4096) atomic_store(&gAnswered, mach_absolute_time());
        usleep(250000);
    }
    return NULL;
}

int main(int argc, char **argv) {
    if (argc < 4) {fprintf(stderr, "usage: diskdog DEVICE LIMIT_S SECONDS [dry]\n"); return 2;}
    const uint64_t limit = (uint64_t)atoi(argv[2]) * rate(), end = mach_absolute_time() + (uint64_t)atoi(argv[3]) * rate();
    const int dry = argc > 4 && !strcmp(argv[4], "dry");
    if (!limit) return 2;
    if (geteuid()) {fprintf(stderr, "diskdog: must run as root\n"); return 2;}
    gFd = open(argv[1], O_RDONLY);
    if (gFd < 0) {perror(argv[1]); return 2;}
    fcntl(gFd, F_NOCACHE, 1);
    const off_t size = lseek(gFd, 0, SEEK_END);
    gLast = size > 1 << 20 ? (uint64_t)size : 1ull << 30;
    unsigned long bytes = 0;
    uint8_t *text = getsegmentdata(&_mh_execute_header, "__TEXT", &bytes);
    if (!text || mlock(gBlock, sizeof gBlock)) {perror("diskdog: wiring"); return 2;}
    atomic_store(&gAnswered, mach_absolute_time());
    pthread_t thread;
    if (pthread_create(&thread, NULL, ask, NULL)) return 2;
    printf("diskdog: watching\n"); fflush(stdout);
    while (mach_absolute_time() < end) {
        for (unsigned long i = 0; i < bytes; i += 4096) (void)*(volatile uint8_t *)(text + i);
        const uint64_t seen = atomic_load(&gAnswered), now = mach_absolute_time();
        if (now > seen && now - seen > limit) {
            if (dry) {call(SYS_write, 1, (long)"diskdog: would restart\n", 23); _exit(3);}
            call(SYS_reboot, RB_QUICK | RB_NOSYNC, 0, 0);
        }
        call(-90, (long)(now + rate() / 5), 0, 0);   // mach_wait_until
    }
    printf("diskdog: the disk answered all the time\n");
    return 0;
}
