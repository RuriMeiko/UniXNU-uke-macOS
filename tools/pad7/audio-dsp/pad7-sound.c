// SPDX-License-Identifier: BSD-2-Clause-Patent
// pad7-sound: reads and sets the speaker tuning of ShengAudio.driver (its device property 'udax').
//   pad7-sound                                     the tuning in use
//   pad7-sound off|dynamic|movie|music|voice       sets it; the driver keeps it across restarts
//   pad7-sound check                               runs the driver for four seconds on a signal far below its smallest step (silent)
// Build: clang -arch arm64 -mmacosx-version-min=26.0 -O2 -Wall -Wextra -o pad7-sound pad7-sound.c \
//          -framework CoreAudio -framework AudioToolbox -framework CoreFoundation
#include <AudioToolbox/AudioToolbox.h>
#include <CoreAudio/CoreAudio.h>
#include <CoreFoundation/CoreFoundation.h>
#include <stdatomic.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

static const AudioObjectPropertyAddress kTuning = {'udax', kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain};
static atomic_uint gCycles, gOverloads;

static AudioObjectID speaker(void) {
    const AudioObjectPropertyAddress a = {kAudioHardwarePropertyTranslateUIDToDevice, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain};
    CFStringRef uid = CFSTR("ShengAudioDevice");
    AudioObjectID device = kAudioObjectUnknown;
    UInt32 size = sizeof device;
    return AudioObjectGetPropertyData(kAudioObjectSystemObject, &a, sizeof uid, &uid, &size, &device) ? kAudioObjectUnknown : device;
}
static int show(AudioObjectID device) {
    CFStringRef now = NULL;
    UInt32 size = sizeof now;
    char text[32] = "";
    const OSStatus r = AudioObjectGetPropertyData(device, &kTuning, 0, NULL, &size, &now);
    if (r || !now || !CFStringGetCString(now, text, sizeof text, kCFStringEncodingUTF8)) {fprintf(stderr, "pad7-sound: this driver has no tuning (%d)\n", (int)r); return 1;}
    CFRelease(now);
    printf("%s\n", text);
    return 0;
}
static OSStatus render(void *unused, AudioUnitRenderActionFlags *flags, const AudioTimeStamp *when, UInt32 bus, UInt32 frames, AudioBufferList *out) {
    (void)unused; (void)flags; (void)when; (void)bus;
    for (UInt32 b = 0; b < out->mNumberBuffers; ++b)
        for (UInt32 i = 0; i < out->mBuffers[b].mDataByteSize / sizeof(Float32); ++i) ((Float32 *)out->mBuffers[b].mData)[i] = i & 32 ? 1e-6f : -1e-6f;
    (void)frames;
    atomic_fetch_add(&gCycles, 1);
    return noErr;
}
static OSStatus overloaded(AudioObjectID o, UInt32 n, const AudioObjectPropertyAddress *a, void *unused) {(void)o; (void)n; (void)a; (void)unused; atomic_fetch_add(&gOverloads, 1); return noErr;}
static int check(AudioObjectID device) {
    const AudioObjectPropertyAddress over = {kAudioDeviceProcessorOverload, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain};
    const AudioComponentDescription d = {kAudioUnitType_Output, kAudioUnitSubType_HALOutput, kAudioUnitManufacturer_Apple, 0, 0};
    AudioComponent c = AudioComponentFindNext(NULL, &d);
    AudioUnit unit;
    const AURenderCallbackStruct callback = {render, NULL};
    AudioObjectAddPropertyListener(device, &over, overloaded, NULL);
    if (!c || AudioComponentInstanceNew(c, &unit) || AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &device, sizeof device) ||
        AudioUnitSetProperty(unit, kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input, 0, &callback, sizeof callback) ||
        AudioUnitInitialize(unit) || AudioOutputUnitStart(unit)) {fprintf(stderr, "pad7-sound: cannot start the speaker\n"); return 1;}
    sleep(4);
    AudioOutputUnitStop(unit);
    printf("%u cycles, %u overloads\n", atomic_load(&gCycles), atomic_load(&gOverloads));
    return !atomic_load(&gCycles) || atomic_load(&gOverloads);
}
int main(int argc, char **argv) {
    const AudioObjectID device = speaker();
    if (!device) {fprintf(stderr, "pad7-sound: no ShengAudio device\n"); return 1;}
    if (argc < 2) return show(device);
    if (!strcmp(argv[1], "check")) return check(device);
    CFStringRef want = CFStringCreateWithCString(NULL, argv[1], kCFStringEncodingUTF8);
    const OSStatus r = want ? AudioObjectSetPropertyData(device, &kTuning, 0, NULL, sizeof want, &want) : -1;
    if (r) {fprintf(stderr, "pad7-sound: '%s' refused (%d)\n", argv[1], (int)r); return 2;}
    return show(device);
}
