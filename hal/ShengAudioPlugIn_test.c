// SPDX-License-Identifier: BSD-2-Clause-Patent
// Host test of the speaker driver's output path and its tuning property, on macOS, without a device:
//   xcrun clang -O1 -g -fsanitize=address,undefined -Wall -Wextra -Wno-unused-function -I package -I tools/pad7/audio-dsp -o /tmp/hal-test \
//     hal/ShengAudioPlugIn_test.c tools/pad7/audio-dsp/uke_dax_dsp.c -framework CoreFoundation -framework IOKit && /tmp/hal-test
#include "ShengAudioPlugIn.c"
#include <stdio.h>
#include <stdlib.h>
static unsigned gChecks;
#define CHECK(c) do {++gChecks; if (!(c)) {fprintf(stderr, "FAIL line %d: %s\n", __LINE__, #c); exit(1);}} while (0)
enum {kBlock = 512, kBlocks = 40, kTotal = kBlock * kBlocks};

static CFPropertyListRef gStored;
static unsigned gNotified;
static OSStatus hostChanged(AudioServerPlugInHostRef h, AudioObjectID o, UInt32 n, const AudioObjectPropertyAddress *a) {(void)h; (void)o; (void)a; gNotified += n; return 0;}
static OSStatus hostRead(AudioServerPlugInHostRef h, CFStringRef k, CFPropertyListRef *out) {(void)h; (void)k; *out = gStored ? CFRetain(gStored) : NULL; return 0;}
static OSStatus hostWrite(AudioServerPlugInHostRef h, CFStringRef k, CFPropertyListRef v) {(void)h; (void)k; gStored = CFRetain(v); return 0;}
static const AudioServerPlugInHostInterface gFake = {.PropertiesChanged = hostChanged, .CopyFromStorage = hostRead, .WriteToStorage = hostWrite};

static void clearRing(void) {memset(gOut, 0, SHENG_AUDIO_RING_FRAMES * 4);}
static void freeVoices(void) {memset(gVoices, 0, sizeof gVoices);}
static void block(uint64_t t, void *buffer, const Float32 *from, UInt32 frames) {
    memcpy(buffer, from, frames * 8);
    AudioServerPlugInIOCycleInfo info = {0};
    info.mOutputTime.mSampleTime = info.mCurrentTime.mSampleTime = (Float64)t;
    CHECK(gInterface.DoIOOperation(NULL, kDevice, kOutStream, 0, kAudioServerPlugInIOOperationWriteMix, frames, &info, buffer, NULL) == 0);
}
static void tone(Float32 *x, Float32 hz, Float32 amp) {
    for (UInt32 i = 0; i < kTotal; ++i) {x[2 * i] = amp * sinf(2 * (Float32)M_PI * hz * i / 48000); x[2 * i + 1] = amp * cosf(2 * (Float32)M_PI * hz * i / 48000);}
}
static void expected(const Float32 *x, UkeAudioProfile p, Float32 *sum) {   // one context alone, in one piece
    static Float32 y[2 * kTotal];
    UkeDaxDsp dsp;
    uke_dax_init(&dsp, 48000, p);
    memcpy(y, x, sizeof y);
    uke_dax_process_stereo(&dsp, y, kTotal);
    for (UInt32 i = 0; i < 2 * kTotal; ++i) sum[i] += y[i] * gain();
}
static int worst(const Float32 *sum, uint64_t t0) {
    int w = 0;
    for (UInt32 i = 0; i < 2 * kTotal; ++i) {
        const int d = abs(gOut[2 * ((t0 + i / 2) % SHENG_AUDIO_RING_FRAMES) + (i & 1)] - (int)lrintf(sum[i] * 32767));
        if (d > w) w = d;
    }
    return w;
}
struct Side {uint64_t t0; const Float32 *x; Float32 *buffer; pthread_mutex_t *turn; _Atomic int *whose; int me;};
static void *side(void *p) {   // a context on a thread of its own, taking turns with the other one
    struct Side *s = p;
    for (UInt32 b = 0; b < kBlocks; ++b) {
        while (atomic_load(s->whose) != s->me) sched_yield();
        block(s->t0 + b * kBlock, s->buffer, s->x + 2 * b * kBlock, kBlock);
        atomic_store(s->whose, !s->me);
    }
    return NULL;
}

int main(void) {
    static Float32 a[2 * kTotal], b[2 * kTotal], sum[2 * kTotal], one[2 * 4096], two[2 * 4096];
    mach_timebase_info_data_t tb;
    mach_timebase_info(&tb);
    gHostTicksPerFrame = 1e9 / kRate * tb.denom / tb.numer;
    gControl = calloc(1, 1 << 20);
    gOut = calloc(SHENG_AUDIO_RING_FRAMES, 4);
    gHost = &gFake;
    CHECK(kTotal < SHENG_AUDIO_RING_FRAMES);
    tone(a, 440, 0.2f); tone(b, 3000, 0.2f);
    gVolume = 0.8f;

    // The property: what it offers, what it takes, what it keeps
    const AudioObjectPropertyAddress at = {kTuningProperty, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain};
    const AudioObjectPropertyAddress list = {kAudioObjectPropertyCustomPropertyInfoList, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain};
    AudioServerPlugInCustomPropertyInfo offered[2];
    CFStringRef now = NULL, want = CFSTR("off"), wrong = CFSTR("loud");
    CFNumberRef number = CFNumberCreate(NULL, kCFNumberIntType, &(int){1});
    UInt32 size = 0;
    Boolean can = false;
    CHECK(gInterface.GetPropertyData(NULL, kDevice, 0, &list, 0, NULL, sizeof offered, &size, offered) == 0 && size == sizeof offered[0]);
    CHECK(offered[0].mSelector == kTuningProperty && offered[0].mPropertyDataType == kAudioServerPlugInCustomPropertyDataTypeCFString);
    CHECK(gInterface.GetPropertyData(NULL, kOutStream, 0, &list, 0, NULL, sizeof offered, &size, offered) == 0 && size == 0);
    CHECK(gInterface.HasProperty(NULL, kDevice, 0, &at) && !gInterface.HasProperty(NULL, kVolume, 0, &at));
    CHECK(gInterface.IsPropertySettable(NULL, kDevice, 0, &at, &can) == 0 && can);
    CHECK(gInterface.GetPropertyData(NULL, kDevice, 0, &at, 0, NULL, sizeof now, &size, &now) == 0 && CFEqual(now, CFSTR("dynamic")));
    CHECK(gInterface.SetPropertyData(NULL, kDevice, 0, &at, 0, NULL, sizeof wrong, &wrong) != 0);
    CHECK(gInterface.SetPropertyData(NULL, kDevice, 0, &at, 0, NULL, sizeof number, &number) != 0 && !gStored && !gNotified);
    CHECK(gInterface.SetPropertyData(NULL, kDevice, 0, &at, 0, NULL, sizeof want, &want) == 0 && CFEqual(gStored, want) && gNotified == 1);
    CHECK(gInterface.GetPropertyData(NULL, kDevice, 0, &at, 0, NULL, sizeof now, &size, &now) == 0 && CFEqual(now, want));

    // Off: the samples are what they were before there was a tuning
    uint64_t t = 1000000;
    for (UInt32 i = 0; i < kBlocks; ++i) block(t + i * kBlock, one, a + 2 * i * kBlock, kBlock);
    for (UInt32 i = 0; i < 2 * kTotal; ++i) CHECK(gOut[2 * ((t + i / 2) % SHENG_AUDIO_RING_FRAMES) + (i & 1)] == toS16(a[i] * gain()));

    // Two contexts on one thread, each with its buffer: each through filters of its own
    CHECK(setTuning(CFSTR("dynamic")));
    freeVoices(); clearRing(); t += 7 * SHENG_AUDIO_RING_FRAMES + 123;
    for (UInt32 i = 0; i < kBlocks; ++i) {block(t + i * kBlock, one, a + 2 * i * kBlock, kBlock); block(t + i * kBlock, two, b + 2 * i * kBlock, kBlock);}
    expected(a, UKE_AUDIO_PROFILE_DYNAMIC, sum); expected(b, UKE_AUDIO_PROFILE_DYNAMIC, sum);
    CHECK(worst(sum, t) <= 2);

    // The same with a thread each
    freeVoices(); clearRing(); t += SHENG_AUDIO_RING_FRAMES;
    _Atomic int whose = 0;
    struct Side sa = {.t0 = t, .x = a, .buffer = one, .whose = &whose, .me = 0}, sb = {.t0 = t, .x = b, .buffer = two, .whose = &whose, .me = 1};
    pthread_t ta, tb2;
    pthread_create(&ta, NULL, side, &sa); pthread_create(&tb2, NULL, side, &sb);
    pthread_join(ta, NULL); pthread_join(tb2, NULL);
    CHECK(worst(sum, t) <= 2);

    // One context that brings two buffers in turn, and blocks longer than a voice holds
    memset(sum, 0, sizeof sum); expected(a, UKE_AUDIO_PROFILE_DYNAMIC, sum);
    freeVoices(); clearRing(); t += SHENG_AUDIO_RING_FRAMES;
    for (UInt32 i = 0; i < kBlocks; ++i) block(t + i * kBlock, i & 1 ? one : two, a + 2 * i * kBlock, kBlock);
    CHECK(worst(sum, t) <= 2);
    freeVoices(); clearRing(); t += SHENG_AUDIO_RING_FRAMES;
    for (UInt32 i = 0; i < kTotal / 4096; ++i) block(t + i * 4096, one, a + 2 * i * 4096, 4096);
    memset(sum + 2 * (kTotal / 4096 * 4096), 0, sizeof(Float32) * 2 * (kTotal - kTotal / 4096 * 4096));
    CHECK(worst(sum, t) <= 2);

    // More contexts than voices: the last ones play untuned, none is lost
    freeVoices(); clearRing(); t += SHENG_AUDIO_RING_FRAMES;
    static Float32 many[kVoices + 2][2 * kBlock];
    for (UInt32 i = 0; i < kVoices + 2; ++i) block(t, many[i], a, kBlock);
    for (UInt32 i = 0; i < kVoices; ++i) CHECK(gVoices[i].next == t + kBlock && !gVoices[i].busy);
    int16_t *first = gOut + 2 * (t % SHENG_AUDIO_RING_FRAMES);
    CHECK(first[1] >= toS16(2 * a[1] * gain()) - 1);

    // Changing the tuning leaves no step in a steady tone
    freeVoices(); clearRing(); t += SHENG_AUDIO_RING_FRAMES;
    int before = 0, across = 0;
    for (UInt32 i = 0; i < kBlocks; ++i) {if (i == kBlocks / 2) CHECK(setTuning(CFSTR("music"))); block(t + i * kBlock, one, a + 2 * i * kBlock, kBlock);}
    for (UInt32 i = 8 * kBlock; i < kTotal - 1; ++i) {
        const int d = abs(gOut[2 * ((t + i + 1) % SHENG_AUDIO_RING_FRAMES)] - gOut[2 * ((t + i) % SHENG_AUDIO_RING_FRAMES)]);
        int *w = i < (kBlocks / 2 - 1) * kBlock ? &before : &across;
        if (d > *w) *w = d;
    }
    CHECK(across <= before * 5 / 4);

    // Silence costs nothing after half a second, and sound comes back tuned
    static Float32 quiet[2 * kBlock];
    for (UInt32 i = 0; i < 60; ++i) block(t + kTotal + i * kBlock, one, quiet, kBlock);
    Voice *v = NULL;
    for (unsigned i = 0; i < kVoices; ++i) if (gVoices[i].buffer == one) v = &gVoices[i];
    CHECK(v && v->silent >= 24000);
    block(t + kTotal + 60 * kBlock, one, a, kBlock);
    CHECK(v->silent == 0);

    const uint64_t start = mach_absolute_time();
    for (UInt32 i = 0; i < 2000; ++i) block(t + kTotal + (61 + i) * kBlock, one, a, kBlock);
    const double us = (double)(mach_absolute_time() - start) * tb.numer / tb.denom / 1000 / 2000;
    printf("PASS speaker driver: %u checks; %.1f us for each 10.7 ms block in this build\n", gChecks, us);
    return 0;
}
