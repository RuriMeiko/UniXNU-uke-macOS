// SPDX-License-Identifier: BSD-2-Clause-Patent
// pad7-set-icc: assign or reset a ColorSync ICC profile for the Xiaomi Pad 7 main display.
// Usage:
//   pad7-set-icc status
//   pad7-set-icc set /Library/ColorSync/Profiles/XiaomiPad7-Tianma-0a.icc
//   pad7-set-icc reset
// Build on macOS:
//   clang -arch arm64 -mmacosx-version-min=26.0 -O2 -Wall -Wextra -fobjc-arc \
//     -o pad7-set-icc pad7-set-icc.m -framework Foundation -framework ApplicationServices -framework ColorSync -framework CoreGraphics
#import <ApplicationServices/ApplicationServices.h>
#import <ColorSync/ColorSync.h>
#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>
#include <stdio.h>
#include <string.h>

static CFUUIDRef mainDisplayUUID(void) {
    return CGDisplayCreateUUIDFromDisplayID(CGMainDisplayID());
}

static int showStatus(void) {
    CFUUIDRef uuid = mainDisplayUUID();
    if (!uuid) { fprintf(stderr, "pad7-set-icc: main display UUID unavailable\n"); return 1; }
    CFDictionaryRef info = ColorSyncDeviceCopyDeviceInfo(kColorSyncDisplayDeviceClass, uuid);
    CFRelease(uuid);
    if (!info) { printf("profile: (default)\n"); return 0; }
    CFDictionaryRef custom = CFDictionaryGetValue(info, kColorSyncCustomProfiles);
    CFDictionaryRef factory = CFDictionaryGetValue(info, kColorSyncFactoryProfiles);
    // The factory profiles name their default: "1" on this display. The custom ones are listed under that name.
    CFTypeRef id = factory ? CFDictionaryGetValue(factory, kColorSyncDeviceDefaultProfileID) : NULL;
    if (!id || CFGetTypeID(id) != CFStringGetTypeID()) id = CFSTR("1");
    CFURLRef cur = custom ? CFDictionaryGetValue(custom, id) : NULL;
    if (!cur && custom) cur = CFDictionaryGetValue(custom, kColorSyncDeviceDefaultProfileID);
    if (!cur && factory) {
        CFDictionaryRef def = CFDictionaryGetValue(factory, id);
        if (def && CFGetTypeID(def) == CFDictionaryGetTypeID())
            cur = CFDictionaryGetValue(def, kColorSyncDeviceProfileURL);
    }
    if (cur && CFGetTypeID(cur) == CFURLGetTypeID()) {
        NSURL *u = (__bridge NSURL *)cur;
        printf("profile: %s (%s)\n", u.path.UTF8String, custom ? "custom" : "factory");
    } else {
        printf("profile: (none)\n");
    }
    CFRelease(info);
    return 0;
}

static int applyProfile(const char *path) {
    CFUUIDRef uuid = mainDisplayUUID();
    if (!uuid) { fprintf(stderr, "pad7-set-icc: main display UUID unavailable\n"); return 1; }
    CFMutableDictionaryRef dict = CFDictionaryCreateMutable(kCFAllocatorDefault, 1,
        &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    if (path) {
        NSString *nsPath = [NSString stringWithUTF8String:path];
        if (![[NSFileManager defaultManager] isReadableFileAtPath:nsPath]) {
            fprintf(stderr, "pad7-set-icc: cannot read %s\n", path);
            CFRelease(dict);
            CFRelease(uuid);
            return 2;
        }
        NSURL *url = [NSURL fileURLWithPath:nsPath];
        CFDictionarySetValue(dict, kColorSyncDeviceDefaultProfileID, (__bridge CFURLRef)url);
    } else {
        CFDictionarySetValue(dict, kColorSyncDeviceDefaultProfileID, kCFNull);
    }
    const bool ok = ColorSyncDeviceSetCustomProfiles(kColorSyncDisplayDeviceClass, uuid, dict);
    CFRelease(dict);
    CFRelease(uuid);
    if (!ok) {
        fprintf(stderr, "pad7-set-icc: ColorSyncDeviceSetCustomProfiles failed\n");
        return 1;
    }
    return showStatus();
}

int main(int argc, const char **argv) {
    @autoreleasepool {
        if (argc < 2 || strcmp(argv[1], "status") == 0) return showStatus();
        if (strcmp(argv[1], "reset") == 0) return applyProfile(NULL);
        if (strcmp(argv[1], "set") == 0 && argc == 3) return applyProfile(argv[2]);
        fprintf(stderr, "Usage: %s [status | set <profile.icc> | reset]\n", argv[0]);
        return 2;
    }
}
