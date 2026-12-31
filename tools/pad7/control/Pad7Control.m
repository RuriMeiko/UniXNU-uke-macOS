// SPDX-License-Identifier: BSD-2-Clause-Patent
// Pad7Control: lightweight native macOS menu bar Control Center tailored for Xiaomi Pad 7 (SM7675).
// Shows live SoC/GPU temperature, refresh rate, and battery; controls performance mode, display ICC/CCT,
// speaker tuning, static wallpaper toggle, instant screen lock, and confirmed Fastboot reboot (for flashing or switching to Android
// slot A). Performance mode and color temperature are files of this user that pad7-perfd (root) reads: no password is asked for.
//
// Build on macOS: see tools/pad7/control/build.sh
#import <Cocoa/Cocoa.h>
#include <CoreAudio/CoreAudio.h>
#include <dlfcn.h>
#include <sys/sysctl.h>

static NSString *const kPerfStatePath = @"/tmp/pad7_perf_state.json";
static NSString *const kModeFilePath  = @"/var/db/pad7-tune/perf-mode";
static NSString *const kTuneToolPath  = @"/usr/local/bin/pad7-tune.sh";
static NSString *const kCctFilePath   = @"/var/db/pad7-tune/cct";
static NSString *const kAutoBrightPath= @"/var/db/pad7-tune/auto-brightness";
static NSString *const kIccToolPath   = @"/usr/local/bin/pad7-set-icc";
static NSString *const kWallToolPath  = @"/usr/local/bin/pad7-wallpaper";

// The tuning of ShengAudio.driver, its device property 'udax' (hal/ShengAudioPlugIn.c), in the order of the menu.
static NSString *const kSoundNames[] = {@"dynamic", @"movie", @"music", @"voice", @"off"};
enum {kSounds = sizeof kSoundNames / sizeof kSoundNames[0]};
static AudioObjectID speakerDevice(void) {
    const AudioObjectPropertyAddress a = {kAudioHardwarePropertyTranslateUIDToDevice, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain};
    CFStringRef uid = CFSTR("ShengAudioDevice");
    AudioObjectID device = kAudioObjectUnknown;
    UInt32 size = sizeof device;
    return AudioObjectGetPropertyData(kAudioObjectSystemObject, &a, sizeof uid, &uid, &size, &device) ? kAudioObjectUnknown : device;
}
static const AudioObjectPropertyAddress kSoundProperty = {'udax', kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain};

static NSString *readSysctlString(const char *name) {
    char buf[256] = {0};
    size_t len = sizeof buf - 1;
    if (sysctlbyname(name, buf, &len, NULL, 0) != 0) return nil;
    return [NSString stringWithUTF8String:buf];
}

static int readSysctlInt(const char *name, int fallback) {
    int v = fallback;
    size_t len = sizeof v;
    return sysctlbyname(name, &v, &len, NULL, 0) == 0 ? v : fallback;
}

@interface Pad7ControlDelegate : NSObject <NSApplicationDelegate, NSMenuDelegate>
@property (strong) NSStatusItem *statusItem;
@property (strong) NSMenuItem *telemetryItem;
@property (strong) NSMenuItem *modeAutoItem;
@property (strong) NSMenuItem *modeCoolItem;
@property (strong) NSMenuItem *modeBalItem;
@property (strong) NSMenuItem *modeMaxItem;
@property (strong) NSMenuItem *autoBrightItem;
@property (strong) NSMenuItem *trueToneItem;
@property (strong) NSArray<NSMenuItem *> *soundItems;
@property (strong) NSTimer *timer;
@end

@implementation Pad7ControlDelegate

- (void)applicationDidFinishLaunching:(NSNotification *)notification {
    (void)notification;
    self.statusItem = [[NSStatusBar systemStatusBar] statusItemWithLength:NSVariableStatusItemLength];
    self.statusItem.button.title = @"Pad7";

    NSMenu *menu = [[NSMenu alloc] initWithTitle:@"Xiaomi Pad 7"];
    menu.delegate = self;
    menu.autoenablesItems = NO;
    self.telemetryItem = [[NSMenuItem alloc] initWithTitle:@"Đang đọc cảm biến..." action:nil keyEquivalent:@""];
    self.telemetryItem.enabled = NO;
    [menu addItem:self.telemetryItem];
    [menu addItem:[NSMenuItem separatorItem]];

    // Performance modes
    NSMenuItem *perfHeader = [[NSMenuItem alloc] initWithTitle:@"Chế độ hiệu năng & tần số quét" action:nil keyEquivalent:@""];
    perfHeader.enabled = NO;
    [menu addItem:perfHeader];

    self.modeAutoItem = [self addItem:menu title:@"  Tự động (Auto 120/144 Hz theo nhiệt)" action:@selector(setModeAuto:)];
    self.modeCoolItem = [self addItem:menu title:@"  Mát máy (120 Hz, tiết kiệm pin)" action:@selector(setModeCool:)];
    self.modeBalItem  = [self addItem:menu title:@"  Cân bằng (120 Hz, mượt hằng ngày)" action:@selector(setModeBalanced:)];
    self.modeMaxItem  = [self addItem:menu title:@"  Tối đa (144 Hz)" action:@selector(setModeMax:)];
    [menu addItem:[NSMenuItem separatorItem]];

    // Display color & eye comfort
    NSMenuItem *colorHeader = [[NSMenuItem alloc] initWithTitle:@"Màn hình, Độ sáng tự động & Màu" action:nil keyEquivalent:@""];
    colorHeader.enabled = NO;
    [menu addItem:colorHeader];
    self.autoBrightItem = [self addItem:menu title:@"  Độ sáng tự động (ALS)" action:@selector(toggleAutoBright:)];
    self.trueToneItem   = [self addItem:menu title:@"  True Tone tự động (theo ánh sáng phòng)" action:@selector(setCctAuto:)];
    [self addItem:menu title:@"  Tấm nền Tianma (0a)" action:@selector(setColorTianma:)];
    [self addItem:menu title:@"  Tấm nền CSOT (0b)" action:@selector(setColorCsot:)];
    [self addItem:menu title:@"  Display P3 mặc định của Apple" action:@selector(setColorP3:)];
    [self addItem:menu title:@"  Ánh sáng ấm ban đêm (5000K)" action:@selector(setCctWarm:)];
    [self addItem:menu title:@"  Ánh sáng tiêu chuẩn (6500K / Tắt lọc)" action:@selector(setCctNeutral:)];
    [menu addItem:[NSMenuItem separatorItem]];

    // Speaker tuning
    NSMenuItem *soundHeader = [[NSMenuItem alloc] initWithTitle:@"Âm thanh loa (tinh chỉnh của Xiaomi)" action:nil keyEquivalent:@""];
    soundHeader.enabled = NO;
    [menu addItem:soundHeader];
    NSString *const soundTitles[] = {@"  Tự động", @"  Phim", @"  Nhạc", @"  Giọng nói", @"  Tắt tinh chỉnh"};
    NSMutableArray *sounds = [NSMutableArray array];
    for (int i = 0; i < kSounds; ++i) {
        NSMenuItem *item = [self addItem:menu title:soundTitles[i] action:@selector(setSound:)];
        item.tag = i;
        [sounds addObject:item];
    }
    self.soundItems = sounds;
    [menu addItem:[NSMenuItem separatorItem]];

    // Cooling & RAM helpers
    [self addItem:menu title:@"Dùng hình nền tĩnh (giảm nóng CPU)" action:@selector(pauseWallpaper:)];
    [self addItem:menu title:@"Bật lại hình nền động" action:@selector(resumeWallpaper:)];
    [self addItem:menu title:@"Áp dụng tối ưu RAM 8 GB" action:@selector(applyLean8GB:)];
    [menu addItem:[NSMenuItem separatorItem]];

    // Power & dual-boot actions
    [self addItem:menu title:@"Khóa & Tắt màn hình ngay" action:@selector(lockAndBlank:)];
    [self addItem:menu title:@"Khởi động lại vào Fastboot (đổi Android / nạp)" action:@selector(rebootFastboot:)];
    [menu addItem:[NSMenuItem separatorItem]];
    [self addItem:menu title:@"Thoát Pad 7 Control Center" action:@selector(quitApp:)];

    self.statusItem.menu = menu;
    [self refreshTelemetry];
    self.timer = [NSTimer scheduledTimerWithTimeInterval:5.0 target:self selector:@selector(refreshTelemetry) userInfo:nil repeats:YES];
    self.timer.tolerance = 2.0;
}

- (NSMenuItem *)addItem:(NSMenu *)menu title:(NSString *)title action:(SEL)sel {
    NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:title action:sel keyEquivalent:@""];
    item.target = self;
    [menu addItem:item];
    return item;
}

// What needs root goes to pad7-tune.sh: without a password where control/install.sh allowed it (/etc/sudoers.d/pad7-control),
// otherwise macOS asks for one.
- (void)runTuneArgs:(NSArray<NSString *> *)args {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSTask *fast = [[NSTask alloc] init];
        fast.executableURL = [NSURL fileURLWithPath:@"/usr/bin/sudo"];
        fast.arguments = [@[@"-n", kTuneToolPath] arrayByAddingObjectsFromArray:args];
        NSError *err = nil;
        BOOL ok = NO;
        if ([fast launchAndReturnError:&err]) {
            [fast waitUntilExit];
            ok = (fast.terminationStatus == 0);
        }
        if (!ok) {
            NSMutableString *cmd = [NSMutableString stringWithFormat:@"'%@'", kTuneToolPath];
            for (NSString *a in args) [cmd appendFormat:@" '%@'", a];
            NSString *escaped = [[cmd stringByReplacingOccurrencesOfString:@"\\" withString:@"\\\\"]
                                      stringByReplacingOccurrencesOfString:@"\"" withString:@"\\\""];
            NSTask *ask = [[NSTask alloc] init];
            ask.executableURL = [NSURL fileURLWithPath:@"/usr/bin/osascript"];
            ask.arguments = @[@"-e", [NSString stringWithFormat:@"do shell script \"%@\" with administrator privileges", escaped]];
            if ([ask launchAndReturnError:&err]) [ask waitUntilExit];
        }
        dispatch_async(dispatch_get_main_queue(), ^{ [self refreshTelemetry]; });
    });
}
- (void)runShell:(NSString *)cmd {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSTask *task = [[NSTask alloc] init];
        task.executableURL = [NSURL fileURLWithPath:@"/bin/sh"];
        task.arguments = @[@"-c", cmd];
        NSError *err = nil;
        if ([task launchAndReturnError:&err]) [task waitUntilExit];
        dispatch_async(dispatch_get_main_queue(), ^{ [self refreshTelemetry]; });
    });
}

// In place: the file is this user's, its directory is not. pad7-perfd looks at it every two seconds. NO: not writable, ask the tool.
- (BOOL)write:(NSString *)text to:(NSString *)path {
    return [text writeToFile:path atomically:NO encoding:NSUTF8StringEncoding error:NULL];
}
- (void)applyMode:(NSString *)mode {
    if (![self write:[mode stringByAppendingString:@"\n"] to:kModeFilePath]) [self runTuneArgs:@[@"mode", mode]];
    [self performSelector:@selector(refreshTelemetry) withObject:nil afterDelay:2.5];
}
- (void)applyCct:(NSString *)kelvin {
    if (![self write:[kelvin stringByAppendingString:@"\n"] to:kCctFilePath]) [self runTuneArgs:@[@"cct", kelvin]];
}

- (void)setModeAuto:(id)sender     { (void)sender; [self applyMode:@"auto"]; }
- (void)setModeCool:(id)sender     { (void)sender; [self applyMode:@"cool"]; }
- (void)setModeBalanced:(id)sender { (void)sender; [self applyMode:@"balanced"]; }
- (void)setModeMax:(id)sender      { (void)sender; [self applyMode:@"max"]; }

- (void)setColorTianma:(id)sender {
    (void)sender;
    [self runShell:[NSString stringWithFormat:@"'%@' set '/Library/ColorSync/Profiles/XiaomiPad7-Tianma-0a.icc'", kIccToolPath]];
}
- (void)setColorCsot:(id)sender {
    (void)sender;
    [self runShell:[NSString stringWithFormat:@"'%@' set '/Library/ColorSync/Profiles/XiaomiPad7-CSOT-0b.icc'", kIccToolPath]];
}
- (void)setColorP3:(id)sender {
    (void)sender;
    [self runShell:[NSString stringWithFormat:@"'%@' set '/System/Library/ColorSync/Profiles/Display P3.icc'", kIccToolPath]];
}
- (void)setCctAuto:(id)sender    { (void)sender; [self applyCct:@"auto"]; [self refreshTelemetry]; }
- (void)setCctWarm:(id)sender    { (void)sender; [self applyCct:@"5000"]; [self refreshTelemetry]; }
- (void)setCctNeutral:(id)sender { (void)sender; [self applyCct:@"0"]; [self refreshTelemetry]; }

- (void)toggleAutoBright:(id)sender {
    (void)sender;
    NSString *cur = [NSString stringWithContentsOfFile:kAutoBrightPath encoding:NSUTF8StringEncoding error:nil];
    BOOL on = !cur || [cur intValue] != 0;
    NSString *next = on ? @"0\n" : @"1\n";
    if (![self write:next to:kAutoBrightPath]) {
        [self runShell:[NSString stringWithFormat:@"printf '%s' | sudo -n tee '%@' >/dev/null", on ? "0\\n" : "1\\n", kAutoBrightPath]];
    }
    [self refreshTelemetry];
}

- (void)setSound:(NSMenuItem *)sender {
    CFStringRef name = (__bridge CFStringRef)kSoundNames[sender.tag];
    const OSStatus r = AudioObjectSetPropertyData(speakerDevice(), &kSoundProperty, 0, NULL, sizeof name, &name);
    if (r) NSLog(@"Pad7Control: the speaker refused %@ (%d)", kSoundNames[sender.tag], (int)r);
    [self refreshSound];
}
- (void)refreshSound {
    CFStringRef now = NULL;
    UInt32 size = sizeof now;
    const AudioObjectID device = speakerDevice();
    if (!device || AudioObjectGetPropertyData(device, &kSoundProperty, 0, NULL, &size, &now)) now = NULL;
    for (NSMenuItem *item in self.soundItems) {
        item.enabled = now != NULL;
        item.state = now && [kSoundNames[item.tag] isEqualToString:(__bridge NSString *)now] ? NSControlStateValueOn : NSControlStateValueOff;
    }
    if (now) CFRelease(now);
}
// The menu is about to be shown: only then is the sound asked for, and the text brought up to date.
- (void)menuWillOpen:(NSMenu *)menu { (void)menu; [self refreshSound]; [self refreshTelemetry]; }

- (void)pauseWallpaper:(id)sender  { (void)sender; [self runShell:[NSString stringWithFormat:@"'%@' static", kWallToolPath]]; }
- (void)resumeWallpaper:(id)sender { (void)sender; [self runShell:[NSString stringWithFormat:@"'%@' dynamic", kWallToolPath]]; }
- (void)applyLean8GB:(id)sender    { (void)sender; [self runTuneArgs:@[@"lean-8gb", @"apply"]]; }

- (void)lockAndBlank:(id)sender {
    (void)sender;
    void *login = dlopen("/System/Library/PrivateFrameworks/login.framework/Versions/Current/login", RTLD_LAZY);
    NSFileManager *fm = [NSFileManager defaultManager];
    // Note: /Library/Application Support/org.unixnu.OPDUnlock is 0700 root:wheel, so check the plugin + world-accessible daemon socket.
    BOOL useOpd = [fm fileExistsAtPath:@"/Library/Security/SecurityAgentPlugins/OPDUnlockPlugin.bundle"] &&
                  [fm fileExistsAtPath:@"/var/run/org.unixnu.opdunlock.sock"];
    if (login && useOpd) {
        NSDictionary *sess = CFBridgingRelease(CGSessionCopyCurrentDictionary());
        NSNumber *onConsole = sess ? sess[(__bridge NSString *)kCGSessionOnConsoleKey] : nil;
        if (!onConsole || onConsole.boolValue) {
            void (*sw)(void) = (void (*)(void))dlsym(login, "SACSwitchToLoginWindow");
            if (sw) sw();
        }
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(800 * NSEC_PER_MSEC)), dispatch_get_main_queue(), ^{
            [self runShell:@"/usr/bin/pmset displaysleepnow"];
        });
        return;
    }
    int (*lockFn)(void) = login ? (int (*)(void))dlsym(login, "SACLockScreenImmediate") : NULL;
    if (lockFn) lockFn();
    [self runShell:@"/usr/bin/pmset displaysleepnow"];
}

- (void)rebootFastboot:(id)sender {
    (void)sender;
    NSAlert *alert = [[NSAlert alloc] init];
    alert.messageText = @"Khởi động lại vào Fastboot?";
    alert.informativeText = @"Máy sẽ đặt cờ fastboot (kern.unixnu_next_boot=1) và khởi động lại ngay. Từ đó bạn có thể nạp bản mới hoặc chuyển về Android ở slot A.";
    [alert addButtonWithTitle:@"Vào Fastboot"];
    [alert addButtonWithTitle:@"Hủy"];
    alert.alertStyle = NSAlertStyleWarning;
    if ([alert runModal] == NSAlertFirstButtonReturn) {
        [self runTuneArgs:@[@"fastboot", @"--reboot"]];
    }
}

- (void)quitApp:(id)sender { (void)sender; [NSApp terminate:nil]; }

- (void)refreshTelemetry {
    NSString *mode = @"auto";
    NSInteger hz = readSysctlInt("kern.unixnu_panel_hz", 120);
    NSString *tempStr = @"--";
    NSInteger batt = -1;
    NSString *body = @"";
    BOOL lowPower = NO;

    NSData *data = [NSData dataWithContentsOfFile:kPerfStatePath];
    if (data) {
        NSDictionary *j = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
        if ([j isKindOfClass:[NSDictionary class]]) {
            if ([j[@"mode"] isKindOfClass:[NSString class]]) mode = j[@"mode"];
            if ([j[@"panel_hz"] respondsToSelector:@selector(integerValue)]) hz = [j[@"panel_hz"] integerValue];
            if ([j[@"low_power_mode"] respondsToSelector:@selector(boolValue)]) lowPower = [j[@"low_power_mode"] boolValue];
            if ([j[@"gpu_temp_dC"] respondsToSelector:@selector(integerValue)]) {
                NSInteger dC = [j[@"gpu_temp_dC"] integerValue];
                if (dC > -500) tempStr = [NSString stringWithFormat:@"%.0f°C", dC / 10.0];
            }
            if ([j[@"batt_temp_dC"] respondsToSelector:@selector(integerValue)] && [j[@"batt_temp_dC"] integerValue] > -500) {
                body = [NSString stringWithFormat:@" · Thân máy %.0f°C", [j[@"batt_temp_dC"] integerValue] / 10.0];
            }
            if ([j[@"batt_pct"] respondsToSelector:@selector(integerValue)]) batt = [j[@"batt_pct"] integerValue];
        }
    } else {
        NSString *panel = readSysctlString("kern.unixnu_panel");
        if (panel && [panel rangeOfString:@"line=477"].location != NSNotFound) hz = 144;
        else if (panel && [panel rangeOfString:@"line=572"].location != NSNotFound) hz = 120;
        NSString *dcvs = readSysctlString("kern.unixnu_gpu_dcvs");
        NSRange r = dcvs ? [dcvs rangeOfString:@"temp="] : NSMakeRange(NSNotFound, 0);
        if (r.location != NSNotFound) {
            NSString *tail = [dcvs substringFromIndex:NSMaxRange(r)];
            NSArray *parts = [tail componentsSeparatedByString:@" "];
            if (parts.count > 0 && ![parts[0] isEqualToString:@"na"]) tempStr = parts[0];
        }
    }

    // The menu bar is drawn again only when the text differs.
    NSString *title = lowPower
        ? [NSString stringWithFormat:@"%@ %ldHz ECO", tempStr, (long)hz]
        : [NSString stringWithFormat:@"%@ %ldHz", tempStr, (long)hz];
    if (![self.statusItem.button.title isEqualToString:title]) self.statusItem.button.title = title;
    NSString *battText = batt >= 0 ? [NSString stringWithFormat:@" · Pin %ld%%", (long)batt] : @"";
    NSString *lpmText = lowPower ? @" · Tiết kiệm pin" : @"";
    self.telemetryItem.title = [NSString stringWithFormat:@"GPU %@%@ · %ld Hz%@%@", tempStr, body, (long)hz, battText, lpmText];

    self.modeAutoItem.state = [mode isEqualToString:@"auto"] ? NSControlStateValueOn : NSControlStateValueOff;
    self.modeCoolItem.state = [mode isEqualToString:@"cool"] ? NSControlStateValueOn : NSControlStateValueOff;
    self.modeBalItem.state  = [mode isEqualToString:@"balanced"] ? NSControlStateValueOn : NSControlStateValueOff;
    self.modeMaxItem.state  = [mode isEqualToString:@"max"] ? NSControlStateValueOn : NSControlStateValueOff;
    NSString *ab = [NSString stringWithContentsOfFile:kAutoBrightPath encoding:NSUTF8StringEncoding error:nil];
    BOOL abOn = !ab || [ab intValue] != 0;
    self.autoBrightItem.state = abOn ? NSControlStateValueOn : NSControlStateValueOff;
    NSString *cct = [NSString stringWithContentsOfFile:kCctFilePath encoding:NSUTF8StringEncoding error:nil];
    self.trueToneItem.state = (cct && [cct hasPrefix:@"auto"]) ? NSControlStateValueOn : NSControlStateValueOff;
}

@end

int main(int argc, const char *argv[]) {
    (void)argc; (void)argv;
    @autoreleasepool {
        NSApplication *app = [NSApplication sharedApplication];
        app.activationPolicy = NSApplicationActivationPolicyAccessory;
        Pad7ControlDelegate *delegate = [[Pad7ControlDelegate alloc] init];
        app.delegate = delegate;
        [app run];
    }
    return 0;
}
