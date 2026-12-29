// SPDX-License-Identifier: BSD-2-Clause-Patent
// pad7-wallpaper: a still picture in place of a moving wallpaper, and back. Runs as the user at the screen, without a password.
//   pad7-wallpaper static [PICTURE]    keeps the wallpaper choice of now, then shows PICTURE on every screen
//   pad7-wallpaper dynamic             puts the kept choice back
//   pad7-wallpaper status
// macOS has no switch that pauses a moving wallpaper; its decoding is what costs (4 to 5 cores while it is done in software).
// Build: clang -arch arm64 -mmacosx-version-min=26.0 -O2 -Wall -Wextra -fobjc-arc -o pad7-wallpaper pad7-wallpaper.m -framework AppKit
#import <AppKit/AppKit.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

static NSString *home(NSString *path) { return [NSHomeDirectory() stringByAppendingPathComponent:path]; }
static NSString *store(void) { return home(@"Library/Application Support/com.apple.wallpaper/Store/Index.plist"); }
static NSString *kept(void) { return home(@"Library/Application Support/Pad7Control/wallpaper.plist"); }
static int fail(const char *what, NSError *err) { fprintf(stderr, "pad7-wallpaper: %s: %s\n", what, err.localizedDescription.UTF8String ?: "failed"); return 1; }

int main(int argc, char **argv) {
    @autoreleasepool {
        NSFileManager *fm = NSFileManager.defaultManager;
        NSError *err = nil;
        const char *what = argc > 1 ? argv[1] : "status";
        if (getuid() == 0) { fprintf(stderr, "pad7-wallpaper: run it as the user at the screen\n"); return 2; }
        if (!strcmp(what, "static")) {
            NSURL *picture = [NSURL fileURLWithPath:argc > 2 ? @(argv[2]) : @"/System/Library/Desktop Pictures/Sonoma.heic"];
            if (![fm isReadableFileAtPath:picture.path]) { fprintf(stderr, "pad7-wallpaper: cannot read %s\n", picture.path.UTF8String); return 1; }
            // Kept once: a second "static" must not keep the still picture as the choice to go back to.
            if (![fm fileExistsAtPath:kept()] && [fm fileExistsAtPath:store()]) {
                if (![fm createDirectoryAtPath:kept().stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:&err] ||
                    ![fm copyItemAtPath:store() toPath:kept() error:&err]) return fail("cannot keep the wallpaper of now", err);
            }
            for (NSScreen *s in NSScreen.screens)
                if (![NSWorkspace.sharedWorkspace setDesktopImageURL:picture forScreen:s options:@{} error:&err]) return fail("cannot set the picture", err);
            [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:1]];   // the change is sent from the run loop
            printf("static\n");
            return 0;
        }
        if (!strcmp(what, "dynamic")) {
            NSData *data = [NSData dataWithContentsOfFile:kept()];
            if (!data) { printf("nothing kept\n"); return 0; }
            if (![data writeToFile:store() options:NSDataWritingAtomic error:&err]) return fail("cannot put the wallpaper back", err);
            // Killed, not asked: on a normal end the agent could write the choice it still holds over this one. launchd starts it again.
            for (NSRunningApplication *a in [NSRunningApplication runningApplicationsWithBundleIdentifier:@"com.apple.wallpaper.agent"]) [a forceTerminate];
            NSTask *kill = [NSTask launchedTaskWithExecutableURL:[NSURL fileURLWithPath:@"/usr/bin/killall"] arguments:@[@"-9", @"-u", NSUserName(), @"WallpaperAgent"]
                                                           error:&err terminationHandler:nil];
            [kill waitUntilExit];
            [fm removeItemAtPath:kept() error:nil];
            printf("dynamic\n");
            return 0;
        }
        if (!strcmp(what, "status")) {
            printf("%s\n", [fm fileExistsAtPath:kept()] ? "static (the earlier wallpaper is kept)" : "as chosen in Settings");
            return 0;
        }
        fprintf(stderr, "Usage: %s static [PICTURE] | dynamic | status\n", argv[0]);
        return 2;
    }
}
