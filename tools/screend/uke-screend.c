// SPDX-License-Identifier: BSD-2-Clause-Patent
// uke-screend: the tablet's screen the way a phone does it.
//   1. A short press of the power key turns the screen off at once (kernel, UkeSleep.cpp); this daemon then puts macOS's display to
//      sleep, which also locks the session. Wi-Fi stays up, so messages still arrive.
//   2. With -d, after a while in the dark on battery and with nothing holding the system awake, the whole system sleeps. Wi-Fi is off
//      then. With -m it wakes by itself every so often, still dark, so that mail and messages come in, and sleeps again.
//
//   uke-screend [-d seconds] [-m seconds] [-w seconds] [-n]
//     -d  system sleep after this long in the dark (0 = never, the default)      -m  wake again after this long asleep (0 = never)
//     -w  how long such a wake lasts (45)                                        -n  only say when the system would sleep
// The idea of waiting in the kernel instead of polling, and the check of power assertions, follow opd-sleepd of the OPPO Pad Mini port.
#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOKitLib.h>
#include <IOKit/IOMessage.h>
#include <IOKit/ps/IOPSKeys.h>
#include <IOKit/ps/IOPowerSources.h>
#include <IOKit/pwr_mgt/IOPMLib.h>
#include <errno.h>
#include <libproc.h>
#include <mach/mach_error.h>
#include <pthread.h>
#include <spawn.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/sysctl.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

extern char **environ;

static void say(const char *what, const char *detail) {
    static char last[320];
    static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
    char line[320], at[32];
    snprintf(line, sizeof line, "%s%s%s", what, *detail ? ": " : "", detail);
    pthread_mutex_lock(&lock);
    if (strcmp(line, last) != 0) {   // the log only gets changes
        strlcpy(last, line, sizeof last);
        const time_t now = time(NULL);
        struct tm tm;
        strftime(at, sizeof at, "%m-%d %H:%M:%S", localtime_r(&now, &tm));
        printf("%s %s\n", at, line);
        fflush(stdout);
        if (ftello(stdout) > 512 * 1024) { rewind(stdout); (void)ftruncate(fileno(stdout), 0); }
    }
    pthread_mutex_unlock(&lock);
}

static int setInt(const char *name, int value) { return sysctlbyname(name, NULL, NULL, &value, sizeof value); }

// *now is the screen's state (bit 0 = off) after waiting up to ms (0 = for ever) for another one than `seen`.
static int screenWait(uint32_t seen, uint32_t ms, uint32_t *now) {
    uint32_t ask[2] = {seen, ms};
    size_t len = sizeof *now;
    return sysctlbyname("kern.unixnu_screen_wait", now, &len, ask, sizeof ask);
}

static void displaySleep(void) {
    io_service_t w = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IODisplayWrangler"));
    if (!w) { say("no display service", ""); return; }
    const kern_return_t rc = IORegistryEntrySetCFProperty(w, CFSTR("IORequestIdle"), kCFBooleanTrue);
    if (rc != KERN_SUCCESS) say("the display would not sleep", mach_error_string(rc));
    IOObjectRelease(w);
}

// macOS turned its display off (idle) or on (activity) by itself: the kernel's state follows.
static void displayChanged(void *context, io_service_t service, natural_t type, void *argument) {
    (void)context; (void)service; (void)argument;
    if (type == kIOMessageDeviceWillPowerOff) { setInt("kern.unixnu_screen_off", 1); say("display off", ""); }
    else if (type == kIOMessageDeviceHasPoweredOn) { setInt("kern.unixnu_screen_off", 0); say("display on", ""); }
}

static int onBattery(void) {
    CFTypeRef info = IOPSCopyPowerSourcesInfo();
    if (!info) return 0;
    CFStringRef type = IOPSGetProvidingPowerSourceType(info);
    const int battery = type && CFEqual(type, CFSTR(kIOPMBatteryPowerKey));
    CFRelease(info);
    return battery;
}

// The first process that needs the system awake; 0 = nobody. powerd's own assertion for a lit display does not count.
static int busy(char *who, size_t size) {
    CFDictionaryRef all = NULL;
    if (IOPMCopyAssertionsByProcess(&all) != kIOReturnSuccess) { strlcpy(who, "no answer from powerd", size); return 1; }
    if (!all) return 0;
    int found = 0;
    const CFIndex n = CFDictionaryGetCount(all);
    const void **pids = calloc((size_t)n + 1, sizeof *pids), **lists = calloc((size_t)n + 1, sizeof *lists);
    if (pids && lists) CFDictionaryGetKeysAndValues(all, pids, lists);
    for (CFIndex i = 0; pids && lists && i < n && !found; ++i) {
        int pid = 0;
        CFNumberGetValue(pids[i], kCFNumberIntType, &pid);
        for (CFIndex k = 0; k < CFArrayGetCount(lists[i]) && !found; ++k) {
            CFDictionaryRef a = CFArrayGetValueAtIndex(lists[i], k);
            CFStringRef type = CFDictionaryGetValue(a, kIOPMAssertionTypeKey), name = CFDictionaryGetValue(a, kIOPMAssertionNameKey);
            CFNumberRef level = CFDictionaryGetValue(a, kIOPMAssertionLevelKey);
            int on = 0;
            if (level) CFNumberGetValue(level, kCFNumberIntType, &on);
            if (!type || !on) continue;
            if (!CFEqual(type, CFSTR("PreventUserIdleSystemSleep")) && !CFEqual(type, CFSTR("NoIdleSleepAssertion")) &&
                !CFEqual(type, CFSTR("PreventSystemSleep"))) continue;
            char proc[64] = "?", text[128] = "";
            proc_name(pid, proc, sizeof proc);
            if (name) CFStringGetCString(name, text, sizeof text, kCFStringEncodingUTF8);
            if (strcmp(proc, "powerd") == 0 && strstr(text, "display is on")) continue;
            snprintf(who, size, "%s (%d) %s", proc, pid, text);
            found = 1;
        }
    }
    free(pids);
    free(lists);
    CFRelease(all);
    return found;
}

// The debugging cable is a network, not a charger, and somebody is working on the tablet then.
static int remoteSession(void) {
    int pids[4096];
    const int n = proc_listallpids(pids, sizeof pids);
    for (int i = 0; i < n; ++i) {
        char name[64] = "";
        if (proc_name(pids[i], name, sizeof name) > 0 && strcmp(name, "sshd-session") == 0) return 1;
    }
    return 0;
}

static int run(char *const argv[]) {
    pid_t pid;
    int status = -1;
    if (posix_spawn(&pid, argv[0], NULL, NULL, argv, environ) != 0) return -1;
    while (waitpid(pid, &status, 0) < 0 && errno == EINTR) {}
    return status;
}
// System sleep is off for the whole system (setup.sh) except while this daemon asks for it.
static void allowSleep(int yes) {
    char *argv[] = {"/usr/bin/pmset", "-a", "disablesleep", yes ? "0" : "1", NULL};
    if (run(argv) != 0) say("pmset disablesleep failed", yes ? "0" : "1");
}

static uint32_t gDeep, gMaintenance, gWindow = 45;
static int gDry;

static uint64_t entries(void) {   // how many system sleeps really happened
    char text[256] = "";
    size_t len = sizeof text - 1;
    if (sysctlbyname("kern.unixnu_sleep_stats", text, &len, NULL, 0) != 0) return 0;
    const char *e = strstr(text, "entries=");
    return e ? strtoull(e + 8, NULL, 10) : 0;
}

// Asks for system sleep and waits until it is over. 0 = the system slept.
static int systemSleep(io_connect_t pm) {
    char text[256] = "";
    size_t len = sizeof text - 1;
    const uint64_t before = entries();
    setInt("kern.unixnu_sleep_wake_after", (int)gMaintenance);
    allowSleep(1);
    const IOReturn rc = IOPMSleepSystem(pm);
    if (rc != kIOReturnSuccess) { snprintf(text, sizeof text, "0x%x", rc); say("sleep refused", text); allowSleep(0); return -1; }
    // The call returns before the system is down; this clock stands still while it sleeps.
    for (int i = 0; i < 60 && entries() == before; ++i) sleep(1);
    allowSleep(0);
    if (entries() == before) { say("the system did not sleep within a minute", ""); return -1; }
    sysctlbyname("kern.unixnu_sleep_stats", text, &len, NULL, 0);
    say("slept", text);
    return 0;
}

static void *watch(void *unused) {
    (void)unused;
    io_connect_t pm = IOPMFindPowerManagement(MACH_PORT_NULL);
    uint32_t state = 0;
    if (screenWait(~0u, 1, &state) != 0) { perror("kern.unixnu_screen_wait"); exit(1); }
    for (;;) {
        const uint32_t was = state;
        if (!(state & 1u)) {   // lit
            if (screenWait(was, 0, &state) != 0) { if (errno == EINTR) continue; perror("screen_wait"); exit(1); }
            if (state & 1u) displaySleep();   // by the key, or already asleep: then this changes nothing
            continue;
        }
        for (uint32_t wait = gDeep; state == was;) {
            if (screenWait(was, wait * 1000u, &state) != 0 && errno != EINTR) { perror("screen_wait"); exit(1); }
            if (state != was) break;
            char who[256];
            wait = 30;
            if (!onBattery()) { say("stays awake", "external power"); continue; }
            if (busy(who, sizeof who)) { say("stays awake", who); continue; }
            if (remoteSession()) { say("stays awake", "somebody is logged in over the network"); continue; }
            if (gDry) { say("would sleep now", ""); continue; }
            say("system sleep", "");
            wait = systemSleep(pm) == 0 ? gWindow : 300;
        }
    }
    return NULL;
}

int main(int argc, char **argv) {
    int c;
    while ((c = getopt(argc, argv, "d:m:w:n")) != -1) {
        if (c == 'd') gDeep = (uint32_t)atoi(optarg);
        else if (c == 'm') gMaintenance = (uint32_t)atoi(optarg);
        else if (c == 'w') gWindow = (uint32_t)atoi(optarg);
        else if (c == 'n') gDry = 1;
        else return 2;
    }
    if (gDeep && gDeep < 10) gDeep = 10;
    if (gDeep > 86400) gDeep = 86400;
    if (gMaintenance && gMaintenance < 10) gMaintenance = 10;
    if (gMaintenance > 86400) gMaintenance = 86400;
    if (gWindow < 10 || gWindow > 3600) gWindow = 45;
    if (setInt("kern.unixnu_screen_mode", 1) != 0) { perror("kern.unixnu_screen_mode"); sleep(30); return 1; }
    IONotificationPortRef port = IONotificationPortCreate(kIOMainPortDefault);
    io_service_t w = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IODisplayWrangler"));
    io_object_t note = IO_OBJECT_NULL;
    if (!w || IOServiceAddInterestNotification(port, w, kIOGeneralInterest, displayChanged, NULL, &note) != KERN_SUCCESS) {
        fprintf(stderr, "no notices about the display\n");
        setInt("kern.unixnu_screen_mode", 0);
        sleep(30);
        return 1;
    }
    CFRunLoopAddSource(CFRunLoopGetCurrent(), IONotificationPortGetRunLoopSource(port), kCFRunLoopDefaultMode);
    pthread_t t;
    if (pthread_create(&t, NULL, watch, NULL) != 0) return 1;
    say("started", gDeep ? "screen off, later system sleep" : "screen off only");
    CFRunLoopRun();
    return 0;
}
