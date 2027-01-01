// SPDX-License-Identifier: BSD-2-Clause-Patent
// uke-screend: the tablet's screen the way a phone does it.
//   1. A short press of the power key turns the backlight off at once (kernel, UkeSleep.cpp); this daemon then locks the session and
//      puts macOS's display to sleep. Wi-Fi stays up, so messages still arrive. On this macOS powerd owns the display, not
//      IODisplayWrangler: its state is read with CGDisplayIsAsleep, and the user-activity notice says when to look.
//   2. With -d, after a while in the dark on battery and with nothing holding the system awake, the whole system sleeps. Wi-Fi is off
//      then. With -m it wakes by itself every so often, still dark, so that mail and messages come in, and sleeps again.
//
//   uke-screend [-d seconds] [-m seconds] [-w seconds] [-n]
//     -d  system sleep after this long in the dark (0 = never, the default)      -m  wake again after this long asleep (0 = never)
//     -w  how long such a wake lasts (45)                                        -n  only say when the system would sleep
// Build: clang -arch arm64 -mmacosx-version-min=26.0 -O2 -Wall -Wextra -o uke-screend uke-screend.c -framework IOKit -framework CoreFoundation -framework CoreGraphics
// The idea of waiting in the kernel instead of polling, and the check of power assertions, follow opd-sleepd of the OPPO Pad Mini port.
#include <CoreFoundation/CoreFoundation.h>
#include <CoreGraphics/CoreGraphics.h>
#include <IOKit/IOKitLib.h>
#include <IOKit/ps/IOPSKeys.h>
#include <IOKit/ps/IOPowerSources.h>
#include <IOKit/pwr_mgt/IOPMLib.h>
#include <dispatch/dispatch.h>
#include <dlfcn.h>
#include <errno.h>
#include <libproc.h>
#include <notify.h>
#include <pthread.h>
#include <spawn.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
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

static int run(char *const argv[]) {
    pid_t pid;
    int status = -1;
    if (posix_spawn(&pid, argv[0], NULL, NULL, argv, environ) != 0) return -1;
    while (waitpid(pid, &status, 0) < 0 && errno == EINTR) {}
    return status;
}

// Locks the session of whoever is at the screen; must run inside that session (uke-screend -L or -O).
// When OPPO OPDUnlock is installed and configured (checked by the root daemon via hasOpdUnlock()),
// the daemon passes -O so we invoke SACSwitchToLoginWindow() instead of SACLockScreenImmediate(),
// bringing up system.login.console (OPDUnlockPlugin:pin).
static int hasOpdUnlock(void) {
    struct stat st;
    return stat("/Library/Application Support/org.unixnu.OPDUnlock/vault.json", &st) == 0 &&
           stat("/Library/Security/SecurityAgentPlugins/OPDUnlockPlugin.bundle", &st) == 0 &&
           stat("/var/run/org.unixnu.opdunlock.sock", &st) == 0;
}

static int switchToLoginWindow(void) {
    // Guard: never call SACSwitchToLoginWindow() when already off-console (prevents stacked loginwindows).
    CFDictionaryRef sess = CGSessionCopyCurrentDictionary();
    if (sess) {
        CFBooleanRef onConsole = (CFBooleanRef)CFDictionaryGetValue(sess, kCGSessionOnConsoleKey);
        const int off = (onConsole && CFGetTypeID(onConsole) == CFBooleanGetTypeID() && !CFBooleanGetValue(onConsole));
        CFRelease(sess);
        if (off) return 0;
    }
    void *login = dlopen("/System/Library/PrivateFrameworks/login.framework/Versions/Current/login", RTLD_LAZY);
    if (!login) return 1;
    void (*sw)(void) = (void (*)(void))dlsym(login, "SACSwitchToLoginWindow");
    if (!sw) return 1;
    sw();
    return 0;
}

static int lockHere(void) {
    void *login = dlopen("/System/Library/PrivateFrameworks/login.framework/Versions/Current/login", RTLD_LAZY);
    if (!login) return 1;
    int (*lock)(void) = (int (*)(void))dlsym(login, "SACLockScreenImmediate");
    return lock ? lock() : 1;
}

static int getScreenOff(void) {
    int off = 0;
    size_t len = sizeof off;
    return sysctlbyname("kern.unixnu_screen_off", &off, &len, NULL, 0) == 0 ? off : 0;
}

static int consoleLoggedIn(void) {
    struct stat st;
    return stat("/dev/console", &st) == 0 && st.st_uid != 0;
}

static int procExists(const char *name);

static int windowServerReady(void) {
    static _Atomic int ready = 0;
    if (atomic_load(&ready)) return 1;
    // Wait until WindowServer + loginwindow (or a logged-in console user) are up so we never
    // call SkyLight/CGMainDisplayID during early boot before WindowServer registers its port.
    // Once ready, keep returning 1 even at the lock screen (OPDUnlock / loginwindow, uid 0)
    // so displayAsleep() stays accurate and 1 power-key press always wakes the lock screen.
    if (consoleLoggedIn() || (procExists("WindowServer") && procExists("loginwindow"))) {
        atomic_store(&ready, 1);
        return 1;
    }
    return 0;
}

static int powerdDisplayOn(void) {
    CFDictionaryRef all = NULL;
    if (IOPMCopyAssertionsByProcess(&all) != kIOReturnSuccess || !all) return -1;
    int found = 0;
    const CFIndex n = CFDictionaryGetCount(all);
    const void **pids = calloc((size_t)n + 1, sizeof *pids);
    const void **lists = calloc((size_t)n + 1, sizeof *lists);
    if (pids && lists) CFDictionaryGetKeysAndValues(all, pids, lists);
    for (CFIndex i = 0; pids && lists && i < n && !found; ++i) {
        int pid = 0;
        CFNumberGetValue(pids[i], kCFNumberIntType, &pid);
        char proc[64] = "";
        if (proc_name(pid, proc, sizeof proc) <= 0 || strcmp(proc, "powerd") != 0) continue;
        for (CFIndex k = 0; k < CFArrayGetCount(lists[i]) && !found; ++k) {
            CFDictionaryRef a = CFArrayGetValueAtIndex(lists[i], k);
            CFNumberRef level = CFDictionaryGetValue(a, kIOPMAssertionLevelKey);
            int on = 0;
            if (!level || !CFNumberGetValue(level, kCFNumberIntType, &on) || !on) continue;
            CFStringRef name = CFDictionaryGetValue(a, kIOPMAssertionNameKey);
            char text[128] = "";
            if (name && CFStringGetCString(name, text, sizeof text, kCFStringEncodingUTF8) &&
                strstr(text, "display is on")) {
                found = 1;
            }
        }
    }
    free(pids);
    free(lists);
    CFRelease(all);
    return found;
}

static int displayAsleep(void) {
    // Authoritative check via powerd's "Powerd - Prevent sleep while display is on" assertion:
    // works identically both when logged in and at loginwindow/OPDUnlock (uid 0) with zero SkyLight/TCC dependency.
    const int on = powerdDisplayOn();
    if (on >= 0) return !on;
    if (!windowServerReady()) return 0;
    const CGDirectDisplayID id = CGMainDisplayID();
    return id != kCGNullDirectDisplay && CGDisplayIsAsleep(id) != 0;
}

static uint64_t uptimeNs(void) { return clock_gettime_nsec_np(CLOCK_UPTIME_RAW); }
static _Atomic uint64_t gWakeGraceUntil;
static _Atomic uint64_t gSleepGraceUntil;
static _Atomic uint32_t gOffGen;
static _Atomic int gPowerKeyOff;
static _Atomic int gLastDisplayAsleep;
static _Atomic int gIdleOff;
static _Atomic int gActivityOn;

static void wakeMacDisplay(const char *reason);

static int procExists(const char *name) {
    pid_t pids[4096];
    const int n = proc_listallpids(pids, sizeof pids);
    for (int i = 0; i < n; ++i) {
        char comm[64] = "";
        if (proc_name(pids[i], comm, sizeof comm) > 0 && strcmp(comm, name) == 0) return 1;
    }
    return 0;
}

static int onBattery(void);

static char gSelf[PROC_PIDPATHINFO_MAXSIZE];
static void lockAndSleep(uint32_t myGen) {
    // Hold off follow() while locking & sleeping display.
    atomic_store(&gSleepGraceUntil, uptimeNs() + 6ull * NSEC_PER_SEC);
    // 200ms debounce: if the user immediately double-pressed power to wake, do nothing.
    for (int i = 0; i < 10; ++i) {
        if (atomic_load(&gOffGen) != myGen || !getScreenOff()) return;
        usleep(20000);
    }
    const int useOpd = hasOpdUnlock();
    struct stat st;
    if (stat("/dev/console", &st) == 0 && st.st_uid != 0) {   // 0: nobody is logged in (already at loginwindow)
        char uid[16], gid[16];
        snprintf(uid, sizeof uid, "%u", st.st_uid);
        snprintf(gid, sizeof gid, "%u", st.st_gid);
        // Drop privilege directly inside uke-screend (0.05 ms, zero sudo/PAM/opendirectoryd overhead).
        char *argv[] = {"/bin/launchctl", "asuser", uid, gSelf, useOpd ? "-O" : "-L", uid, gid, NULL};
        if (run(argv) != 0) say("the session would not lock", "");
        if (useOpd) {
            int sawHelper = 0;
            for (int i = 0; i < 60; ++i) {   // up to 1.2s
                if (atomic_load(&gOffGen) != myGen || !getScreenOff()) return;
                if (procExists("SecurityAgentHelper-arm64")) { sawHelper = 1; break; }
                usleep(20000);
            }
            const int settle = sawHelper ? 10 : 4;   // +200ms settle
            for (int i = 0; i < settle; ++i) {
                if (atomic_load(&gOffGen) != myGen || !getScreenOff()) return;
                usleep(20000);
            }
        }
    }
    // Keep CGDisplay warm while hardware backlight (0 mW) & touch SPI (0% CPU) are OFF:
    // waking within 15 min on battery / 30 min on AC is sub-millisecond (~0.6ms) with ZERO
    // WindowServer CGSDisplayWillReconfigure stutter. After that, sleep CGDisplay cleanly.
    const int warmTicks = onBattery() ? 9000 : 18000;   // 15 min battery, 30 min AC (100ms/tick)
    for (int i = 0; i < warmTicks; ++i) {
        if (atomic_load(&gOffGen) != myGen || !getScreenOff()) return;
        usleep(100000);
    }
    if (displayAsleep()) {
        atomic_store(&gLastDisplayAsleep, 1);
        return;
    }
    atomic_store(&gSleepGraceUntil, uptimeNs() + 4ull * NSEC_PER_SEC);
    char *argv[] = {"/usr/bin/pmset", "displaysleepnow", NULL};
    if (run(argv) != 0) say("the display would not sleep", "");
    // If user pressed power while pmset displaysleepnow was spawning, silently nudge powerd back awake.
    if (atomic_load(&gOffGen) != myGen || !getScreenOff()) {
        if (atomic_load(&gOffGen) != myGen) {
            static IOPMAssertionID cancelId = 0;
            IOPMAssertionDeclareUserActivity(CFSTR("uke-screend: cancel displaysleep"), kIOPMUserActiveLocal, &cancelId);
        }
        return;
    }
    for (int i = 0; i < 40; ++i) {
        if (atomic_load(&gOffGen) != myGen || !getScreenOff()) return;
        if (displayAsleep()) {
            atomic_store(&gLastDisplayAsleep, 1);
            break;
        }
        usleep(25000);
    }
    atomic_store(&gSleepGraceUntil, uptimeNs() + 500ull * NSEC_PER_MSEC);
}

// macOS turned its display off (idle or lock-screen timeout) or on (activity) by itself: the kernel's state follows.
// Runs on one serial queue.
static int gActivity, gDisplayStatus;
static dispatch_queue_t gQueue;
static void follow(void) {
    static int waiting;
    uint64_t active = 1;
    notify_get_state(gActivity, &active);
    const int asleep = displayAsleep();
    const int wasAsleep = atomic_exchange(&gLastDisplayAsleep, asleep);
    int off = 0;
    size_t len = sizeof off;
    if (sysctlbyname("kern.unixnu_screen_off", &off, &len, NULL, 0) != 0) return;
    const uint64_t now = uptimeNs();
    const int inWakeGrace = now < atomic_load(&gWakeGraceUntil);
    const int inSleepGrace = now < atomic_load(&gSleepGraceUntil);
    if (asleep && !off && !inWakeGrace) {
        atomic_store(&gPowerKeyOff, 0);
        atomic_store(&gIdleOff, 1);
        setInt("kern.unixnu_screen_off", 1);
        say("off", "macOS, idle");
    } else if (!asleep && wasAsleep && off && !inSleepGrace && !atomic_load(&gPowerKeyOff)) {
        // Only auto-wake backlight for idle-blanked screen (e.g. external keyboard/mouse).
        // When explicitly turned off via the power button (gPowerKeyOff=1), NEVER self-wake on
        // spurious CGDisplay/OPDUnlock/Chrome power assertions!
        atomic_store(&gActivityOn, 1);
        setInt("kern.unixnu_screen_off", 0);
        say("on", "macOS, activity");
    }
    if (!active && !asleep && !waiting) {
        waiting = 1;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), gQueue, ^{ waiting = 0; follow(); });
    }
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

static void wakeMacDisplay(const char *reason) {
    static IOPMAssertionID wakeId = 0;
    atomic_store(&gPowerKeyOff, 0);
    atomic_fetch_add(&gOffGen, 1u);
    atomic_store(&gSleepGraceUntil, 0);
    atomic_store(&gWakeGraceUntil, uptimeNs() + 5ull * NSEC_PER_SEC);
    IOPMAssertionDeclareUserActivity(CFSTR("uke-screend: power key"), kIOPMUserActiveLocal, &wakeId);
    // Only touch SkyLight/CGEvent once WindowServer is ready (works both logged-in and at lock screen).
    if (windowServerReady()) {
        if (consoleLoggedIn()) {
            CGEventRef ev = CGEventCreate(NULL);
            if (ev) {
                CGPoint pt = CGEventGetLocation(ev);
                CFRelease(ev);
                CGEventRef move = CGEventCreateMouseEvent(NULL, kCGEventMouseMoved, pt, kCGMouseButtonLeft);
                if (move) {
                    CGEventPost(kCGHIDEventTap, move);
                    CFRelease(move);
                }
            }
        }
        for (int i = 0; i < 20 && displayAsleep(); ++i) {
            usleep(10000);
            if (getScreenOff()) break;
            IOPMAssertionDeclareUserActivity(CFSTR("uke-screend: power key"), kIOPMUserActiveLocal, &wakeId);
        }
    }
    say("on", reason);
    atomic_store(&gLastDisplayAsleep, displayAsleep());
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
            if (state & 1u) {
                if (atomic_exchange(&gIdleOff, 0)) {
                    // follow() synced screen_off=1 after macOS idle display sleep: do not re-lock or wake.
                    continue;
                }
                if (!displayAsleep()) {   // normal power-key off while display was lit
                    atomic_store(&gPowerKeyOff, 1);
                    say("off", "power key");
                    const uint32_t myGen = atomic_fetch_add(&gOffGen, 1u) + 1u;
                    // Run lockAndSleep asynchronously off gQueue so both watch() and follow() stay responsive!
                    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ lockAndSleep(myGen); });
                } else {
                    // Display was already asleep while screen_off had lagged at 0:
                    // the user pressed power to WAKE a dark screen, not keep it dark.
                    setInt("kern.unixnu_screen_off", 0);
                    wakeMacDisplay("power key (display was asleep)");
                    screenWait(~0u, 1, &state);
                }
            }
            continue;
        }
        for (uint32_t wait = gDeep; state == was;) {
            if (screenWait(was, wait * 1000u, &state) != 0 && errno != EINTR) { perror("screen_wait"); exit(1); }
            if (state != was) {
                if (atomic_exchange(&gActivityOn, 0)) break;
                // The kernel already lit the backlight and told the root domain; wake powerd/WindowServer too.
                wakeMacDisplay("power key");
                break;
            }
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
    if ((argc == 2 || argc == 4) && (strcmp(argv[1], "-L") == 0 || strcmp(argv[1], "-O") == 0)) {
        if (argc == 4) {
            const gid_t g = (gid_t)strtoul(argv[3], NULL, 10);
            const uid_t u = (uid_t)strtoul(argv[2], NULL, 10);
            if (setgid(g) != 0 || setuid(u) != 0) return 1;
        }
        return strcmp(argv[1], "-O") == 0 ? switchToLoginWindow() : lockHere();
    }
    if (proc_pidpath(getpid(), gSelf, sizeof gSelf) <= 0) return 1;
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
    atomic_store(&gWakeGraceUntil, uptimeNs() + 10ull * NSEC_PER_SEC);
    if (setInt("kern.unixnu_screen_mode", 1) != 0) { perror("kern.unixnu_screen_mode"); sleep(30); return 1; }
    gQueue = dispatch_queue_create("org.unixnu.uke-screend", DISPATCH_QUEUE_SERIAL);
    if (notify_register_dispatch("com.apple.system.powermanagement.useractivity2", &gActivity, gQueue, ^(int token) { (void)token; follow(); }) !=
        NOTIFY_STATUS_OK) {
        fprintf(stderr, "no notices about user activity\n");
        setInt("kern.unixnu_screen_mode", 0);
        sleep(30);
        return 1;
    }
    (void)notify_register_dispatch("com.apple.iokit.hid.displayStatus", &gDisplayStatus, gQueue, ^(int token) { (void)token; follow(); });
    // Lightweight 2s reconcile timer so lock-screen 30s display sleep is always synced to kern.unixnu_screen_off.
    dispatch_source_t poll = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, gQueue);
    dispatch_source_set_timer(poll, dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), 2 * NSEC_PER_SEC, 500 * NSEC_PER_MSEC);
    dispatch_source_set_event_handler(poll, ^{ follow(); });
    dispatch_resume(poll);
    pthread_t t;
    if (pthread_create(&t, NULL, watch, NULL) != 0) return 1;
    say("started", gDeep ? "screen off, later system sleep" : "screen off only");
    dispatch_main();
}
