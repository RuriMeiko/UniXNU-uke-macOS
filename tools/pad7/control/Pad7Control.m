// SPDX-License-Identifier: BSD-2-Clause-Patent
// Pad7Control: lightweight native macOS menu bar Control Center tailored for Xiaomi Pad 7 (SM7675).
// Shows live SoC/GPU temperature, refresh rate, and battery; controls performance mode, display ICC/CCT,
// static wallpaper toggle, instant screen lock, and confirmed Fastboot reboot (for flashing or switching to Android slot A).
//
// Build on macOS: see tools/pad7/control/build.sh
#import <Cocoa/Cocoa.h>
#include <dlfcn.h>
#include <sys/sysctl.h>

static NSString *const kPerfStatePath = @"/tmp/pad7_perf_state.json";
static NSString *const kTuneToolPath  = @"/usr/local/bin/pad7-tune.sh";
static NSString *const kIccToolPath   = @"/usr/local/bin/pad7-set-icc";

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

@interface Pad7ControlDelegate : NSObject <NSApplicationDelegate>
@property (strong) NSStatusItem *statusItem;
@property (strong) NSMenuItem *telemetryItem;
@property (strong) NSMenuItem *modeAutoItem;
@property (strong) NSMenuItem *modeCoolItem;
@property (strong) NSMenuItem *modeBalItem;
@property (strong) NSMenuItem *modeMaxItem;
@property (strong) NSTimer *timer;
@end

@implementation Pad7ControlDelegate

- (void)applicationDidFinishLaunching:(NSNotification *)notification {
    (void)notification;
    self.statusItem = [[NSStatusBar systemStatusBar] statusItemWithLength:NSVariableLength];
    self.statusItem.button.title = @"Pad7";

    NSMenu *menu = [[NSMenu alloc] initWithTitle:@"Xiaomi Pad 7"];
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
    NSMenuItem *colorHeader = [[NSMenuItem alloc] initWithTitle:@"Màu màn hình (Tianma 0a)" action:nil keyEquivalent:@""];
    colorHeader.enabled = NO;
    [menu addItem:colorHeader];
    [self addItem:menu title:@"  Hồ sơ màu Tianma 0a (Chuẩn QDCM)" action:@selector(setColorTianma:)];
    [self addItem:menu title:@"  Display P3 mặc định của Apple" action:@selector(setColorP3:)];
    [self addItem:menu title:@"  Ánh sáng ấm ban đêm (5000K)" action:@selector(setCctWarm:)];
    [self addItem:menu title:@"  Ánh sáng tiêu chuẩn (6500K / Tắt lọc)" action:@selector(setCctNeutral:)];
    [menu addItem:[NSMenuItem separatorItem]];

    // Cooling & RAM helpers
    [self addItem:menu title:@"Tạm dừng hình nền động (giảm nóng CPU)" action:@selector(pauseWallpaper:)];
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
    self.timer = [NSTimer scheduledTimerWithTimeInterval:3.0 target:self selector:@selector(refreshTelemetry) userInfo:nil repeats:YES];
}

- (NSMenuItem *)addItem:(NSMenu *)menu title:(NSString *)title action:(SEL)sel {
    NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:title action:sel keyEquivalent:@""];
    item.target = self;
    [menu addItem:item];
    return item;
}

- (void)runTuneArgs:(NSArray<NSString *> *)args {
    // Fast-path: try passwordless sudo -n /usr/local/bin/pad7-tune.sh (installed by control/install.sh).
    // Fallback: osascript admin prompt if sudoers entry is absent.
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
            NSString *script = [NSString stringWithFormat:@"do shell script \"%@\" with administrator privileges", escaped];
            NSTask *ask = [[NSTask alloc] init];
            ask.executableURL = [NSURL fileURLWithPath:@"/usr/bin/osascript"];
            ask.arguments = @[@"-e", script];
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

- (void)applyMode:(NSString *)mode { [self runTuneArgs:@[@"mode", mode]]; }

- (void)setModeAuto:(id)sender     { (void)sender; [self applyMode:@"auto"]; }
- (void)setModeCool:(id)sender     { (void)sender; [self applyMode:@"cool"]; }
- (void)setModeBalanced:(id)sender { (void)sender; [self applyMode:@"balanced"]; }
- (void)setModeMax:(id)sender      { (void)sender; [self applyMode:@"max"]; }

- (void)setColorTianma:(id)sender {
    (void)sender;
    [self runShell:[NSString stringWithFormat:@"'%@' set '/Library/ColorSync/Profiles/XiaomiPad7-Tianma-0a.icc'", kIccToolPath]];
}
- (void)setColorP3:(id)sender {
    (void)sender;
    [self runShell:[NSString stringWithFormat:@"'%@' set '/System/Library/ColorSync/Profiles/Display P3.icc'", kIccToolPath]];
}
- (void)setCctWarm:(id)sender    { (void)sender; [self runTuneArgs:@[@"cct", @"5000"]]; }
- (void)setCctNeutral:(id)sender { (void)sender; [self runTuneArgs:@[@"cct", @"0"]]; }

- (void)pauseWallpaper:(id)sender  { (void)sender; [self runShell:[NSString stringWithFormat:@"'%@' wallpaper static", kTuneToolPath]]; }
- (void)resumeWallpaper:(id)sender { (void)sender; [self runShell:[NSString stringWithFormat:@"'%@' wallpaper dynamic", kTuneToolPath]]; }
- (void)applyLean8GB:(id)sender    { (void)sender; [self runTuneArgs:@[@"lean-8gb", @"apply"]]; }

- (void)lockAndBlank:(id)sender {
    (void)sender;
    void *login = dlopen("/System/Library/PrivateFrameworks/login.framework/Versions/Current/login", RTLD_NOW);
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

    NSData *data = [NSData dataWithContentsOfFile:kPerfStatePath];
    if (data) {
        NSDictionary *j = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
        if ([j isKindOfClass:[NSDictionary class]]) {
            if ([j[@"mode"] isKindOfClass:[NSString class]]) mode = j[@"mode"];
            if ([j[@"panel_hz"] respondsToSelector:@selector(integerValue)]) hz = [j[@"panel_hz"] integerValue];
            if ([j[@"gpu_temp_dC"] respondsToSelector:@selector(integerValue)]) {
                NSInteger dC = [j[@"gpu_temp_dC"] integerValue];
                if (dC > -500) tempStr = [NSString stringWithFormat:@"%.1f°C", dC / 10.0];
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

    self.statusItem.button.title = [NSString stringWithFormat:@"Pad7 %@ %ldHz", tempStr, (long)hz];
    NSString *battText = batt >= 0 ? [NSString stringWithFormat:@" · Pin %ld%%", (long)batt] : @"";
    self.telemetryItem.title = [NSString stringWithFormat:@"GPU %@ · %ld Hz · Chế độ: %@%@", tempStr, (long)hz, mode, battText];

    self.modeAutoItem.state = [mode isEqualToString:@"auto"] ? NSControlStateValueOn : NSControlStateValueOff;
    self.modeCoolItem.state = [mode isEqualToString:@"cool"] ? NSControlStateValueOn : NSControlStateValueOff;
    self.modeBalItem.state  = [mode isEqualToString:@"balanced"] ? NSControlStateValueOn : NSControlStateValueOff;
    self.modeMaxItem.state  = [mode isEqualToString:@"max"] ? NSControlStateValueOn : NSControlStateValueOff;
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
